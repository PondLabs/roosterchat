import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:collection/collection.dart';
import 'package:rooster/client/components/component_registry.dart';
import 'package:rooster/client/components/direct_messages/direct_message_component.dart';
import 'package:rooster/client/components/emoticon/emoticon.dart';
import 'package:rooster/client/components/emoticon_recent/recent_emoticon_component.dart';
import 'package:rooster/client/components/petname/petname_component.dart';
import 'package:rooster/client/components/profile/profile_component.dart';
import 'package:rooster/client/components/push_notification/notification_content.dart';
import 'package:rooster/client/components/push_notification/notification_manager.dart';
import 'package:rooster/client/components/component.dart';
import 'package:rooster/client/components/room_component.dart';
import 'package:rooster/client/components/user_color/user_color_component.dart';
import 'package:rooster/client/matrix/components/threads/matrix_thread_unread.dart';
import 'package:rooster/client/matrix/components/calendar_room_component/matrix_calendar_room_component.dart';
import 'package:rooster/client/matrix/components/emoticon/matrix_room_emoticon_component.dart';
import 'package:rooster/client/matrix/components/read_receipts/matrix_read_receipt_component.dart';
import 'package:rooster/client/matrix/components/sidebar_entries/matrix_room_marked_unread.dart';
import 'package:rooster/client/matrix/components/typing_indicators/matrix_typing_indicators_component.dart';
import 'package:rooster/client/matrix/components/user_presence/matrix_user_presence.dart';
import 'package:rooster/client/matrix/matrix_attachment.dart';
import 'package:rooster/client/matrix/media/matrix_attachment_files.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/matrix/matrix_member.dart';
import 'package:rooster/client/matrix/matrix_mxc_image_provider.dart';
import 'package:rooster/client/matrix/matrix_peer.dart';
import 'package:rooster/client/matrix/matrix_role.dart';
import 'package:rooster/client/matrix/matrix_room_permissions.dart';
import 'package:rooster/client/matrix/matrix_timeline.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_add_reaction.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_call.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_create_room.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_edit.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_edit_calendar.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_emote.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_encrypted.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_membership.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_location_uri.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_message.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_pinned_messages.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_power_levels.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_redaction.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_sticker.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_tombstone.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_canonical_alias.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_guest_access.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_history_visibility.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_join_rules.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_room_avatar.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_room_encryption.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_room_name.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_room_topic.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_server_acl.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_third_party_invite.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_unknown.dart';
import 'package:rooster/client/member.dart';
import 'package:rooster/client/permissions.dart';
import 'package:rooster/client/role.dart';
import 'package:rooster/client/timeline_events/timeline_event.dart';
import 'package:rooster/client/timeline_events/timeline_event_emote.dart';
import 'package:rooster/client/timeline_events/timeline_event_message.dart';
import 'package:rooster/client/timeline_events/timeline_event_sticker.dart';
import 'package:rooster/config/build_config.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/client/matrix/media/async_photo_send.dart';
import 'package:rooster/client/matrix/media/interrupted_photo_uploads.dart';
import 'package:rooster/client/matrix/media/matrix_file_send.dart';
import 'package:rooster/diagnostic/speed_log/text_send_trace.dart';
import 'package:rooster/main.dart';
import 'package:rooster/utils/mime.dart';
import 'package:flutter/material.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:html_unescape/html_unescape.dart';
import 'package:intl/intl.dart';
import 'package:matrix/matrix_api_lite/model/stripped_state_event.dart';

// ignore: implementation_imports
import 'package:matrix/src/utils/markdown.dart' as mx_markdown;

import '../attachment.dart';
import '../client.dart';
import 'package:matrix/matrix.dart' as matrix;

/// The names the Matrix SDK makes up for a room that has none of its own
/// (from its members, or "Empty chat"), in the app's language.
class RoomNameLocalizations extends matrix.MatrixDefaultLocalizations {
  const RoomNameLocalizations();

  static String get labelRoomNameEmpty => Intl.message("Empty chat",
      name: "labelRoomNameEmpty",
      desc: "Name shown for a room that has no name and nobody else in it");

  static String labelRoomNameGroupWith(String names) => Intl.message(
      "Group with $names",
      name: "labelRoomNameGroupWith",
      args: [names],
      desc:
          "Name shown for a room that has no name of its own, with the names of some of its members, separated by commas");

  static String labelRoomNameInvitedBy(String name) => Intl.message(
      "Invited by $name",
      name: "labelRoomNameInvitedBy",
      args: [name],
      desc:
          "Name shown for a room we are invited to that has no name, with who invited us");

  static String labelRoomNameWasDirectChat(String name) => Intl.message(
      "Empty chat (was $name)",
      name: "labelRoomNameWasDirectChat",
      args: [name],
      desc:
          "Name shown for a direct message room everyone else left, with the name of who it was with");

  static String get labelRoomNameUnknownUser => Intl.message("Unknown user",
      name: "labelRoomNameUnknownUser",
      desc:
          "Stands for someone whose name is not known, in a room name made from its members");

  @override
  String get emptyChat => labelRoomNameEmpty;

  @override
  String groupWith(String displayname) => labelRoomNameGroupWith(displayname);

  @override
  String invitedBy(String senderName) => labelRoomNameInvitedBy(senderName);

  @override
  String wasDirectChatDisplayName(String oldDisplayName) =>
      labelRoomNameWasDirectChat(oldDisplayName);

  @override
  String get unknownUser => labelRoomNameUnknownUser;
}

class MatrixRoom extends Room implements RoomSendPreparation {
  // Why a notification was not shown, in the notification debugger
  // (Developer settings).

  static String get messageRoomNotificationShouldNotNotify => Intl.message(
      "shouldNotify returned false",
      name: "messageRoomNotificationShouldNotNotify",
      desc:
          "Notification debugger (Developer settings): why a test notification was not shown. shouldNotify is the name of the check in the code and false its answer: keep both as they are");

  static String get messageRoomNotificationEventTypeIgnored => Intl.message(
      "Event type does not trigger notifications",
      name: "messageRoomNotificationEventTypeIgnored",
      desc:
          "Notification debugger (Developer settings): why a test notification was not shown");

  static String get messageRoomNotificationAndroidPush => Intl.message(
      "Notifications should be handled by a push service on Android, but we are in the desktop notifications handler",
      name: "messageRoomNotificationAndroidPush",
      desc:
          "Notification debugger (Developer settings): why a test notification was not shown on Android, where notifications come from a push service instead");

  static String get messageRoomNotificationNoContent => Intl.message(
      "Notification content was null",
      name: "messageRoomNotificationNoContent",
      desc:
          "Notification debugger (Developer settings): why a test notification was not shown: nothing could be made of the message to show");

  static String get messageRoomNotificationOwnMessage => Intl.message(
      "Message came from a user logged in to this client",
      name: "messageRoomNotificationOwnMessage",
      desc:
          "Notification debugger (Developer settings): why a test notification was not shown: the message was sent by one of our own accounts in the app");

