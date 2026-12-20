@TestOn('vm')
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:rooster/client/components/push_notification/notification_content.dart';
import 'package:rooster/client/components/push_notification/notification_manager.dart';
import 'package:rooster/client/components/push_notification/notifier.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/client/space.dart';
import 'package:rooster/ui/atoms/notification_badge.dart';
import 'package:rooster/ui/molecules/space_selector.dart';
import 'package:rooster/ui/organisms/notifications/space_message_toasts.dart';
import 'package:rooster/utils/event_bus.dart';

import '../matrix_threads/harness.dart';

class _SystemNotifier extends Fake implements Notifier {
  final shown = <NotificationContent>[];

  @override
  Future<void> notify(NotificationContent notification) async {
    shown.add(notification);
  }
}

Future<(Space, Space, MatrixRoom)> _account() async {
  final (_, client, room) = await threadAccount();
  final mx = client.matrixClient;
  matrix.MatrixEvent state(
          String type, String key, Map<String, Object?> content) =>
      matrix.MatrixEvent(
        type: type,
        stateKey: key,
        content: content,
        senderId: alice,
        originServerTs: DateTime.now(),
        eventId: '\$$type-$key-${content.hashCode}',
      );
  matrix.JoinedRoomUpdate space(String name, {bool withRoom = false}) =>
      matrix.JoinedRoomUpdate(state: [
        state('m.room.create', '', {'type': 'm.space'}),
        state('m.room.name', '', {'name': name}),
        if (withRoom)
          state('m.space.child', room.identifier, {
            'via': ['example.org']
          }),
      ]);
  await mx.database.transaction(() => mx.handleSync(matrix.SyncUpdate(
        nextBatch: 'spaces',
        accountData: [
          matrix.BasicEvent(type: 'm.push_rules', content: {
            'global': {
              'underride': [
                {
                  'rule_id': '.m.rule.message',
                  'default': true,
                  'enabled': true,
                  'conditions': [
                    {
                      'kind': 'event_match',
                      'key': 'type',
                      'pattern': 'm.room.message'
                    }
                  ],
                  'actions': ['notify'],
                }
              ]
            }
          })
        ],
        rooms: matrix.RoomsUpdate(join: {
          '!here:example.org': space('Here'),
          '!there:example.org': space('Elsewhere', withRoom: true),
          room.identifier: matrix.JoinedRoomUpdate(state: [
            state('m.room.name', '', {'name': 'general'}),
            state('m.room.member', alice,
                {'membership': 'join', 'displayname': 'Alice'}),
          ]),
        }),
      )));
  await pumpEventQueue();
  expect(client.firstSyncComplete, isTrue);
  return (
    client.getSpace('!here:example.org')!,
    client.getSpace('!there:example.org')!,
    room
  );
}

void main() {
  setUpAll(prepareTests);
  late _SystemNotifier system;
  late bool focused;
  setUp(() {
    focused = true;
    system = _SystemNotifier();
    // ignore: invalid_use_of_visible_for_testing_member
    NotificationManager.notifier = system;
    // ignore: invalid_use_of_visible_for_testing_member
    NotificationManager.forgetShownMessages();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('window_manager'), (call) async => focused);
  });

  testWidgets(
      'a message in another space updates its icon and opens from one toast',
      (tester) async {
    final (here, there, room) = (await tester.runAsync(_account))!;
    await tester.pumpWidget(host(
        SpaceMessageToasts(
          currentSpace: here,
          currentRoom: null,
          child: Center(
              child: SizedBox(
                  width: 64,
                  child: SpaceSelectorState.buildSpaceIcon(
                      space: there,
                      displayName: there.displayName,
                      width: 44))),
        ),
        scroll: false));
    expect(find.byType(NotificationBadge), findsNothing);

    await tester.runAsync(() async {
      final mx = room.matrixRoom.client;
      final event =
          message(room, r'$live', ts: DateTime.now().millisecondsSinceEpoch);
      await mx.database.transaction(() => mx.handleSync(matrix.SyncUpdate(
            nextBatch: 'live',
            rooms: matrix.RoomsUpdate(join: {
              room.identifier: matrix.JoinedRoomUpdate(
                timeline: matrix.TimelineUpdate(events: [event]),
                unreadNotifications: matrix.UnreadNotificationCounts(
                    notificationCount: 12, highlightCount: 1),
              ),
            }),
          )));
      await pumpEventQueue();
    });
    await settle(tester);
    expect(find.text('12'), findsOneWidget);
    expect(Space.badgeCount([here, there, there]), 12);
    expect(find.text('Elsewhere'), findsOneWidget);
    expect(find.text('Alice (general)'), findsOneWidget);
    expect(find.text('hello'), findsOneWidget);
    expect(system.shown, isEmpty);

    final opened = EventBus.openRoom.stream.first;
    await tester.tap(find.text('hello'));
    await tester.pump();
    final args = await opened;
    expect(args.roomId, room.identifier);
    expect(args.clientId, room.client.identifier);
    expect(args.openInSpace, isTrue);
    expect(find.text('hello'), findsNothing);

    await tester.runAsync(() async {
      room.clearUnreadCountsLocally();
      await pumpEventQueue();
    });
    await tester.pump();
    expect(find.byType(NotificationBadge), findsNothing);
  });

  testWidgets('background and same-space messages keep their system route',
      (tester) async {
    final (here, there, room) = (await tester.runAsync(_account))!;
    Future<void> notify(String id) =>
        NotificationManager.notify(MessageNotificationContent(
            senderName: 'Alice',
            senderId: alice,
            roomName: 'general',
            content: id,
            eventId: id,
            roomId: room.identifier,
            clientId: room.client.identifier,
            isDirectMessage: false,
            room: room));
    Future<void> select(Space space) => tester.pumpWidget(host(
        SpaceMessageToasts(
            currentSpace: space, currentRoom: null, child: const SizedBox()),
        scroll: false));

    await select(there);
    await notify('same');
    await select(here);
    focused = false;
    await notify('background');
    focused = true;
    await notify('other');
    await tester.pump();
    expect(system.shown.map((e) => e.content), ['same', 'background']);
    expect(find.text('other'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('other'), findsNothing);
  });
}
