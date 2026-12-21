// What the app shows of rooms nobody has opened yet. Rooms are loaded with
// only some of their state at startup, and the SDK keeps any other type out
// of memory until the room is opened: a type missing from that list is not
// slow, it is wrong until then.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:rooster/client/client_manager.dart';
import 'package:rooster/client/live_voice_channels.dart';
import 'package:rooster/client/matrix/components/social_admin/matrix_mutual_rooms.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'speed_log/fake_account.dart';

const _friend = '@friend:fakeServer.notExisting';

matrix.MatrixEvent _state(
        String type, String key, Map<String, Object?> content) =>
    matrix.MatrixEvent(
      type: type,
      stateKey: key,
      senderId: _friend,
      eventId: '\$$type$key',
      originServerTs: DateTime.now(),
      content: content,
    );

/// A sync that brings [state] to [id], as the app receives it.
Future<MatrixRoom> _sync(MatrixClient client, String id,
    List<matrix.MatrixEvent> state, String batch) async {
  final mx = client.getMatrixClient();
  await mx.database.transaction(() => mx.handleSync(matrix.SyncUpdate(
        nextBatch: batch,
        rooms: matrix.RoomsUpdate(
            join: {id: matrix.JoinedRoomUpdate(state: state)}),
      )));
  await Future<void>.delayed(const Duration(milliseconds: 20));
  return client.getRoom(id)! as MatrixRoom;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MatrixClient client;
  late FakeTransport transport;

  setUpAll(sqfliteFfiInit);
  setUp(() async {
    transport = FakeTransport();
    client = await fakeAccount('unopened_rooms', transport);
    client.getMatrixClient().backgroundSync = false;
  });
  tearDown(() => client.getMatrixClient().dispose(closeDatabase: true));

  matrix.MatrixEvent me() => _state(matrix.EventTypes.RoomMember,
      client.getMatrixClient().userID!, {'membership': 'join'});

  test('the state read for the sidebar is loaded at startup', () {
    expect(
        client.getMatrixClient().importantStateEvents,
        containsAll([
          'm.room.create',
          'm.room.name',
          'm.room.avatar',
          'm.room.topic',
          'm.room.power_levels',
          'm.room.join_rules',
          'm.room.encryption',
          'm.room.tombstone',
          'm.room.pinned_events',
          'm.room.history_visibility',
          'm.room.image_pack',
          'im.ponies.room_emotes',
          'im.vector.modular.widgets',
          'org.matrix.msc3401.call.member',
          'chat.commet.space_categories',
          // MatrixCalendarRoomComponent.hasCalendarWidget
          'chat.commet.calendar_events',
        ]));
  });

  test('a voice channel knows its people without being opened', () async {
    final voice = await _sync(
        client,
        '!voice:fakeServer.notExisting',
        [
          _state('m.room.create', '', {'type': 'org.matrix.msc3417.call'}),
          me(),
        ],
        'voice');
    expect(voice.matrixRoom.partial, isFalse);

    // They join, or change their name, while it stays closed.
    await _sync(
        client,
        voice.identifier,
        [
          _state(matrix.EventTypes.RoomMember, _friend,
              {'membership': 'join', 'displayname': 'Friend'}),
        ],
        'voice2');
    expect(voice.getMember(_friend)?.displayName, 'Friend');
  });

  test('a text channel still waits to be opened', () async {
    final text = await _sync(
        client,
        '!text:fakeServer.notExisting',
        [
          _state('m.room.create', '', {}),
          me(),
        ],
        'text');
    expect(text.matrixRoom.partial, isTrue);
  });

  test('rooms in common are found in rooms that were not opened', () async {
    final text = await _sync(
        client,
        '!common:fakeServer.notExisting',
        [
          _state('m.room.create', '', {}),
          me(),
          _state(matrix.EventTypes.RoomMember, _friend, {'membership': 'join'}),
        ],
        'common');
    expect(text.matrixRoom.partial, isTrue);

    // The fake homeserver has no mutual_rooms: this device's own list.
    final batch =
        await MatrixMutualRooms(client.getMatrixClient(), _friend).load();
    expect(batch.local, isTrue);
    expect(batch.roomIds, [text.identifier]);
  });

  test('a voice channel put in a space is listed under it at once', () async {
    final voice = await _sync(
        client,
        '!voice:fakeServer.notExisting',
        [
          _state('m.room.create', '', {'type': 'org.matrix.msc3417.call'}),
          me(),
        ],
        'voice');
    const spaceId = '!space:fakeServer.notExisting';
    final mx = client.getMatrixClient();
    Future<void> syncSpace(List<matrix.MatrixEvent> state, String batch) async {
      await mx.database.transaction(() => mx.handleSync(matrix.SyncUpdate(
            nextBatch: batch,
            rooms: matrix.RoomsUpdate(
                join: {spaceId: matrix.JoinedRoomUpdate(state: state)}),
          )));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    await syncSpace([
      _state('m.room.create', '', {'type': 'm.space'}),
      me(),
    ], 'space');

    final manager = ClientManager()..addClient(client);
    final live = LiveVoiceChannels(manager);
    addTearDown(live.dispose);
    expect(live.spaceOf(voice), isNull);

    await syncSpace([
      _state('m.space.child', voice.identifier, {
        'via': ['fakeServer.notExisting']
      }),
    ], 'child');
    expect(live.spaceOf(voice)?.identifier, spaceId);
  });

  test('someone seen typing can still be asked about', () async {
    final mx = client.getMatrixClient();
    int asked() => transport.seen.where((r) => r.contains('/presence/')).length;

    // What a typing notice does: only what this device already knows.
    final known =
        await mx.fetchCurrentPresence(_friend, fetchOnlyFromCached: true);
    expect(known.presence, matrix.PresenceType.offline);
    final before = asked();

    // What opening their profile does: the homeserver is asked.
    await mx.fetchCurrentPresence(_friend);
    expect(asked(), before + 1);
  });
}