  static String get messageRoomNotificationTooOld => Intl.message(
      "Message is over 10 minutes old",
      name: "messageRoomNotificationTooOld",
      desc:
          "Notification debugger (Developer settings): why a test notification was not shown");

  static String get messageRoomNotificationPushRules => Intl.message(
      "Did not pass push rules",
      name: "messageRoomNotificationPushRules",
      desc:
          "Notification debugger (Developer settings): why a test notification was not shown: the account's notification rules (Matrix push rules) say not to");

  late matrix.Room _matrixRoom;

  late String _displayName;

  late MatrixRoomPermissions _permissions;

  final StreamController<void> _onUpdate = StreamController.broadcast();

  final StreamController<void> onTimelineLoaded = StreamController.broadcast();

  late final List<RoomComponent<MatrixClient, MatrixRoom>> _components;

  ImageProvider? _avatar;

  @override
  String? get avatarId => _matrixRoom.avatar?.toString();

  late MatrixClient _client;

  MatrixTimeline? _timeline;

  matrix.Room get matrixRoom => _matrixRoom;

  @override
  String get displayName =>
      // The leading # of an alias-like name goes; a name that is only "#"
      // stays, since an empty name broke the sidebar entry.
      _displayName.startsWith("#") && _displayName.length > 1
          ? _displayName.substring(1)
          : _displayName;

  @override
  Stream<void> get onUpdate => _onUpdate.stream;

  @override
  Permissions get permissions => _permissions;

  @override
  bool get isE2EE => _matrixRoom.encrypted;

  // With per-thread counts (Matrix v1.4), the server's room counts leave
  // out the threads; the room's badge still counts them.
  @override
  int get highlightedNotificationCount =>
      _matrixRoom.highlightCount +
      _matrixRoom.unreadThreadNotifications.values
          .fold(0, (sum, counts) => sum + (counts.highlightCount ?? 0));

  @override
  int get notificationCount =>
      _matrixRoom.notificationCount +
      _matrixRoom.unreadThreadNotifications.values
          .fold(0, (sum, counts) => sum + (counts.notificationCount ?? 0));

  /// Clears this room's unread counts without waiting for the next sync.
  ///
  /// The homeserver owns these counts and only reports them in `/sync`. Until
  /// that response arrives, a room the user has just read keeps its badge on
  /// screen. Mirroring the read locally clears it now; the next sync confirms
  /// the same value and remains authoritative. A room marked unread by hand
  /// loses its mark here too: the spec's "reset when a read receipt is
  /// sent".
  ///
  /// [threads] clears the threads' counts too, for a receipt that reads
  /// them all (one without `thread_id`).
  void clearUnreadCountsLocally({bool threads = false}) {
    MatrixMarkedUnread.clearOnRead(_matrixRoom);
    final changed =
        _matrixRoom.notificationCount > 0 || _matrixRoom.highlightCount > 0;
    _matrixRoom.notificationCount = 0;
    _matrixRoom.highlightCount = 0;
    if (threads) MatrixThreadUnread.clearAllLocally(_matrixRoom);

    _countsChangedLocally(changed || threads);
  }

  /// A thread of this room was read here and its counts cleared
  /// ([MatrixThreadUnread.clearLocally]): the room's badge counts them.
  void threadCountsClearedLocally() => _countsChangedLocally(true);

  void _countsChangedLocally(bool changed) {
    _onUpdate.add(null);

    if (changed) {
      // The DM rail, the header dot and the taskbar count filter and read
      // from this list, not from each room's update stream.
      client
          .getComponent<DirectMessagesComponent>()
          ?.notificationCountsChanged();
    }
  }

  late DateTime _lastStateEventTimestamp;
  @override
  DateTime get lastEventTimestamp => lastEvent == null
      ? _lastStateEventTimestamp
      : lastEvent?.originServerTs ?? DateTime.fromMillisecondsSinceEpoch(0);

  @override
  TimelineEvent? lastEvent;

  @override
  TimelineEvent? lastMessage;

  @override
  Iterable<String> get memberIds =>
      _matrixRoom.getParticipants([matrix.Membership.join]).map((e) => e.id);

  @override
  String get developerInfo =>
      const JsonEncoder.withIndent('  ').convert(_matrixRoom.states);

  Color? hashColor;
  @override
  Color get defaultColor {
    var comp = client.getComponent<DirectMessagesComponent>();
    if (comp?.isRoomDirectMessage(this) == true) {
      var user = comp?.getDirectMessagePartnerId(this);
      if (user != null) {
        var member = getMember(user);
        if (member != null) {
          return member.defaultColor;
        }
      }
    }

    if (hashColor != null) return hashColor!;

    hashColor = MatrixPeer.hashColor(identifier);

    return hashColor!;
  }

  // cache the result of push rule because this was becoming an expensive operation for ui stuff
  matrix.PushRuleState? _pushRule;
  @override
  PushRule get pushRule {
    if (_pushRule == null) {
      _pushRule = _matrixRoom.pushRuleState;
    }

    switch (_pushRule!) {
      case matrix.PushRuleState.notify:
        return PushRule.notify;
      case matrix.PushRuleState.mentionsOnly:
        return PushRule.mentionsOnly;
      case matrix.PushRuleState.dontNotify:
        return PushRule.dontNotify;
    }
  }

  @override
  Future<void> setPushRule(PushRule rule) async {
    var newRule = _matrixRoom.pushRuleState;

    switch (rule) {
      case PushRule.notify:
        newRule = matrix.PushRuleState.notify;
        break;
      case PushRule.mentionsOnly:
        newRule = matrix.PushRuleState.mentionsOnly;
        break;
      case PushRule.dontNotify:
        newRule = matrix.PushRuleState.dontNotify;
        break;
    }

    await _matrixRoom.setPushRuleState(newRule);
    _pushRule = _matrixRoom.pushRuleState;
    _notifyUpdate();
  }

  @override
  ImageProvider<Object>? get avatar {
    final comp = client.getComponent<DirectMessagesComponent>();

    if (comp == null) {
      return _avatar;
    }

    if (comp.isRoomDirectMessage(this)) {
      final partner = comp.getDirectMessagePartnerId(this);
      if (partner != null) {
        return getMemberOrFallback(partner).avatar;
      }
    }

    return _avatar;
  }

  @override
  Client get client => _client;

  @override
  String get identifier => _matrixRoom.id;

  @override
  Timeline? get timeline => _timeline;

  /// Everything this wrapper listens to on the SDK client, cancelled in
  /// [close]: a room that sync dropped (left, kicked, upgraded) used to keep
  /// three of these for the life of the app, converting every event and
  /// running every notification of a room it no longer stood for.
  final List<StreamSubscription> _subscriptions = [];

