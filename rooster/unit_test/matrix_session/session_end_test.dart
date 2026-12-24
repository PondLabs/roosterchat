// What is left of an account once its session is over, whoever ended it.
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:rooster/client/client_manager.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/stale_info.dart';

import '../matrix_room_directory/fakes.dart';
import '../speed_log/fake_account.dart';

void main() {
  setUpAll(prepareTests);

  late Script script;
  late MatrixClient client;
  late ClientManager manager;
  late List<StalePeerInfo> removed;

  setUp(() async {
    script = Script();
    client = await fakeAccount(
        'session_end_${DateTime.now().microsecondsSinceEpoch}',
        ScriptedAccountTransport(script));
    await plainRoom(client);
    manager = ClientManager()..addClient(client);
    removed = [];
    manager.onClientRemoved.stream.listen(removed.add);
    expect(manager.rooms, isNotEmpty);
    expect(manager.isLoggedIn(), isTrue);
  });

  void expectGone() {
    expect(removed, hasLength(1));
    expect(manager.clients, isEmpty);
    expect(manager.rooms, isEmpty);
    expect(manager.spaces, isEmpty);
    expect(manager.isLoggedIn(), isFalse, reason: 'so the login page opens');
  }

  test('signed out from another device: the account goes, and it says why',
      () async {
    // What the sync loop does with M_UNKNOWN_TOKEN.
    await client.getMatrixClient().clear();
    await pumpEventQueue();

    expectGone();
    expect(manager.alertManager.alerts, hasLength(1));
    expect(manager.alertManager.alerts.single.message,
        contains(client.self!.identifier));
  });

  test('logging out offline still takes the account off the screen', () async {
    script.routes.insert(
        0,
        (request) => request.path.contains('/logout')
            ? throw Exception('no network')
            : null);
    await expectLater(manager.logoutClient(client), throwsA(anything));
    await pumpEventQueue();

    expectGone();
    expect(manager.alertManager.alerts, isEmpty,
        reason: 'the person did this themselves');
  });

  test('a renewed token is not the end of the session', () async {
    client.getMatrixClient().onLoginStateChanged
      ..add(matrix.LoginState.softLoggedOut)
      ..add(matrix.LoginState.loggedIn);
    await pumpEventQueue();
    expect(removed, isEmpty);
    expect(manager.clients, hasLength(1));
  });
}
