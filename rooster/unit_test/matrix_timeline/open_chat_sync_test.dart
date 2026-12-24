// The open chat keeps its own list of the messages, told of every change by
// index: anything the SDK does without telling it puts every message after on
// the wrong row.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as matrix;
import 'package:rooster/client/matrix/components/emoticon/matrix_emoticon_pack.dart';
import 'package:rooster/client/matrix/components/threads/matrix_thread_timeline.dart';
import 'package:rooster/client/matrix/components/threads/matrix_threads_component.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/matrix/matrix_role.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/client/matrix/matrix_timeline.dart';
import 'package:rooster/client/timeline_events/timeline_event_feature_reactions.dart';

import '../matrix_threads/harness.dart';

void main() {
  setUpAll(prepareTests);

  late MatrixClient client;
  late MatrixRoom room;

  Future<void> open(
      [List<http.Response? Function(Seen)> routes = const []]) async {
    (_, client, room) = await threadAccount(routes: routes);
  }

  Map<String, Object?> wire(String id,
          {String body = 'hello', Map<String, Object?>? relates}) =>
      {
        'type': 'm.room.message',
        'event_id': id,
        'sender': alice,
        'origin_server_ts': 1000,
        'content': {
          'msgtype': 'm.text',
          'body': body,
          if (relates != null) 'm.relates_to': relates,
        },
      };

  Future<void> sync(List<Map<String, Object?>> events,
      {bool limited = false,
      int notifications = 0,
      Map<String, int> threads = const {}}) async {
    final mx = client.getMatrixClient();
    final id = room.identifier;
    await mx.database
        .transaction(() => mx.handleSync(matrix.SyncUpdate.fromJson({
              'next_batch': 's_${DateTime.now().microsecondsSinceEpoch}',
              'rooms': {
                'join': {
                  id: {
                    'timeline': {
                      'limited': limited,
                      'prev_batch': 'p',
                      'events': events,
                    },
                    'unread_notifications': {
                      'notification_count': notifications,
                    },
                    'unread_thread_notifications': {
                      for (final MapEntry(:key, :value) in threads.entries)
                        key: {'notification_count': value},
                    },
                  },
                },
              },
            })));
    await pumpEventQueue();
  }

  List<String> shown(MatrixTimeline timeline) =>
      timeline.events.map((e) => e.eventId).toList();
  List<String> known(MatrixTimeline timeline) =>
      timeline.matrixTimeline!.events.map((e) => e.eventId).toList();

  test('after a gap in the sync the chat holds what the SDK holds', () async {
    await open();
    await sync([wire(r'$old1'), wire(r'$old2')]);
    final timeline = await room.getTimeline() as MatrixTimeline;
    expect(shown(timeline), [r'$old2', r'$old1']);
    final removed = <int>[];
    timeline.onRemove.stream.listen(removed.add);

    await sync([wire(r'$new1'), wire(r'$new2')], limited: true);

    expect(shown(timeline), known(timeline));
    expect(shown(timeline), containsAllInOrder([r'$new2', r'$new1']));
    expect(shown(timeline), isNot(contains(r'$old1')));
    expect(removed, hasLength(2), reason: 'the chat is told of each');
    await timeline.close();
  });

  test('a message we could not send survives the gap', () async {
    await open([
      (r) => r.method == 'PUT' && r.path.contains('/send/')
          ? matrixError('M_FORBIDDEN')
          : null
    ]);
    await sync([wire(r'$old')]);
    final timeline = await room.getTimeline() as MatrixTimeline;
    await room.matrixRoom
        .sendTextEvent('not sent', txid: 'mine')
        .then((_) {}, onError: (_) {});
    await pumpEventQueue();
    expect(shown(timeline), contains('mine'));

    await sync([wire(r'$new')], limited: true);
    expect(shown(timeline), known(timeline));
    expect(shown(timeline), containsAll(['mine', r'$new']));
    await timeline.close();
  });

  test('a room with nothing stored shows its history once', () async {
    await open([
      (r) => r.method == 'GET' && r.path.endsWith('/messages')
          ? json({
              'start': 'p',
              'end': 'p2',
              'chunk': [wire(r'$b'), wire(r'$a')],
            })
          : null
    ]);
    room.matrixRoom.prev_batch = 'p';
    final timeline = await room.getTimeline() as MatrixTimeline;
    await pumpEventQueue();
    expect(shown(timeline), known(timeline));
    expect(shown(timeline).toSet(), hasLength(shown(timeline).length));
    expect(shown(timeline), containsAll([r'$a', r'$b']));
    await timeline.close();
  });

  test('newer messages load again after a failure', () async {
    var fail = true;
    var asked = 0;
    await open([
      (r) => r.path.contains('/context/')
          ? json({
              'start': 'before',
              'end': 'after',
              'event': wire(r'$middle'),
              'events_before': <Object>[],
              'events_after': <Object>[],
              'state': <Object>[],
            })
          : null,
      (r) {
        if (!r.path.endsWith('/messages')) return null;
        asked++;
        if (fail) return matrixError('M_UNKNOWN', status: 500);
        return json({
          'start': 'after',
          'end': 'after2',
          'chunk': [wire(r'$newer')],
        });
      },
    ]);
    final timeline =
        await room.loadTimeline(contextEventId: r'$middle') as MatrixTimeline;
    var changes = 0;
    timeline.onLoadingStatusChanged.listen((_) => changes++);

    await timeline.loadMoreFuture();
    await pumpEventQueue();
    expect(asked, 1);
    expect(timeline.isLoadingFuture, isFalse);
    expect(changes, 2, reason: 'the spinner is told to stop too');

    fail = false;
    await timeline.loadMoreFuture();
    expect(asked, 2);
    expect(shown(timeline), contains(r'$newer'));
    await timeline.close();
  });

  test('two that open the room together share one timeline', () async {
    await open();
    await sync([wire(r'$one')]);
    final both = await Future.wait([room.getTimeline(), room.getTimeline()]);
    expect(both.first, same(both.last));

    await sync([wire(r'$two')]);
    expect(shown(both.first as MatrixTimeline), contains(r'$two'));
  });

  test('a thread loads page after page, and again after a failure', () async {
    var fail = false;
    Map<String, Object?> reply(int i) => wire('\$reply$i',
        relates: {'rel_type': 'm.thread', 'event_id': r'$root'});
    await open([
      (r) {
        if (!r.path.contains(r'/relations/$root/m.thread')) return null;
        if (fail) return matrixError('M_UNKNOWN', status: 500);
        return r.url.queryParameters['from'] == null
            ? json({
                'chunk': [reply(4), reply(3)],
                'next_batch': 'page2',
              })
            : json({
                'chunk': [reply(2), reply(1)],
              });
      },
      (r) => r.path.contains(r'/event/$root') ? json(wire(r'$root')) : null,
    ]);
    final main = await room.getTimeline() as MatrixTimeline;
    final thread = await client
            .getComponent<MatrixThreadsComponent>()!
            .getThreadTimeline(roomTimeline: main, threadRootEventId: r'$root')
        as MatrixThreadTimeline;
    expect(thread.events, hasLength(2));
    expect(thread.canLoadHistory, isTrue, reason: 'there is another page');

    fail = true;
    await thread.loadMoreHistory();
    expect(thread.isLoadingHistory, isFalse);
    expect(thread.canLoadHistory, isTrue);

    fail = false;
    await thread.loadMoreHistory();
    expect(thread.events.map((e) => e.eventId),
        [r'$reply4', r'$reply3', r'$reply2', r'$reply1', r'$root']);
    expect(thread.canLoadHistory, isFalse);
    await thread.close();
  });

  test('a message in a thread notifies in a room that is otherwise read',
      () async {
    await open();
    final mx = client.getMatrixClient();
    // Past the first sync, as a running app is.
    await sync([wire(r'$root')]);
    final notified = <String>[];
    mx.onNotification.stream.listen((e) => notified.add(e.eventId));

    await sync([
      wire(r'$inThread', relates: {
        'rel_type': 'm.thread',
        'event_id': r'$root',
      })
    ], threads: {
      r'$root': 1
    });
    expect(notified, [r'$inThread']);

    await sync([wire(r'$read')]);
    expect(notified, [r'$inThread'], reason: 'nothing unread, nothing said');
  });

  group('what one person sends cannot break what others see', () {
    test('a reaction with no key is left out', () async {
      await open();
      Map<String, Object?> reaction(String id, Object? key) => {
            'type': 'm.reaction',
            'event_id': id,
            'sender': alice,
            'origin_server_ts': 2000,
            'content': {
              'm.relates_to': {
                'rel_type': 'm.annotation',
                'event_id': r'$one',
                if (key != null) 'key': key,
              }
            },
          };
      await sync([
        wire(r'$one'),
        reaction(r'$r1', '👍'),
        reaction(r'$r2', null),
        reaction(r'$r3', 7),
        reaction(r'$r4', 'mxc://[::bad'),
      ]);
      final timeline = await room.getTimeline() as MatrixTimeline;
      final event = timeline.events.firstWhere((e) => e.eventId == r'$one')
          as TimelineEventFeatureReactions;
      expect(event.getReactions(timeline).keys.map((e) => e.key), ['👍']);
      await timeline.close();
    });

    test('a reply to nothing is a message like any other', () async {
      await open();
      await sync([
        wire(r'$one', relates: {'m.in_reply_to': <String, Object?>{}})
      ]);
      final timeline = await room.getTimeline() as MatrixTimeline;
      expect(
          client
              .getComponent<MatrixThreadsComponent>()!
              .isEventInResponseToThread(timeline.events.single, timeline),
          isFalse);
      await timeline.close();
    });

    test('power levels written as text still count', () async {
      await open();
      room.matrixRoom.setState(matrix.Event(
        type: 'm.room.power_levels',
        stateKey: '',
        eventId: r'$levels',
        senderId: alice,
        originServerTs: DateTime(2026),
        content: {
          'users': {alice: '100', '@bob:x.org': 50, '@eve:x.org': 'lots'}
        },
        room: room.matrixRoom,
      ));
      expect(
          room
              .importantMembers()
              .map((m) => (m.$1.identifier, (m.$2 as MatrixRole).powerLevel)),
          [(alice, 100), ('@bob:x.org', 50)]);
    });

    test('an emoji whose address cannot be read is left out of its pack',
        () async {
      await open();
      final pack =
          MatrixEmoticonPack(client.getComponent()!, '', <String, dynamic>{
        'images': <String, dynamic>{
          'broken': <String, dynamic>{'url': 'http://[::bad'},
          'empty': <String, dynamic>{'url': ''},
          'fine': <String, dynamic>{'url': 'mxc://x.org/fine'},
        },
        'pack': <String, dynamic>{'avatar_url': 'http://[::bad'},
      });
      expect(pack.emotes.map((e) => e.shortcode), ['fine']);
      expect(pack.image, isNull);
    });
  });

  group('a space follows the server', () {
    const spaceId = '!space:fakeServer.notExisting';

    Map<String, Object?> state(
            String type, String key, Map<String, Object?> content, String id) =>
        {
          'type': type,
          'state_key': key,
          'event_id': id,
          'sender': alice,
          'origin_server_ts': 1000,
          'content': content,
        };

    Future<void> syncSpace(Map<String, Object?> rooms) async {
      final mx = client.getMatrixClient();
      await mx.database
          .transaction(() => mx.handleSync(matrix.SyncUpdate.fromJson({
                'next_batch': 's_${DateTime.now().microsecondsSinceEpoch}',
                'rooms': rooms,
              })));
      await pumpEventQueue();
    }

    Map<String, Object?> child(Map<String, Object?> content, String id) =>
        state('m.space.child', room.identifier, content, id);

    setUp(() async {
      await open();
      await syncSpace({
        'join': {
          spaceId: {
            'state': {
              'events': [
                state('m.room.create', '', {'type': 'm.space'}, r'$create'),
                state('m.room.member', client.getMatrixClient().userID!,
                    {'membership': 'join'}, r'$join'),
                child({
                  'via': ['fakeServer.notExisting']
                }, r'$child'),
              ]
            },
          }
        }
      });
      expect(client.getSpace(spaceId)!.rooms, [room]);
    });

    test('a channel an admin takes out is out', () async {
      final space = client.getSpace(spaceId)!;
      await syncSpace({
        'join': {
          spaceId: {
            'timeline': {
              'events': [child({}, r'$gone')]
            }
          }
        }
      });
      expect(space.rooms, isEmpty);
      expect(space.containsRoom(room.identifier), isFalse,
          reason: "or Home's list keeps leaving it out");
    });

    test('a space we were removed from leaves the sidebar', () async {
      await syncSpace({
        'leave': {
          spaceId: {
            'timeline': {
              'events': [
                state('m.room.member', client.getMatrixClient().userID!,
                    {'membership': 'leave'}, r'$kick')
              ]
            }
          }
        }
      });
      expect(client.spaces, isEmpty);
      expect(client.hasSpace(spaceId), isFalse);
    });
  });
}