  MatrixRoom(
      MatrixClient client, matrix.Room room, matrix.Client matrixClient) {
    _matrixRoom = room;
    _client = client;

    _updateDisplayName();
    _components = ComponentRegistry.getMatrixRoomComponents(client, this);

    // Do not eagerly call _matrixRoom.postLoad() for every joined room at
    // startup: sidebar state is preloaded via importantStateEvents, and
    // opening a room's timeline/settings calls postLoad() on demand. Voice
    // channels and direct chats are the exception, below.

    _lastStateEventTimestamp = DateTime.fromMillisecondsSinceEpoch(0);
    matrix.Event? latest = room.lastEvent;

    if (latest != null) {
      lastEvent = convertEvent(latest);

      if (latest.type == matrix.EventTypes.Message) {
        lastMessage = lastEvent;
      }
    }

    updateAvatar();

    _subscriptions.addAll([
      _matrixRoom.client.onRoomState.stream
          .where((event) => event.roomId == _matrixRoom.id)
          .listen(onRoomStateUpdated),
      _matrixRoom.client.onSync.stream
          .where((i) => i.rooms?.join?.containsKey(_matrixRoom.id) == true)
          .listen(onRoomSyncUpdate),
      // Before Sliding Sync is used, the SDK drops the per-thread counts
      // `/v3/sync` left (MSC4186 has none), also in rooms its answers do
      // not name yet: their badges are drawn again without them.
      _matrixRoom.client.onSyncTransportChanged.stream
          .where((transport) => transport == matrix.SyncTransport.slidingSync)
          .listen((_) => _notifyUpdate()),
      _matrixRoom.client.onEvent.stream
          .where((event) => event.roomID == _matrixRoom.id)
          .listen(onEvent),
      _matrixRoom.client.onNotification.stream
          .where((event) => event.roomId == _matrixRoom.id)
          .listen(onNotification),
    ]);

    _permissions = MatrixRoomPermissions(_matrixRoom);

    // These show people (names, avatars) without being opened, and the SDK
    // keeps members, and their changes, out of a partial room's memory.
    if (roomType == RoomType.voipRoom || _matrixRoom.isDirectChat) {
      unawaited(_matrixRoom.postLoad().then((_) => _notifyUpdate(),
          onError: (Object e, StackTrace s) => Log.onError(e, s,
              content: "Could not load the members of a room")));
    }
  }

  Future<void> updateAvatar({bool fromCache = true}) async {
    if (_matrixRoom.avatar != null) {
      _avatar = MatrixMxcImage(_matrixRoom.avatar!, _matrixRoom.client,
          thumbnailHeight: 64, fullResHeight: 128, autoLoadFullRes: false);
    } else if (_matrixRoom.isDirectChat) {
      var user = _matrixRoom
          .unsafeGetUserFromMemoryOrFallback(_matrixRoom.directChatMatrixID!);
      var url = user.avatarUrl;
      if (url != null) {
        _avatar = MatrixMxcImage(url, _matrixRoom.client,
            thumbnailHeight: 64, fullResHeight: 128, autoLoadFullRes: false);
      }
    }

    _notifyUpdate();
  }

  void onEvent(matrix.EventUpdate eventUpdate) async {
    if (eventUpdate.roomID != identifier) {
      return;
    }
    // Backwards history pagination never updates the room's latest event.
    if (eventUpdate.type == matrix.EventUpdateType.history) {
      return;
    }

    if (eventUpdate.content["type"] == matrix.EventTypes.Message) {
      final eventId = eventUpdate.content['event_id'];
      // Avoid a database round-trip when the SDK already holds this event as
      // the room's lastEvent in memory.
      final last = matrixRoom.lastEvent;
      final roomEvent = (last != null && last.eventId == eventId)
          ? last
          : await matrixRoom.getEventById(eventId);

      if (roomEvent == null) {
        return;
      }

      var event = convertEvent(roomEvent);
      var changed = false;
      if (lastEvent == null ||
          event.originServerTs.isAfter(lastEvent!.originServerTs)) {
        lastEvent = event;
        changed = true;
      }

      if (event is TimelineEventMessage ||
          event is TimelineEventSticker ||
          event is TimelineEventEmote) {
        if (lastMessage == null ||
            event.originServerTs.isAfter(lastMessage!.originServerTs)) {
          lastMessage = event;
          changed = true;
        }
      }

      if (changed) {
        _notifyUpdate();
      }
    }
  }

  void onNotification(matrix.Event matrixEvent) {
    var event = convertEvent(matrixEvent);

    handleNotification(event);
  }

  Future<void> handleNotification(TimelineEvent event,
      {Function(String reason)? onNotificationRejected}) async {
    if (!shouldNotify(event, onNotificationRejected: onNotificationRejected)) {
      onNotificationRejected?.call(messageRoomNotificationShouldNotNotify);
      return;
    }

    if (event is MatrixTimelineEventCall ||
        event is MatrixTimelineEventUnknown) {
      onNotificationRejected?.call(messageRoomNotificationEventTypeIgnored);
      return;
    }

    if (event is TimelineEventMessage || event is TimelineEventSticker) {
      // let push notifications handle it
      if (BuildConfig.ANDROID) {
        onNotificationRejected?.call(messageRoomNotificationAndroidPush);
        return;
      }

      var notification =
          await MessageNotificationContent.fromEvent(event, this);
      if (notification != null) {
        notification.mentionsMe = _matrixRoom.client.pushruleEvaluator
            .match((event as MatrixTimelineEvent).event)
            .highlight;
        NotificationManager.notify(notification,
            onNotificationRejected: onNotificationRejected);
      } else {
        onNotificationRejected?.call(messageRoomNotificationNoContent);
      }
    }
  }

  @override
  bool shouldNotify(TimelineEvent event,
      {Function(String reason)? onNotificationRejected}) {
    if ((client as MatrixClient).firstSyncComplete == false) {
      return false;
    }

    // never notify for a message that came from an account we are logged in to!
    if (clientManager?.clients
            .any((element) => element.self?.identifier == event.senderId) ==
        true) {
      onNotificationRejected?.call(messageRoomNotificationOwnMessage);
      return false;
    }

    var timeDiff = DateTime.now().difference(event.originServerTs);

    // dont notify if we are receiving an old message
    if (timeDiff.inMinutes > 10) {
      onNotificationRejected?.call(messageRoomNotificationTooOld);
      return false;
    }

    var evaluator = _matrixRoom.client.pushruleEvaluator;
    var match = evaluator.match((event as MatrixTimelineEvent).event);

    if (match.notify == false) {
      onNotificationRejected?.call(messageRoomNotificationPushRules);
    }

    return match.notify;
  }

  @override
  Future<List<ProcessedAttachment>> processAttachments(
      List<PendingFileAttachment> attachments) async {
    // An attachment whose file could not be read is left out, not a crash
    // of the whole send.
    final processed = await Future.wait(attachments.map(processAttachment));
    return processed.nonNulls.toList();
  }

