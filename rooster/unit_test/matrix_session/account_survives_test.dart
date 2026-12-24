// An account signed in on this device is only erased by signing it out. One
// error while it loaded (a database locked for a moment, a full disk) used to
// delete everything it had stored, message keys included.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as matrix;
// ignore: implementation_imports
import 'package:matrix/src/utils/client_init_exception.dart';
import 'package:matrix_dart_sdk_drift_db/matrix_dart_sdk_drift_db.dart';
import 'package:rooster/utils/database/multiple_database_server.dart';

/// The account's database, with one part of it failing.
class _FailingDatabase implements matrix.DatabaseApi {
  _FailingDatabase(this.inner);
  final matrix.DatabaseApi inner;

  @override
  Future<Map<String, dynamic>?> getClient(String name) => inner.getClient(name);

  @override
  Future<List<matrix.Room>> getRoomList(matrix.Client client) =>
      throw const FileSystemException('database is locked');

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<void> delete() => inner.delete();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #updateClient
          ? Future<void>.value()
          : super.noSuchMethod(invocation);
}

void main() {
  http.Response json(Object body) => http.Response(jsonEncode(body), 200,
      headers: {'content-type': 'application/json'});
  final server =
      MockClient((request) async => request.url.path.endsWith('/versions')
          ? json({
              'versions': ['v1.11']
            })
          : json({'next_batch': 's1'}));

  matrix.Client client(matrix.DatabaseApi database) =>
      matrix.Client('survives', httpClient: server, database: database)
        ..backgroundSync = false
        ..syncErrorTimeoutSec = 0;

  Future<void> signIn(matrix.Client client) => client.init(
        newHomeserver: Uri.parse('https://hs.example.test'),
        newToken: 'token',
        newUserID: '@alice:example.test',
        newDeviceID: 'DEVICE',
        newDeviceName: 'Device',
        waitForFirstSync: false,
      );

  test('an account that fails to load is still there at the next start',
      () async {
    final database =
        await MatrixSdkDriftDatabase.init(NativeDatabase.memory(), 'survives');
    addTearDown(database.db.close);
    final first = client(database);
    await signIn(first);
    await first.abortSync();

    final failing = client(_FailingDatabase(database));
    await expectLater(failing.init(waitForFirstSync: false),
        throwsA(isA<ClientInitException>()));
    expect(failing.isLogged(), isFalse, reason: 'not usable in this run');

    final next = client(database);
    await next.init(waitForFirstSync: false);
    await next.abortSync();
    expect(next.isLogged(), isTrue);
    expect(next.userID, '@alice:example.test');
  });

  test('a new sign in that fails leaves nothing behind', () async {
    final database =
        await MatrixSdkDriftDatabase.init(NativeDatabase.memory(), 'survives');
    addTearDown(database.db.close);
    await database.insertClient(
        'survives',
        'https://hs.example.test',
        'old',
        null,
        null,
        '@alice:example.test',
        'DEVICE',
        'Device',
        null,
        null,
        null);

    await expectLater(signIn(client(_FailingDatabase(database))),
        throwsA(isA<ClientInitException>()));
    expect(await database.getClient('survives'), isNull);
  });

  // The answer never came: the app sat on its loading window for ever, for
  // every account.
  test('a database that cannot be opened says so, and the others still open',
      () async {
    final dir = await Directory.systemTemp.createTemp('rooster_db');
    addTearDown(() => dir.delete(recursive: true));

    await expectLater(
        DatabaseIsolate.connect('${dir.path}/missing/data.db')
            .timeout(const Duration(seconds: 20)),
        throwsA(isA<DatabaseOpenException>()));

    final good = await DatabaseIsolate.connect('${dir.path}/data.db')
        .timeout(const Duration(seconds: 20));
    await good.close();
  });
}
