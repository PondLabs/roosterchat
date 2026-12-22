// State an older version stored is still there after an update that made its
// type one of the client's `importantStateEvents`.
//
// The databases keep important state and the rest apart, and read the rest
// without the important types. v1.50.1 made the soundboard's sounds
// important: the ones synced before it were read by neither side, and the
// homeserver does not send state twice, so every space's sounds were gone.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:matrix_dart_sdk_drift_db/matrix_dart_sdk_drift_db.dart';
import 'package:rooster/client/components/soundboard/soundboard_component.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _spaceId = '!space:example.test';
const _otherId = '!another:example.test';
const _sound = SpaceSoundboardComponent.stateEventType;

http.Response _json(Object body) => http.Response(jsonEncode(body), 200,
    headers: {'content-type': 'application/json'});

MockClient _homeserver() => MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/_matrix/client/versions')) {
        return _json({
          'versions': ['v1.11']
        });
      }
      if (path.endsWith('/filter')) return _json({'filter_id': 'filter'});
      if (path.endsWith('/_matrix/client/v3/sync')) {
        return _json({'next_batch': 's_empty'});
      }
      return _json({});
    });

/// A client over [database], to which [important] are important too: signed
/// in when [signIn], and otherwise the account [database] holds, as after a
/// restart of the app.
Future<matrix.Client> _open(matrix.DatabaseApi database, Set<String> important,
    {bool signIn = false}) async {
  final client = matrix.Client('newly_important_state',
      httpClient: _homeserver(),
      database: database,
      importantStateEvents: {...important});
  client.backgroundSync = false;
  client.syncErrorTimeoutSec = 0;
  if (signIn) {
    await client.init(
      newHomeserver: Uri.parse('https://hs.example.test'),
      newToken: 'token',
      newUserID: '@alice:example.test',
      newDeviceID: 'DEVICE',
      newDeviceName: 'Device',
      waitForFirstSync: false,
    );
  } else {
    await client.init(waitForFirstSync: false);
  }
  await client.abortSync();
  return client;
}

/// A sync that brings the state events [rooms] holds, by type and key.
Future<void> _sync(matrix.Client client,
        Map<String, Map<(String, String), Map<String, Object?>>> rooms) =>
    client.database.transaction(() => client.handleSync(matrix.SyncUpdate(
          nextBatch: 's_${DateTime.now().microsecondsSinceEpoch}',
          rooms: matrix.RoomsUpdate(join: {
            for (final room in rooms.entries)
              room.key: matrix.JoinedRoomUpdate(state: [
                for (final state in room.value.entries)
                  matrix.MatrixEvent(
                    type: state.key.$1,
                    stateKey: state.key.$2,
                    senderId: '@alice:example.test',
                    eventId: '\$${state.key.$2}${state.value.hashCode}',
                    originServerTs: DateTime.now(),
                    content: state.value,
                  ),
              ]),
          }),
        )));

Map<String, Object?> _sounds(matrix.Client client, String roomId) => {
      for (final sound
          in (client.getRoomById(roomId)!.states[_sound] ?? {}).entries)
        sound.key: sound.value.content,
    };

void main() {
  setUpAll(sqfliteFfiInit);

  final databases = <String, Future<matrix.DatabaseApi> Function()>{
    // The desktop and phone builds'.
    'drift': () => MatrixSdkDriftDatabase.init(
        NativeDatabase.memory(), 'newly_important_state'),
    // The browser's, over SQLite instead of IndexedDB.
    'boxes': () async => matrix.MatrixSdkDatabase.init(
          'newly_important_state',
          database: await databaseFactoryFfi.openDatabase(':memory:',
              options: OpenDatabaseOptions(singleInstance: false)),
          sqfliteFactory: databaseFactoryFfi,
        ),
  };

  for (final MapEntry(key: name, value: build) in databases.entries) {
    group(name, () {
      late matrix.DatabaseApi database;
      setUp(() async => database = await build());
      tearDown(() => database.close());

      test('sounds synced before the update are there after it', () async {
        final before = await _open(database, {}, signIn: true);
        await _sync(before, {
          _spaceId: {
            (_sound, 'horn'): {'name': 'Horn'},
            (_sound, 'clap'): {'name': 'Clap'},
            ('com.example.other', ''): {'kept': true},
          },
          _otherId: {
            (_sound, 'quack'): {'name': 'Quack'},
          },
        });
        await before.dispose(closeDatabase: false);

        // Twice: the first start moves the state, and it stays moved.
        for (var start = 0; start < 2; start++) {
          final after = await _open(database, {_sound});
          expect(_sounds(after, _spaceId), {
            'horn': {'name': 'Horn'},
            'clap': {'name': 'Clap'},
          });
          expect(_sounds(after, _otherId), {
            'quack': {'name': 'Quack'},
          });

          // The rest still waits for the room to be opened.
          final space = after.getRoomById(_spaceId)!;
          expect(space.getState('com.example.other'), isNull);
          await space.postLoad();
          expect(space.getState('com.example.other')?.content, {'kept': true});
          expect(_sounds(after, _spaceId), hasLength(2));
          await after.dispose(closeDatabase: false);
        }
      });

      test('what changed since the update is not undone', () async {
        final before = await _open(database, {}, signIn: true);
        await _sync(before, {
          _spaceId: {
            (_sound, 'renamed'): {'name': 'Old name'},
            (_sound, 'removed'): {'name': 'Removed'},
            (_sound, 'same'): {'name': 'Same'},
          },
        });

        // v1.50.1 to v1.51.0: the type is important, and these are stored
        // apart from the copies the older version left.
        before.importantStateEvents.add(_sound);
        await _sync(before, {
          _spaceId: {
            (_sound, 'renamed'): {'name': 'New name'},
            // A removed sound is an empty state event.
            (_sound, 'removed'): {},
          },
        });
        await before.dispose(closeDatabase: false);

        final after = await _open(database, {_sound});
        final expected = {
          'renamed': {'name': 'New name'},
          'removed': <String, Object?>{},
          'same': {'name': 'Same'},
        };
        expect(_sounds(after, _spaceId), expected);
        await after.getRoomById(_spaceId)!.postLoad();
        expect(_sounds(after, _spaceId), expected);
        await after.dispose(closeDatabase: false);
      });
    });
  }
}