  /// The files to send for [attachment], reusing its picture's
  /// preparation (see `media/matrix_attachment_files.dart`).
  Future<MatrixProcessedAttachment?> processAttachment(
          PendingFileAttachment attachment) =>
      matrixFilesForAttachment(attachment);

  /// Readies an encrypted room's outbound session ahead of a send: the
  /// SDK's own preparation, the one it runs on a typing notice and that
  /// every send runs anyway (load the session, rotate it when due, create
  /// it and share its key when missing), only earlier. Keys for a device
  /// that appeared since are still sent by the send itself. Only tests
  /// replace it, to count preparations without vodozemac.
  static Future<void> Function(matrix.Room room) prepareOutboundSession =
      _prepareOutboundSessionWithSdk;

  static Future<void> _prepareOutboundSessionWithSdk(matrix.Room room) async {
    final encryption = room.client.encryption;
    if (encryption == null || !room.client.encryptionEnabled) return;
    await encryption.keyManager.prepareOutboundGroupSession(room.id);
  }

  /// Whether this account tells the room when it types: the room's own
  /// setting, else the account's (`MatrixTypingIndicatorsComponent`). Not
  /// known counts as off.
  bool get _sendsTypingNotices =>
      getComponent<MatrixTypingIndicatorsComponent>()
          ?.typingIndicatorEnabledForRoom ??
      _client
          .getComponent<MatrixUserPresenceComponent>()
          ?.typingIndicatorEnabled ??
      false;

  /// The preparation in flight, shared by every trigger in this room:
  /// true once it readied the session, false when it failed.
  Future<bool>? _preparingSession;

  /// Starts [prepareOutboundSession] in an encrypted room, unless one is in
  /// flight. The SDK makes the session once even when its own preparation
  /// (on a typing notice) or a send asks at the same time: they wait for
  /// the same creation, so no message leaves before the session is ready.
  ///
  /// Only while this account sends typing notices here: a session made
  /// ahead sends its key to the others' devices, which tells them as much
  /// as a typing notice would. With the notices off, the session is made
  /// at Send, by the send itself.
  @override
  void prepareToSend() {
    if (!_matrixRoom.encrypted || _preparingSession != null) return;
    if (!_sendsTypingNotices) return;
    // In a microtask, so a preparation that ends at once still clears the
    // one in flight after it was set.
    _preparingSession =
        Future.microtask(() => prepareOutboundSession(_matrixRoom))
            .then((_) => true, onError: (Object _) {
      // The send prepares the session again, and reports its own failure.
      // The error's text can hold the room's id: not logged.
      Log.w('Could not prepare the encryption session ahead of a send');
      return false;
    }).whenComplete(() => _preparingSession = null);
  }

  @override
  Future<TimelineEvent?> sendMessage(
      {String? message,
      TimelineEvent? inReplyTo,
      TimelineEvent? replaceEvent,
      String? threadRootEventId,
      String? threadLastEventId,
      Map<String, dynamic>? fileExtraContent,
      List<ProcessedAttachment>? processedAttachments}) async {
    final replyingTo = await _replyTarget(inReplyTo);
    final files = (processedAttachments ?? const <ProcessedAttachment>[])
        .whereType<MatrixProcessedAttachment>()
        .toList();

    // One file with text, neither a reply nor an edit: the text is the
    // file's caption (v1.10, MSC2530), in its `body` (and formatted body),
    // while `filename` keeps the file's own name.
    final caption = message != null &&
            message.trim().isNotEmpty &&
            files.length == 1 &&
            inReplyTo == null &&
            replaceEvent == null
        ? _textContent(message, replyingTo: null)
        : null;

    // Each file goes on its own, its failure caught and shown on its
    // pending message (see media/matrix_file_send.dart).
    for (final file in files) {
      unawaited(sendMatrixAttachment(_matrixRoom, file,
          threadLastEventId: threadLastEventId,
          threadRootEventId: threadRootEventId,
          extraContent: caption == null
              ? fileExtraContent
              : {...?fileExtraContent, ...caption}));
    }

    if (caption == null && message != null && message.trim().isNotEmpty) {
      final event = <String, dynamic>{
        'msgtype': matrix.MessageTypes.Text,
        ..._textContent(message, replyingTo: replyingTo),
      };

      // The SDK makes the same transaction id when given none; ours lets the
      // speed log see the local echo (docs/speed-log.md).
      final txid = _matrixRoom.client.generateUniqueTransactionId();
      final trace = TextSendTrace.current;
      final preparation = _preparingSession;
      TextSendTrace.guard(
          () => trace?.sending(_matrixRoom, txid, preparation: preparation));
      String? id;
      try {
        id = await _matrixRoom.sendEvent(event,
            txid: txid,
            inReplyTo: replyingTo,
            editEventId: replaceEvent?.eventId,
            threadLastEventId: threadLastEventId,
            threadRootEventId: threadRootEventId);
      } finally {
        TextSendTrace.guard(() {
          trace?.sent(ok: id != null);
          if (_matrixRoom.isSendCancelled(txid)) trace?.cancelled();
        });
      }

      if (id != null) {
        var event = await _matrixRoom.getEventById(id);
        return convertEvent(event!);
      }
    }

    return null;
  }

  /// [message]'s `body`, its formatted body when the markdown made one,
  /// and its `m.mentions`: a text message's content, or a file's caption.
  Map<String, dynamic> _textContent(String message,
      {required matrix.Event? replyingTo}) {
    final content = <String, dynamic>{'body': message};

    var emoticons = getComponent<MatrixRoomEmoticonComponent>();
    final html = mx_markdown.markdown(message,
        getEmotePacks: emoticons != null
            ? () => emoticons.getEmotePacksFlat(matrix.ImagePackUsage.emoticon)
            : null,
        getMention: _matrixRoom.getMention);

    if (HtmlUnescape().convert(html.replaceAll(RegExp(r'<br />\n?'), '\n')) !=
        message) {
      content['format'] = 'org.matrix.custom.html';
      content['formatted_body'] = html;
    }

    var document = html_parser.parse(html);

    var mentionsList = _findEventMentions(document);

    var mentions = {};

    if (mentionsList.contains("@room")) {
      mentions["room"] = true;
      mentionsList.remove("@room");
    }

    // A reply calls on whoever it answers, as the Matrix spec has it (and
    // as Discord does): they are notified and see it highlighted.
    if (replyingTo != null &&
        replyingTo.senderId != _matrixRoom.client.userID) {
      mentionsList.add(replyingTo.senderId);
    }

    if (mentionsList.isNotEmpty) {
      mentions["user_ids"] = mentionsList.toList();
    }

    content["m.mentions"] = mentions;
    return content;
  }

