// What people do all day in a chat, from the app's own objects down to the
// requests the homeserver gets and back through the sync: react, take a
// reaction back, delete, scroll up, answer an invitation, message someone,
// leave.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as matrix;
import 'package:rooster/client/components/component.dart';
import 'package:rooster/client/components/direct_messages/direct_message_component.dart';
import 'package:rooster/client/components/invitation/invitation.dart';
import 'package:rooster/client/components/invitation/invitation_component.dart';
import 'package:rooster/client/matrix/components/profile/matrix_profile_component.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/client/matrix/matrix_timeline.dart';
import 'package:rooster/client/timeline_events/timeline_event_feature_reactions.dart';
import 'package:rooster/utils/emoji/unicode_emoji.dart';

import '../matrix_threads/harness.dart';

const _inviteId = '!invite:fakeServer.notExisting';

void main() {
  setUpAll(prepareTests);

  late Script script;
  late MatrixClient client;
  late MatrixRoom room;

  String me() => client.getMatrixClient().userID!;

  Future<void> open(
      [List<http.Response? Function(Seen)> routes = const []]) async {
    (script, client, room) = await threadAccount(routes: routes);
    client.self = MatrixProfile(client, matrix.Profile(userId: me()));
  }

  Future<void> sync(Map<String, Object?> update) async {
    final mx = client.getMatrixClient();
    await mx.database
        .transaction(() => mx.handleSync(matrix.SyncUpdate.fromJson({
              'next_batch': 's_${DateTime.now().microsecondsSinceEpoch}',
              ...update,
            })));
    await pumpEventQueue();
  }

  Future<void> arrive(List<Map<String, Object?>> events) => sync({
        'rooms': {
          'join': {
            room.identifier: {
              'timeline': {'events': events},
            },
          },
        },
      });

  Map<String, Object?> text(String id,
          {String sender = alice, String body = 'hello', int ts = 1000}) =>
      {
        'type': 'm.room.message',
        'event_id': id,
        'sender': sender,
        'origin_server_ts': ts,
        'content': {'msgtype': 'm.text', 'body': body},
      };

  Map<String, Object?> reaction(String id, String to, String key,
          {String sender = alice}) =>
      {
        'type': 'm.reaction',
        'event_id': id,
        'sender': sender,
        'origin_server_ts': 2000,
        'content': {
          'm.relates_to': {
            'rel_type': 'm.annotation',
            'event_id': to,
            'key': key,
          },
        },
      };

  Map<String, Object?> redaction(String id, String of,
          {String sender = alice}) =>
      {
        'type': 'm.room.redaction',
        'event_id': id,
        'sender': sender,
        'origin_server_ts': 3000,
        'redacts': of,
        'content': {'redacts': of},
      };

  /// The people behind each reaction on [id], as the chips show them.
  Map<String, Set<String>> chips(MatrixTimeline timeline, String id) {
    final event = timeline.events.firstWhere((e) => e.eventId == id);
    return {
      for (final MapEntry(:key, :value)
          in (event as TimelineEventFeatureReactions)
              .getReactions(timeline)
              .entries)
        key.key: value,
    };
  }

  /// Answers a `PUT /send` with [id], and a redaction.
  http.Response? Function(Seen) sends(String id) => (r) => r.method == 'PUT' &&
          (r.path.contains('/send/') || r.path.contains('/redact/'))
      ? json({'event_id': r.path.contains('/redact/') ? '${id}_gone' : id})
      : null;

  group('a reaction', () {
    test('goes to the server, and its chip is shared with the others',
        () async {
      await open([sends(r'$mine')]);
      await arrive([text(r'$m'), reaction(r'$hers', r'$m', '👍')]);
      final timeline = await room.getTimeline() as MatrixTimeline;
      expect(chips(timeline, r'$m'), {
        '👍': {alice}
      });

      await room.addReaction(
          timeline.events.firstWhere((e) => e.eventId == r'$m'),
          UnicodeEmoticon('👍'));
      final sent = script.where('PUT', '/send/m.reaction/').single;
      expect((sent.body as Map)['m.relates_to'], {
        'rel_type': 'm.annotation',
        'event_id': r'$m',
        'key': '👍',
      });

      await arrive([reaction(r'$mine', r'$m', '👍', sender: me())]);
      expect(chips(timeline, r'$m'), {
        '👍': {alice, me()}
      });
      await timeline.close();
    });

    test('is taken back alone: the others stay', () async {
      await open([sends(r'$x')]);
      await arrive([
        text(r'$m'),
        reaction(r'$hers', r'$m', '👍'),
        reaction(r'$mine', r'$m', '👍', sender: me()),
        reaction(r'$mine2', r'$m', '🎉', sender: me()),
      ]);
      final timeline = await room.getTimeline() as MatrixTimeline;

      await room.removeReaction(
          timeline.events.firstWhere((e) => e.eventId == r'$m'),
          UnicodeEmoticon('👍'));
      final redacted = script.where('PUT', '/redact/').toList();
      expect(redacted, hasLength(1));
      expect(Uri.decodeComponent(redacted.single.path), contains(r'$mine/'));

      await arrive([redaction(r'$r', r'$mine', sender: me())]);
      expect(chips(timeline, r'$m'), {
        '👍': {alice},
        '🎉': {me()},
      });
      await timeline.close();
    });
  });

  test('a deleted message loses its text, and no other row moves', () async {
    await open([sends(r'$x')]);
    await arrive([
      text(r'$1', sender: me(), body: 'first'),
      text(r'$2', sender: me(), body: 'regretted'),
      text(r'$3', body: 'third'),
    ]);
    final timeline = await room.getTimeline() as MatrixTimeline;
    final target = timeline.events.firstWhere((e) => e.eventId == r'$2');
    expect(timeline.canDeleteEvent(target), isTrue);

    await timeline.deleteEvent(target);
    expect(Uri.decodeComponent(script.where('PUT', '/redact/').single.path),
        contains(r'$2/'));

    await arrive([redaction(r'$r', r'$2', sender: me())]);
    expect(timeline.events.map((e) => e.plainTextBody).join('\n'),
        isNot(contains('regretted')));
    final ids = timeline.events.map((e) => e.eventId).toList();
    expect(ids, timeline.matrixTimeline!.events.map((e) => e.eventId));
    expect(ids, containsAllInOrder([r'$3', r'$1']));
    await timeline.close();
  });

  test('scrolling up puts older messages above, once, until there are none',
      () async {
    final pages = [
      {
        'start': 'p1',
        'end': 'p2',
        'chunk': [text(r'$b', ts: 900), text(r'$a', ts: 800)],
      },
      {
        'start': 'p2',
        'chunk': [text(r'$first', ts: 100)],
      },
    ];
    await open([
      (r) => r.method == 'GET' && r.path.endsWith('/messages')
          ? json(pages.removeAt(0))
          : null
    ]);
    await arrive([
      for (var i = 0; i < 40; i++) text('\$new$i', ts: 1000 + i),
    ]);
    room.matrixRoom.prev_batch = 'p1';
    final timeline = await room.getTimeline() as MatrixTimeline;
    final before = timeline.events.length;
    expect(before, greaterThanOrEqualTo(30));

    for (var i = 0; i < 6 && timeline.canLoadHistory; i++) {
      // Two scrolls at once ask for one page.
      await Future.wait([
        timeline.loadMoreHistory(),
        timeline.loadMoreHistory(),
      ]);
      await pumpEventQueue();
      expect(timeline.isLoadingHistory, isFalse);
    }

    final ids = timeline.events.map((e) => e.eventId).toList();
    expect(ids.toSet(), hasLength(ids.length), reason: 'nothing twice');
    expect(ids, hasLength(43));
    expect(ids.skip(40), [r'$b', r'$a', r'$first'], reason: 'oldest last');
    expect(timeline.canLoadHistory, isFalse);
    expect(pages, isEmpty);
    await timeline.close();
  });

  group('an invitation', () {
    Map<String, Object?> invite() => {
          'rooms': {
            'invite': {
              _inviteId: {
                'invite_state': {
                  'events': [
                    {
                      'type': 'm.room.name',
                      'state_key': '',
                      'sender': alice,
                      'content': {'name': 'Book club'},
                    },
                    {
                      'type': 'm.room.member',
                      'state_key': me(),
                      'sender': alice,
                      'content': {'membership': 'invite'},
                    },
                  ],
                },
              },
            },
          },
        };
    // The sign-in that starts the list's own listening is not part of a
    // test account.
    var listening = false;
    setUp(() => listening = false);

    InvitationComponent component() =>
        client.getComponent<InvitationComponent>()!;

    /// The fake homeserver's own invitation is not ours.
    List<Invitation> invitations() =>
        component().invitations.where((i) => i.roomId == _inviteId).toList();

    /// The list is filled from the account's `onSync`, which a hand-made
    /// sync does not go through.
    Future<void> listed(Map<String, Object?> update) async {
      if (!listening) (component() as NeedsPostLoginInit).postLoginInit();
      listening = true;
      await sync(update);
      final mx = client.getMatrixClient();
      mx.onSync.add(matrix.SyncUpdate(nextBatch: 'n'));
      await pumpEventQueue();
    }

    test('shows who asks into what, and joining answers it', () async {
      await open([
        (r) => r.method == 'POST' && r.path.contains('/join')
            ? json({'room_id': _inviteId})
            : null
      ]);
      await listed(invite());
      final invitation = invitations().single;
      expect(invitation.displayName, 'Book club');
      expect(invitation.senderId, alice);

      await component().acceptInvitation(invitation);
      expect(script.where('POST', '/join'), hasLength(1));
      expect(invitations(), isEmpty);
    });

    test('is declined with a leave', () async {
      await open([
        (r) => r.method == 'POST' && r.path.endsWith('/leave')
            ? json(<String, Object?>{})
            : null
      ]);
      await listed(invite());
      await component().rejectInvitation(invitations().single);
      expect(Uri.decodeComponent(script.where('POST', '/leave').single.path),
          contains(_inviteId));
      expect(invitations(), isEmpty);
    });

    test('taken back, or declined on another device, leaves the list',
        () async {
      await open();
      await listed(invite());
      expect(invitations(), hasLength(1));
      await listed({
        'rooms': {
          'leave': {
            _inviteId: {
              'timeline': {'events': <Object>[]},
            },
          },
        },
      });
      expect(invitations(), isEmpty);
    });

    test('accepted on another device leaves the list, and the room is there',
        () async {
      await open();
      await listed(invite());
      await listed({
        'rooms': {
          'join': {
            _inviteId: {
              'state': {
                'events': [
                  {
                    'type': 'm.room.member',
                    'event_id': r'$j',
                    'state_key': me(),
                    'sender': me(),
                    'origin_server_ts': 5,
                    'content': {'membership': 'join'},
                  },
                ],
              },
            },
          },
        },
      });
      expect(invitations(), isEmpty);
      expect(client.getRoom(_inviteId), isNotNull);
    });
  });

  test('a chat becomes a direct message when the account says so', () async {
    await open();
    final dms = client.getComponent<DirectMessagesComponent>()!;
    expect(dms.directMessageRooms, isNot(contains(room)));

    final mx = client.getMatrixClient();
    final update = matrix.SyncUpdate.fromJson({
      'next_batch': 'dm',
      'account_data': {
        'events': [
          {
            'type': 'm.direct',
            'content': {
              alice: [room.identifier],
            },
          },
        ],
      },
    });
    await mx.database.transaction(() => mx.handleSync(update));
    mx.onSync.add(update);
    await pumpEventQueue();

    expect(dms.isRoomDirectMessage(room), isTrue);
    expect(dms.getDirectMessagePartnerId(room), alice);
    expect(dms.directMessageRooms, contains(room));
  });

  test('a room we leave tells the server and goes from the list', () async {
    await open([
      (r) => r.method == 'POST' && r.path.endsWith('/leave')
          ? json(<String, Object?>{})
          : null
    ]);
    expect(client.rooms, contains(room));
    final mx = client.getMatrixClient();
    final leaving = client.leaveRoom(room);
    await pumpEventQueue();
    expect(Uri.decodeComponent(script.where('POST', '/leave').single.path),
        contains(room.identifier));

    final update = matrix.SyncUpdate.fromJson({
      'next_batch': 'left',
      'rooms': {
        'leave': {
          room.identifier: {
            'timeline': {'events': <Object>[]},
          },
        },
      },
    });
    await mx.database.transaction(() => mx.handleSync(update));
    mx.onSync.add(update);
    await leaving.timeout(const Duration(seconds: 5));
    expect(client.rooms, isNot(contains(room)));
    expect(client.getRoom(room.identifier), isNull);
  });
}