  /// Sends [location] as an `m.location` message, with the
  /// extensible-events fields (MSC3488) other clients read: a pin the
  /// person placed, not where their device is. Returns the event's id.
  Future<String?> sendLocation(MatrixLocationUri location,
      {String? description, String? threadRootEventId}) {
    final text = description?.trim();
    final hasText = text != null && text.isNotEmpty;
    final geoUri = location.geoUri;
    // Not translated: what other clients show without m.location; the URI
    // reads the same in every language.
    final body = hasText ? text : geoUri;
    return _matrixRoom.sendEvent({
      'msgtype': matrix.MessageTypes.Location,
      'body': body,
      'geo_uri': geoUri,
      'org.matrix.msc3488.location': {
        'uri': geoUri,
        if (hasText) 'description': text,
      },
      'org.matrix.msc3488.asset': {'type': 'm.pin'},
      'org.matrix.msc1767.text': body,
      'org.matrix.msc3488.ts': DateTime.now().millisecondsSinceEpoch,
    }, threadRootEventId: threadRootEventId);
  }

  /// The event a reply goes to: the one already held, not looked up again
  /// before the reply's echo. An own message still being sent is held
  /// under its transaction id, which is no event id: the reply waits for
  /// the server's id. One that failed or was cancelled never reached the
  /// server, and the reply goes without the relation.
  Future<matrix.Event?> _replyTarget(TimelineEvent? inReplyTo) async {
    if (inReplyTo == null) return null;
    if (inReplyTo is! MatrixTimelineEvent) {
      return _matrixRoom.getEventById(inReplyTo.eventId);
    }
    final held = inReplyTo.event;
    if (held.status.isError) return null;
    if (!held.status.isSending) return held;
    return _onceSent(held.transactionId ?? held.eventId);
  }

  /// The own message [txid] as the server took it, once its send ends;
  /// null when it failed, was cancelled, or ended before this was asked.
  Future<matrix.Event?> _onceSent(String txid) async {
    final done = Completer<matrix.Event?>();
    void end(matrix.Event? event) {
      if (!done.isCompleted) done.complete(event);
    }

    final listening = [
      _matrixRoom.client.onTimelineEvent.stream.listen((event) {
        if (event.roomId != _matrixRoom.id ||
            (event.transactionId ?? event.eventId) != txid) {
          return;
        }
        if (event.status.isSent) end(event);
        if (event.status.isError) end(null);
      }),
      _matrixRoom.onSendCancelled.listen((cancelled) {
        if (cancelled == txid) end(null);
      }),
    ];
    if (!_matrixRoom.sendingQueueEventsByTxId.contains(txid)) end(null);
    try {
      return await done.future;
    } finally {
      for (final subscription in listening) {
        await subscription.cancel();
      }
    }
  }

  TimelineEvent convertEvent(matrix.Event event, {matrix.Timeline? timeline}) {
    var c = client as MatrixClient;
    try {
      if (event.redacted) {
        return MatrixTimelineEventUnknown(event, client: c);
      }

      if (event.type == matrix.EventTypes.Message) {
        if (event.relationshipType == "m.replace")
          return MatrixTimelineEventEdit(event, client: c);
        if (event.content["chat.commet.type"] == "chat.commet.sticker" &&
            event.content['url'] is String)
          return MatrixTimelineEventSticker(event, client: c);

        if (event.messageType == "m.emote")
          return MatrixTimelineEventEmote(event, client: c);

        return MatrixTimelineEventMessage(event, client: c);
      }

      final result = switch (event.type) {
        matrix.EventTypes.Sticker =>
          event.content['url'] is String || event.content.containsKey('file')
              ? MatrixTimelineEventSticker(event, client: c)
              : null,
        matrix.EventTypes.Encrypted =>
          MatrixTimelineEventEncrypted(event, client: c),
        matrix.EventTypes.RoomCreate =>
          MatrixTimelineEventCreateRoom(event, client: c),
        matrix.EventTypes.RoomPowerLevels =>
          MatrixTimelineEventPowerLevels(event, client: c),
        matrix.EventTypes.Reaction =>
          MatrixTimelineEventAddReaction(event, client: c),
        matrix.EventTypes.RoomMember =>
          MatrixTimelineEventMembership(event, client: c),
        matrix.EventTypes.Redaction =>
          MatrixTimelineEventRedaction(event, client: c),
        matrix.EventTypes.CallInvite =>
          MatrixTimelineEventCall(event, client: c),
        matrix.EventTypes.CallAnswer =>
          MatrixTimelineEventCall(event, client: c),
        matrix.EventTypes.CallHangup =>
          MatrixTimelineEventCall(event, client: c),
        matrix.EventTypes.CallReject =>
          MatrixTimelineEventCall(event, client: c),
        matrix.EventTypes.RoomPinnedEvents =>
          MatrixTimelineEventPinnedMessages(event, client: c),
        matrix.EventTypes.RoomTombstone =>
          MatrixTimelineEventTombstone(event, client: c),
        matrix.EventTypes.RoomName =>
          MatrixTimelineEventRoomName(event, client: c),
        matrix.EventTypes.RoomTopic =>
          MatrixTimelineEventRoomTopic(event, client: c),
        matrix.EventTypes.RoomAvatar =>
          MatrixTimelineEventRoomAvatar(event, client: c),
        matrix.EventTypes.Encryption =>
          MatrixTimelineEventRoomEncryption(event, client: c),
        matrix.EventTypes.RoomJoinRules =>
          MatrixTimelineEventJoinRules(event, client: c),
        matrix.EventTypes.HistoryVisibility =>
          MatrixTimelineEventHistoryVisibility(event, client: c),
        matrix.EventTypes.GuestAccess =>
          MatrixTimelineEventGuestAccess(event, client: c),
        matrix.EventTypes.RoomCanonicalAlias =>
          MatrixTimelineEventCanonicalAlias(event, client: c),
        // The SDK has no constants for these two.
        "m.room.server_acl" => MatrixTimelineEventServerAcl(event, client: c),
        "m.room.third_party_invite" =>
          MatrixTimelineEventThirdPartyInvite(event, client: c),
        "chat.commet.calendar_events" =>
          MatrixTimelineEventEditCalendar(event, client: c),
        _ => null
      };

      if (result != null) {
        return result;
      } else {
        return MatrixTimelineEventUnknown(event, client: c);
      }
    } catch (err, trace) {
      Log.e("Failed to parse event ${event.eventId} in room ${event.roomId}");
      Log.onError(err, trace, content: "Failed to parse event: ${event.type}");
      return MatrixTimelineEventUnknown(event, client: c);
    }
  }

  @override
  Future<void> enableE2EE() async {
    await _matrixRoom.enableEncryption();
  }

  @override
  Future<void> setDisplayName(String newName) async {
    _displayName = newName;
    _notifyUpdate();
    await _matrixRoom.setName(newName);
  }

  @override
  Color getColorOfUser(String userId) {
    return client.getComponent<UserColorComponent>()?.getColor(userId) ??
        MatrixPeer.hashColor(userId);
  }

  @override
  Future<TimelineEvent?> addReaction(
      TimelineEvent reactingTo, Emoticon reaction) async {
    var recent = client.getComponent<RecentEmoticonComponent>();
    recent?.reactedEmoticon(this, reaction);

    // Our own txid is the local echo's event id until the server answers, so
    // removing the reaction meanwhile can wait for the real id
    final txid = _matrixRoom.client.generateUniqueTransactionId();
    final send =
        _matrixRoom.sendReaction(reactingTo.eventId, reaction.key, txid: txid);
    _pendingReactionSends[txid] = send;

    String? id;
    try {
      id = await send;
    } finally {
      _pendingReactionSends.remove(txid);
    }

    if (id != null) {
      // Null when the server does not hand it back: the reaction is sent
      // all the same.
      var event = await _matrixRoom.getEventById(id);
      return event == null ? null : convertEvent(event);
    }

    return null;
  }

  final Map<String, Future<String?>> _pendingReactionSends = {};

  /// The server's event id for a reaction still being sent as [txid], or null
  /// when this session isn't sending it.
  Future<String?> reactionSentEventId(String txid) async {
    final send = _pendingReactionSends[txid];
    if (send == null) return null;
    try {
      return await send;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> removeReaction(
      TimelineEvent reactingTo, Emoticon reaction) async {
    return (timeline! as MatrixTimeline).removeReaction(reactingTo, reaction);
  }

  @override
  T? getComponent<T extends RoomComponent>() {
    for (var component in _components) {
      if (component is T) return component as T;
    }

    return null;
  }

  @override
  List<T> getAllComponents<T extends RoomComponent<Client, Room>>() {
    return List.from(_components);
  }

  @override
  Future<void> close() async {
    for (final component in _components) {
      if (component is NeedsClose) (component as NeedsClose).close();
    }
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _onUpdate.close();
    await timeline?.close();
    _timeline = null;
  }

  @override
  Future<Timeline> getTimeline({String? contextEventId}) async {
    final existing = _timeline;
    if (existing != null && contextEventId == null) return existing;
    // The chat and a thread of it opened together both ask: one load between
    // them, or the second to finish closed the first one's under its chat.
    final loading = _loadingTimeline;
    if (loading != null && loading.$1 == contextEventId) return loading.$2;
    final load = _replaceTimeline(contextEventId);
    _loadingTimeline = (contextEventId, load);
    try {
      return await load;
    } finally {
      if (identical(_loadingTimeline?.$2, load)) _loadingTimeline = null;
    }
  }

  (String?, Future<Timeline>)? _loadingTimeline;

  Future<Timeline> _replaceTimeline(String? contextEventId) async {
    final timeline = await _loadTimeline(contextEventId: contextEventId);
    final previous = _timeline;
    _timeline = timeline;
    // The one this replaces kept its SDK subscriptions, and converted every
    // incoming event, for as long as the app ran.
    if (previous != null) await previous.close();
    onTimelineLoaded.add(null);
    return timeline;
  }

  @override
  Future<Timeline> loadTimeline({String? contextEventId}) =>
      _loadTimeline(contextEventId: contextEventId);

  Future<MatrixTimeline> _loadTimeline({String? contextEventId}) async {
    final timeline = MatrixTimeline(client as MatrixClient, this, matrixRoom);
    await timeline.initTimeline(contextEventId: contextEventId);
    return timeline;
  }

  @override
  Future<ImageProvider?> getShortcutImage() async {
    if (avatar != null) return avatar;

    final comp = client.getComponent<DirectMessagesComponent>();

    if (comp?.isRoomDirectMessage(this) == true) {
      var user = await client
          .getComponent<UserProfileComponent>()!
          .getProfile(comp!.getDirectMessagePartnerId(this)!);

      if (user.avatar != null) {
        return user.avatar;
      }
    }

    return client.spaces
        .where((space) => space.containsRoom(identifier))
        .firstOrNull
        ?.avatar;
  }

  @override
  Future<TimelineEvent?> getEvent(String eventId) async {
    var event = await _matrixRoom.getEventById(eventId);
    if (event == null) {
      return null;
    }

    if (event.type == matrix.EventTypes.Encrypted) {
      try {
        await event.requestKey();
      } catch (_) {
        Log.i("Failed to decrypt event: $event");
      }
    }

    return convertEvent(event);
  }

  @override
  List<Member> membersList() {
    var users = _matrixRoom.getParticipants();
    return users.map((e) => MatrixMember(_client, e)).toList();
  }

  @override
  Future<List<Member>> fetchMembersList({bool cache = false}) async {
    var results = await _matrixRoom
        .requestParticipants([matrix.Membership.join], true, cache);

    return results.map((e) => MatrixMember(_client, e)).toList();
  }

  @override
  bool get isMembersListComplete => _matrixRoom.participantListComplete;

  @override
  Member getMemberOrFallback(String id) {
    return MatrixMember(
        _client, _matrixRoom.unsafeGetUserFromMemoryOrFallback(id));
  }

  @override
  Future<Member> fetchMember(String id) async {
    var member = await _matrixRoom.requestUser(id);
    if (member != null) {
      return MatrixMember(_client, member);
    } else {
      return getMemberOrFallback(id);
    }
  }

  static int? _powerLevel(Object? value) => switch (value) {
        final num level => level.toInt(),
        final String level => int.tryParse(level.trim()),
        _ => null,
      };

  @override
  List<(Member, Role)> importantMembers() {
    var state = _matrixRoom.states["m.room.power_levels"]?[""];
    if (state == null) return [];

    // Room versions before 10 took a level as text too ("50").
    final roles = {
      for (final MapEntry(:key, :value)
          in (state.content.tryGetMap<String, Object?>("users") ?? const {})
              .entries)
        if (_powerLevel(value) case final int level) key: level
    };

    var ids = roles.keys;

    List<(Member, MatrixRole)> result = List.empty(growable: true);

    var creationEvent = _matrixRoom.states[matrix.EventTypes.RoomCreate]?[""];
    var creator = creationEvent?.senderId;
    var roomVersion = int.tryParse(_matrixRoom.roomVersion ?? "1");

    if (roomVersion != null && roomVersion >= 12) {
      if (_matrixRoom.roomVersion != null && creator != null) {
        var additionalCreators =
            creationEvent?.content.tryGetList<String>("additional_creators");

        for (var id in [
          creator,
          if (additionalCreators != null) ...additionalCreators
        ]) {
          result.add((getMemberOrFallback(id), MatrixRole(150)));
        }
      }
    }

    result.addAll(ids
        .map((e) => (getMemberOrFallback(e), MatrixRole(roles[e]!)))
        .where((element) => element.$2.rank != 0));

    result.sort((a, b) => b.$2.rank.compareTo(a.$2.rank));

    return result;
  }

  @override
  Role getMemberRole(String identifier) {
    return MatrixRole(_matrixRoom.getPowerLevelByUserId(identifier));
  }

  void _updateDisplayName() {
    _displayName =
        _matrixRoom.getLocalizedDisplayname(const RoomNameLocalizations());

    var comp = client.getComponent<DirectMessagesComponent>();

    if (comp?.isRoomDirectMessage(this) == true) {
      var partner = comp!.getDirectMessagePartnerId(this);

      if (partner != null) {
        var nicknames = client.getComponent<PetNameComponent>();
        if (nicknames != null) {
          var name = nicknames.getPetName(partner);
          if (name != null) {
            _displayName = name;
            return;
          }
        }

        var name =
            matrixRoom.unsafeGetUserFromMemoryOrFallback(partner).displayName;
        if (name != null) {
          _displayName = name;
        }
      }
    }
  }

  void onRoomStateUpdated(({String roomId, StrippedStateEvent state}) event) {
    final type = event.state.type;
    if (type == "m.room.name" ||
        type == "m.room.canonical_alias" ||
        type == "m.room.member") {
      _updateDisplayName();
    }
    if (type == "m.room.name" ||
        type == "m.room.avatar" ||
        type == "m.room.topic") {
      _notifyUpdate();
    }
  }

  /// "Cancel" on a message that failed, or that is being sent and whose
  /// event's request has not left: a file stops in its preparation or its
  /// uploads (the one in flight is aborted), a text leaves the room's
  /// queue, and the message is taken away. Once its event's request has
  /// left the server may have it: nothing changes.
  ///
  /// A photo sent by asynchronous upload (`async_photo_send.dart`) can
  /// also be cancelled after its event was sent, while it uploads: its
  /// uploads stop and the message is taken back (redacted).
  @override
  Future<void> cancelSend(TimelineEvent event) async {
    final mxEvent = event as MatrixTimelineEvent;
    final mx = mxEvent.event;
    final photo = asyncPhotoSendOfEvent(mx);
    if (photo != null && photo.uploading) {
      await photo.cancel();
      return;
    }
    if (!_matrixRoom.canCancelSend(mx.transactionId ?? mx.eventId)) return;
    await mx.cancelSend();
    // A file sent from the composer: no longer shown, its bytes let go.
    final send = AttachmentSends.instance.byTransaction(localId, event.eventId);
    if (send != null) AttachmentSends.instance.remove(send);
    // The failed message left by a photo's asynchronous upload.
    if (photo != null && photo.failedMessageId == mx.eventId) {
      await photo.dismiss();
    }
  }

  /// "Retry" on a failed message. A file is sent again by the SDK
  /// (`Event.sendAgain`): the parts that went up are not uploaded again,
  /// and when all did (its content has their `url`, or `file` in an
  /// encrypted room) only the event is sent, under the same transaction id.
  ///
  /// Throws [AttachmentNoLongerHeld] for a file this device no longer holds
  /// and never uploaded (the app was restarted since it failed): the SDK
  /// would take the message away and throw, and a failed send is never
  /// hidden. The message stays failed; "Cancel" takes it away.
  ///
  /// A second "Retry" on a message already being sent again does nothing:
  /// two sends of one message would race over what the first one kept.
  @override
  Future<void> retrySend(TimelineEvent event) async {
    final mxEvent = event as MatrixTimelineEvent;
    final mx = mxEvent.event;
    if (!_retrying.add(mx.eventId)) return;
    try {
      await _retrySend(mx);
    } finally {
      _retrying.remove(mx.eventId);
    }
  }

  /// The messages "Retry" is sending again, by id.
  final Set<String> _retrying = {};

  Future<void> _retrySend(matrix.Event mx) async {
    // The failed message of a photo the app's closing cut short: nothing
    // to send again, its bytes are gone.
    if (isInterruptedPhotoMessage(mx)) return;
    // A photo whose asynchronous upload failed: a new event, under a new
    // transaction id, to new reservations.
    final photo = asyncPhotoSendOf(_matrixRoom, mx.eventId);
    if (photo != null && photo.failedMessageId == mx.eventId) {
      await photo.retry();
      return;
    }
    final send = AttachmentSends.instance.byTransaction(localId, mx.eventId);
    if (mx.status.isError && _fileMessageTypes.contains(mx.messageType)) {
      if (!_matrixRoom.sendingFilePlaceholders.containsKey(mx.eventId) &&
          !isUploadedFileEvent(mx)) {
        throw const AttachmentNoLongerHeld();
      }
      // Its stage follows the new attempt, and a failure shows again.
      await retryMatrixFile(mx, send);
      return;
    }
    await mx.sendAgain();
  }

  /// The message types the SDK sends again from the file it holds
  /// (`Event.sendAgain`).
  static const _fileMessageTypes = {
    matrix.MessageTypes.Image,
    matrix.MessageTypes.Video,
    matrix.MessageTypes.Audio,
    matrix.MessageTypes.File,
  };

  /// The server's limit on an uploaded file's size (`m.upload.size`), or
  /// null when it sets none or cannot be asked. The SDK keeps the answer
  /// for days, so this usually makes no request.
  Future<int?> maxUploadBytes() async {
    try {
      return (await _matrixRoom.client.getConfig()).mUploadSize;
    } catch (_) {
      return null; // Not known: the server still checks.
    }
  }

  @override
  bool get shouldPreviewMedia {
    switch (_matrixRoom.joinRules) {
      case matrix.JoinRules.public:
        return preferences.previewMediaInPublicRooms.value;

      case matrix.JoinRules.knock:
      case matrix.JoinRules.invite:
      case matrix.JoinRules.private:
        return preferences.previewMediaInPrivateRooms.value;

      case matrix.JoinRules.restricted:
        if (_client.spaces.any((e) =>
            e.visibility is RoomVisibilityPublic &&
            e.containsRoom(_matrixRoom.id))) {
          // if any public space contains this room, consider the room public
          // this is kind of flawed, because there could be public spaces we are not a member of
          return preferences.previewMediaInPublicRooms.value;
        } else {
          return preferences.previewMediaInPrivateRooms.value;
        }

      default:
        return false;
    }
  }

  @override
  Member? getMember(String id) {
    final user = matrixRoom.getState(matrix.EventTypes.RoomMember, id);
    if (user != null) {
      return MatrixMember(_client, user.asUser(matrixRoom));
    }

    return null;
  }

  void onRoomSyncUpdate(matrix.SyncUpdate event) {
    var update = event.rooms?.join?[_matrixRoom.id];

    if (update == null) return;

    // Typing notices and receipts (the ephemeral part) change nothing a
    // listener of this shows: the sidebar, the room panel, the counts. One
    // of those used to rebuild every channel list on every keystroke of
    // someone typing in any room.
    if (update.timeline == null &&
        update.state == null &&
        update.stateAfter == null &&
        update.accountData == null &&
        update.summary == null &&
        update.unreadNotifications == null &&
        update.unreadThreadNotifications == null) {
      return;
    }

    _notifyUpdate();
  }

  /// Tells listeners the room changed; nothing after [close].
  void _notifyUpdate() {
    if (_onUpdate.isClosed) return;
    _onUpdate.add(null);
  }

  @override
  RoomType get roomType => switch (
          matrixRoom.getState(matrix.EventTypes.RoomCreate)?.content['type']) {
        'org.matrix.msc3417.call' => RoomType.voipRoom,
        'chat.commet.photo_album' => RoomType.photoAlbum,
        'chat.commet.calendar' => RoomType.calendar,
        'm.space' => RoomType.space,
        _ => RoomType.defaultRoom,
      };

  @override
  Future<Uri> getShareLink() => _matrixRoom.matrixToInviteLink();

  @override
  bool get isSpecialRoomType =>
      matrixRoom
          .getState(matrix.EventTypes.RoomCreate)
          ?.content
          .containsKey("type") ??
      false;

  @override
  Future<void> banUser(String id) {
    return matrixRoom.ban(id);
  }

  @override
  Future<void> kickUser(String id) {
    return matrixRoom.kick(id);
  }

  @override
  List<Role> get availableRoles => [
        MatrixRole(100),
        MatrixRole(50),
        if (getComponent<MatrixCalendarRoomComponent>()?.hasCalendar == true)
          MatrixRole(25,
              nameOverride: MatrixRole.labelCalendarRoleModerator,
              iconOverride: Icons.calendar_month),
        MatrixRole(0),
      ];

  @override
  Future<void> setMemberRole(String id, Role role) async {
    await matrixRoom.setPower(id, (role as MatrixRole).powerLevel);

    await matrixRoom.waitForRoomInSync();
  }

  @override
  String? get topic => matrixRoom.topic;

  @override
  Future<void> setTopic(String topic) async {
    await matrixRoom.setDescription(topic);
    _notifyUpdate();
  }

  @override
  Future<void> setRoomAvatar(Uint8List bytes, String? mimeType) async {
    String name = "image";

    if (mimeType == null) mimeType = Mime.lookupType("", data: bytes);

    if (mimeType != null) {
      var extension = Mime.extensionFromMime(mimeType);
      name += ".$extension";
    }

    await matrixRoom.setAvatar(matrix.MatrixFile(bytes: bytes, name: name));
    _avatar = MemoryImage(bytes);
    _notifyUpdate();
  }

  @override
  Future<void> markAsRead() async {
    // The open timeline when there is one: an SDK timeline made here held
    // its five subscriptions for ever, once per press.
    var tl = _timeline?.matrixTimeline ?? await matrixRoom.getTimeline();
    var readReceiptComponent = getComponent<MatrixReadReceiptComponent>();

    bool public = true;
    var presenceComp = client.getComponent<MatrixUserPresenceComponent>();

    if (presenceComp?.usePublicReadReceipts != null) {
      public = presenceComp!.usePublicReadReceipts;
    }

    if (readReceiptComponent?.usePublicReadReceiptsForRoom != null) {
      public = readReceiptComponent!.usePublicReadReceiptsForRoom!;
    }

    try {
      var markerEventId = tl.events
          .firstWhereOrNull((e) => e.status == matrix.EventStatus.synced)
          ?.eventId;
      if (markerEventId == null) return;

      await tl.setReadMarker(eventId: markerEventId, public: public);

      // A message that arrived while the marker was in flight is newer than
      // what was marked read; its sync owns the counts.
      if (tl.events
              .firstWhereOrNull((e) => e.status == matrix.EventStatus.synced)
              ?.eventId ==
          markerEventId) {
        // This receipt has no thread, so it reads the threads too.
        clearUnreadCountsLocally(threads: true);
      }
    } catch (e, s) {
      // The server still has the messages unread, so the badge must stay.
      Log.onError(e, s, content: "Could not set the read marker");
    } finally {
      if (tl != _timeline?.matrixTimeline) tl.cancelSubscriptions();
    }
  }

  @override
  String? get lastRead =>
      _matrixRoom.fullyRead.isEmpty ? null : _matrixRoom.fullyRead;

  @override
  RoomVisibility get visibility {
    switch (_matrixRoom.joinRules) {
      case matrix.JoinRules.public:
        return RoomVisibilityPublic();
      case matrix.JoinRules.knock:
        return RoomVisibilityPrivate();
      case matrix.JoinRules.invite:
        return RoomVisibilityPrivate();
      case matrix.JoinRules.private:
        return RoomVisibilityPrivate();
      case matrix.JoinRules.restricted:
        return RoomVisibilityRestricted(matrixRoom
                .getState(matrix.EventTypes.RoomJoinRules)
                ?.content
                .tryGetList<Map<String, dynamic>>("allow")
                ?.map((i) => i.tryGet<String>("room_id"))
                .nonNulls
                .toList() ??
            []);
      case matrix.JoinRules.knockRestricted:
        return RoomVisibilityPrivate();
      case null:
        return RoomVisibilityPublic();
    }
  }

  @override
  Future<void> setVisibility(RoomVisibility visibility) async {
    var state = switch (visibility) {
      final RoomVisibilityPrivate _ => matrix.StateEvent(content: {
          "join_rule": "invite",
        }, type: matrix.EventTypes.RoomJoinRules),
      final RoomVisibilityPublic _ => matrix.StateEvent(
          content: {"join_rule": "public"},
          type: matrix.EventTypes.RoomJoinRules),
      final RoomVisibilityRestricted restricted => matrix.StateEvent(content: {
          "join_rule": "restricted",
          "allow": [
            for (var i in restricted.spaces)
              {"room_id": i, "type": "m.room_membership"},
          ]
        }, type: matrix.EventTypes.RoomJoinRules),
      RoomVisibility() => throw UnimplementedError(),
    };

    await _matrixRoom.client
        .setRoomStateWithKey(_matrixRoom.id, state.type, "", state.content);
  }

  Set<String> _findEventMentions(html_dom.Document document) {
    var result = Set<String>();

    result.addAll(_findChildMentions(document.nodes));

    return result;
  }

  static var roomMentionRegex = RegExp(r'(?<!\w)@room(?!\w)');

  Set<String> _findChildMentions(html_dom.NodeList children) {
    var result = Set<String>();

    for (var child in children) {
      if (child case html_dom.Element element) {
        if (element.localName == "pre" || element.localName == "code") continue;

        if (element.localName == "a") {
          var url = child.attributes["href"];
          if (url != null) {
            var parsed = Uri.tryParse(url);
            try {
              if (parsed?.authority == "matrix.to") {
                var id = parsed!.fragment.substring(1);
                var userId = Uri.decodeQueryComponent(id);

                if (userId.startsWith("@") && userId.isValidMatrixId) {
                  result.add(userId);
                }
              }
            } catch (_) {}
          }
        }
      }

      if (child case html_dom.Text text) {
        var data = text.data;
        if (roomMentionRegex.hasMatch(data)) {
          result.add("@room");
        }
      }

      result.addAll(_findChildMentions(child.nodes));
    }

    return result;
  }

  @override
  bool get isFavorite => matrixRoom.isFavourite;

  @override
  Future<void> setAsFavorite(bool favorite) {
    return matrixRoom.setFavourite(favorite);
  }
}
