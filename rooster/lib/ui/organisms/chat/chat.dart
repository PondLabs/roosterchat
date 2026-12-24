import 'dart:async';
import 'dart:math';

import 'package:rooster/client/attachment.dart';
import 'package:rooster/client/client.dart';
import 'package:rooster/client/components/account_switch_prefix/account_switch_prefix.dart';
import 'package:rooster/client/components/command/command_component.dart';
import 'package:rooster/client/components/emoticon/emoticon.dart';
import 'package:rooster/client/components/emoticon/emoticon_component.dart';
import 'package:rooster/client/components/gif/gif_component.dart';
import 'package:rooster/client/components/gif/gif_search_result.dart';
import 'package:rooster/client/components/read_receipts/read_receipt_component.dart';
import 'package:rooster/client/components/threads/thread_component.dart';
import 'package:rooster/client/components/typing_indicators/typing_indicator_component.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/client/timeline_events/timeline_event.dart';
import 'package:rooster/client/timeline_events/timeline_event_message.dart';
import 'package:rooster/client/timeline_events/timeline_event_sticker.dart';

import 'package:rooster/debug/log.dart';
import 'package:rooster/diagnostic/speed_log/text_send_trace.dart';
import 'package:rooster/main.dart';
import 'package:rooster/ui/molecules/message_input.dart';
import 'package:rooster/ui/organisms/attachment_processor/attachment_processor.dart';
import 'package:rooster/ui/organisms/attachment_processor/picked_files.dart';
import 'package:rooster/ui/navigation/adaptive_dialog.dart';
import 'package:rooster/ui/organisms/chat/chat_view.dart';
import 'package:rooster/ui/organisms/chat/composer_send.dart';
import 'package:rooster/ui/organisms/chat/dropped_files.dart';
import 'package:rooster/ui/organisms/chat/send_location_dialog.dart';
import 'package:rooster/ui/organisms/chat/url_preview_prefetcher.dart';
import 'package:rooster/utils/debounce.dart';
import 'package:rooster/utils/error_utils.dart';
import 'package:rooster/utils/event_bus.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:tiamat/tiamat.dart' as tiamat;

export 'package:rooster/ui/organisms/chat/composer_send.dart'
    show EventInteractionType;

class Chat extends StatefulWidget {
  const Chat(this.room, {this.threadId, this.isBubble = false, super.key});
  final Room room;
  final String? threadId;
  final bool isBubble;
  @override
  State<Chat> createState() => ChatState();
}

class ChatState extends State<Chat> {
  Room get room => widget.room;
  Timeline? _timeline;

  Timeline? get timeline => _timeline;

  ThreadsComponent? threadsComponent;

  String get labelChatPageFileTooLarge => Intl.message(
      "This file is too large to upload!",
      desc:
          "Text that is shown when the user attempts to upload a file that is greater than the allowed size",
      name: "labelChatPageFileTooLarge");

  String get labelChatPageFileTooLargeTitle => Intl.message(
      "Max file size exceeded",
      desc:
          "Title for the dialog that is shown when the user attempts to upload a file that is greater than the allowed size",
      name: "labelChatPageFileTooLargeTitle");

  String get errorTimelineLoadFailed => Intl.message("Error loading timeline",
      name: "errorTimelineLoadFailed",
      desc: "Title of the error shown when a room's messages could not be "
          "loaded");

  String get errorTimelineThreadLoadFailed =>
      Intl.message("Error loading thread timeline",
          name: "errorTimelineThreadLoadFailed",
          desc: "Title of the error shown when a thread's messages could not "
              "be loaded");

  String get labelChatFileFallbackName => Intl.message("File",
      name: "labelChatFileFallbackName",
      desc: "Title of the dialog about a file's location data when the file "
          "has no name");

  String get promptChatSendFile => Intl.message("Send File",
      name: "promptChatSendFile",
      desc: "Button that sends a file even though it holds location data");

  String get promptChatDontSendFile => Intl.message("Don't send file",
      name: "promptChatDontSendFile",
      desc: "Button that keeps a file holding location data from being "
          "sent");

  String messageChatFileHasLocation(String name) => Intl.message(
      "Location data was detected in file '$name', are you sure you want to send?",
      name: "messageChatFileHasLocation",
      args: [name],
      desc: "Asked before sending a file whose metadata says where it was "
          "taken, with the file's name");

  String messageChatFileMetadataUnreadable(String name) => Intl.message(
      "Couldn't read the metadata of file '$name': it may hold location data. Are you sure you want to send?",
      name: "messageChatFileMetadataUnreadable",
      args: [name],
      desc: "Asked before sending a file whose metadata could not be read, "
          "so it may say where the file was taken, with the file's name");

  String errorChatDropNotAttached(String files) => Intl.message(
      "Could not attach $files: folders and unreadable files can't be uploaded.",
      name: "errorChatDropNotAttached",
      args: [files],
      desc: "When files dropped on the chat could not be attached, with "
          "their names separated by commas");

  String get labelChatDropNotAttachedTitle => Intl.message("Not attached",
      name: "labelChatDropNotAttachedTitle",
      desc: "Title of the error shown when files dropped on the chat could "
          "not be attached");

  bool processing = false;
  List<PendingFileAttachment> attachments = List.empty(growable: true);

  EventInteractionType? interactionType;
  TimelineEvent? interactingEvent;

  StreamController<void> onFocusMessageInput = StreamController();
  StreamController<String> setMessageInputText = StreamController();

  StreamSubscription? onFileDroppedSubscription;

  GifComponent? gifs;
  RoomEmoticonComponent? emoticons;
  ReadReceiptComponent? receipts;
  TypingIndicatorComponent? typingIndicators;

  Debouncer typingStatusDebouncer =
      Debouncer(delay: const Duration(seconds: 5));

  final UrlPreviewPrefetcher previewPrefetcher = UrlPreviewPrefetcher();
  DateTime lastSetTyping = DateTime.fromMicrosecondsSinceEpoch(0);

  bool get isThread => widget.threadId != null;

  String? get threadId => widget.threadId;

  bool get isBubble => widget.isBubble;

  @override
  void initState() {
    Log.i(
        "Initializing room timeline for: ${widget.room.displayName} ${widget.threadId ?? ""}");

    onFileDroppedSubscription =
        EventBus.onFileDropped.stream.listen(onFileDropped);
    _open.add(this);

    gifs = room.client.getComponent<GifComponent>();
    emoticons = room.getComponent<RoomEmoticonComponent>();
    threadsComponent = room.client.getComponent<ThreadsComponent>();
    receipts = room.getComponent<ReadReceiptComponent>();
    typingIndicators = room.getComponent<TypingIndicatorComponent>();

    if (widget.threadId != null && threadsComponent != null) {
      loadThreadTimeline();
    } else {
      if (room.timeline != null) {
        _timeline = room.timeline;
      } else {
        loadTimeline();
      }
    }

    super.initState();
  }

  String? get initialEventId =>
      preferences.openRoomsAtLastReadMessage.value ? room.lastRead : null;

  Future<void> loadTimeline() async {
    ErrorUtils.tryRun(context, () async {
      var t = await room.getTimeline(contextEventId: initialEventId);
      if (!mounted) return;
      setState(() {
        _timeline = t;
      });
    }, title: errorTimelineLoadFailed);
  }

  Future<void> loadThreadTimeline() async {
    ErrorUtils.tryRun(context, () async {
      Timeline? timeline = room.timeline;
      timeline ??= await room.getTimeline(contextEventId: initialEventId);

      var threadTimeline = await threadsComponent!.getThreadTimeline(
          roomTimeline: timeline, threadRootEventId: widget.threadId!);
      if (!mounted) {
        await threadTimeline?.close();
        return;
      }
      setState(() {
        _timeline = threadTimeline;
      });
    }, title: errorTimelineThreadLoadFailed);
  }

  @override
  void dispose() {
    previewPrefetcher.dispose();
    Log.i(
        "Disposing room timeline for: ${widget.room.displayName} ${widget.threadId ?? ""}");

    onFileDroppedSubscription?.cancel();
    onFocusMessageInput.close();
    setMessageInputText.close();
    // A thread timeline is this chat's own (the room keeps the main one):
    // left open, it went on collecting replies for the life of the app.
    if (isThread) _timeline?.close();
    _open.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChatView(this);
  }

  void addAttachment(PendingFileAttachment attachment) {
    if (room.client.maxFileSize != null) {
      if (attachment.size != null &&
          attachment.size! > room.client.maxFileSize!) {
        AdaptiveDialog.show(context, builder: (_) {
          return SizedBox(
              height: 100,
              child:
                  Center(child: tiamat.Text.label(labelChatPageFileTooLarge)));
        }, title: labelChatPageFileTooLargeTitle);

        return;
      }
    }

    _attach(attachment);
  }

  /// Puts [attachment] in the composer and starts what Send needs from it,
  /// so it is ready by the time Send is pressed, in the usual case: its
  /// picture's preparation and the location question's answer.
  void _attach(PendingFileAttachment attachment) {
    attachment.attachedAt ??= TextSendTrace.now();
    setState(() {
      attachments.add(attachment);
    });
    attachment.startImagePreparation();
    attachment.locationCheck();
    prepareToSend();
  }

  /// Readies what the next send needs (an encrypted room's session) in the
  /// room it goes to: the chat's, or the same room of the account a prefix
  /// picked ([findSenderOverride]). On the first input into an empty
  /// composer and when a file is attached; never on focus.
  void prepareToSend() {
    final sender = _sender;
    final target = sender == null ? room : sender.getRoom(room.identifier);
    if (target case RoomSendPreparation room) room.prepareToSend();
  }

  /// The account a prefix in the composer picked to send as, or null.
  Client? _sender;

  /// Whether the composer's text could still become such a prefix: who
  /// sends is not known yet.
  bool _senderUnknown = false;

  /// A preparation asked for and not started until who sends is known.
  bool _preparationWaits = false;

  /// The first input into an empty composer: the preparation starts once
  /// the composer has said whose text it is ([findSenderOverride] runs
  /// right after, in the same turn), so it runs in the room of the account
  /// that sends.
  void onInputStarted() {
    _preparationWaits = true;
    scheduleMicrotask(_prepareOnceSenderKnown);
  }

  void _prepareOnceSenderKnown() {
    if (!_preparationWaits || _senderUnknown) return;
    _preparationWaits = false;
    prepareToSend();
  }

  /// The account the composer's [input] is sent as, when a prefix picks
  /// another one ([AccountSwitchPrefix]). A new one has its room readied.
  Client? findSenderOverride(String input) {
    final prefixes = room.client.getComponent<AccountSwitchPrefix>();
    final sender = prefixes?.getPrefixedAccount(input, room)?.$1;
    _senderUnknown = sender == null &&
        input.isNotEmpty &&
        (prefixes?.isPossiblyUsingPrefix(input) ?? false);
    if (sender != null && sender != _sender) _preparationWaits = true;
    _sender = sender;
    _prepareOnceSenderKnown();
    return sender;
  }

  void removeAttachment(PendingFileAttachment attachment) {
    setState(() {
      attachments.remove(attachment);
    });
    // Out of the preparation queue, or its preparation thrown away.
    attachment.discard();
  }

  /// Send: copies what the message is (see [ComposerSend]) and sends it.
  ///
  /// When every file's location answer is known and is
  /// [LocationAnswer.none], the
  /// composer is cleared and the text sent before this returns
  /// ([MessageInputSendResult.success]). Otherwise the composer keeps its
  /// text and files ([MessageInputSendResult.pending]) while the answer is
  /// read and the question asked: declined, nothing is sent; accepted, the
  /// message goes as it was when Send was pressed.
  MessageInputSendResult sendMessage(String message, {Client? overrideClient}) {
    // The speed log times a send from here (docs/speed-log.md).
    final sendPressed = TextSendTrace.now();

    // Whatever the composer hasn't fetched yet starts now, before the message
    // is processed, encrypted and sent.
    previewPrefetcher.prefetch(context, room, message);

    var targetRoom = room;
    var targetThreads = threadsComponent;
    if (overrideClient != null) {
      final newRoom = overrideClient.getRoom(room.identifier);
      if (newRoom == null) {
        Log.e("Failed to find correct room to send event for override "
            "client. Cancelling");
        return MessageInputSendResult.unhandled;
      }
      targetRoom = newRoom;
      targetThreads = newRoom.client.getComponent<ThreadsComponent>();
      Log.d("Overriding room for client: ${overrideClient}");
    }

    final send = ComposerSend(
      chatRoom: room,
      room: targetRoom,
      threads: targetThreads,
      threadId: threadId,
      message: message,
      attachments: attachments,
      interactionType: interactionType,
      interactingEvent: interactingEvent,
      sendPressed: sendPressed,
    );

    if (send.attachments
        .every((file) => file.location == LocationAnswer.none)) {
      _send(send);
      return MessageInputSendResult.success;
    }
    _askThenSend(send);
    return MessageInputSendResult.pending;
  }

  /// Reads the files' location answers that are not known yet and asks
  /// about each file that has a location or metadata that could not be
  /// read, then sends [send] or, declined, leaves the composer as it is.
  Future<void> _askThenSend(ComposerSend send) async {
    setState(() => processing = true);
    try {
      for (final file in send.attachments) {
        final location = await file.locationCheck();
        if (location == LocationAnswer.none) continue;
        if (!mounted) return;
        final fileName = file.name ?? labelChatFileFallbackName;
        final confirmation = await AdaptiveDialog.confirmation(context,
            title: fileName,
            confirmationText: promptChatSendFile,
            cancelText: promptChatDontSendFile,
            dangerous: true,
            prompt: location == LocationAnswer.found
                ? messageChatFileHasLocation(fileName)
                : messageChatFileMetadataUnreadable(fileName));
        if (confirmation != true) return;
      }
    } catch (e, s) {
      // The composer stays usable, with its text and files.
      Log.onError(e, s, content: "Could not prepare the message to send");
      return;
    } finally {
      if (mounted) setState(() => processing = false);
    }
    if (mounted) setMessageInputText.add("");
    _send(send);
  }

  /// Sends [send] (or runs it as a command) and clears what it took from
  /// the composer.
  void _send(ComposerSend send) {
    final commands = send.room.client.getComponent<CommandComponent>();
    if (commands?.isExecutable(send.message) == true) {
      // As before: the command runs, and the files attached are dropped.
      doCommand(commands, send);
      for (final file in send.attachments) {
        file.discard();
      }
    } else {
      send.send();
    }

    if (!mounted) return;
    typingIndicators?.setTypingStatus(false);
    setInteractingEvent(null);
    setState(() {
      attachments.removeWhere(send.attachments.contains);
    });
  }

  Future<void> doCommand(
      CommandComponent<Client>? component, ComposerSend send) async {
    try {
      await component?.executeCommand(send.message, send.chatRoom,
          interactingEvent: send.interactingEvent, type: send.interactionType);
    } catch (error, trace) {
      Log.onError(error, trace);
      if (mounted)
        AdaptiveDialog.show(context,
            builder: (context) => tiamat.Text.label("$error"));
    }
  }

  void setInteractingEvent(TimelineEvent? event, {EventInteractionType? type}) {
    if (event == null) {
      setState(() {
        interactingEvent = null;
        interactionType = null;
      });
      return;
    }

    if (event is! TimelineEventMessage && event is! TimelineEventSticker) {
      return;
    }

    setState(() {
      interactingEvent = event;
      interactionType = type;

      switch (type) {
        case EventInteractionType.reply:
          onFocusMessageInput.add(null);
          break;
        case EventInteractionType.edit:
          if (event case TimelineEventMessage m) if (timeline != null) {
            setMessageInputText.add(m.getPlaintextBody(timeline!));
          }

          onFocusMessageInput.add(null);
          break;
        default:
      }
    });
  }

  void addReaction(TimelineEvent event, Emoticon emote) {
    room.addReaction(event, emote);
  }

  /// Asks for a place and sends it as an `m.location` message, in the
  /// thread when this chat is one.
  Future<void> sendLocation() async {
    final target = room;
    if (target is! MatrixRoom) return;
    final place = await SendLocationForm.show(context);
    if (place == null || !mounted) return;
    await ErrorUtils.tryRun(context, () async {
      await target.sendLocation(place.location,
          description: place.description,
          threadRootEventId: isThread ? threadId : null);
    });
  }

  void sendSticker(Emoticon sticker) {
    emoticons?.sendSticker(
        sticker,
        interactionType == EventInteractionType.reply
            ? interactingEvent
            : null);

    if (interactionType == EventInteractionType.reply) {
      setInteractingEvent(null);
    }
  }

  Future<void> sendGif(GifSearchResult gif) async {
    final replyTo = _takeReplyTarget();
    await gifs?.sendGif(room, gif, replyTo);
  }

  /// The event a gif replies to. The reply is cleared as the gif is picked,
  /// not once it has sent: the gif shows up in the chat right away and its
  /// upload carries on in the background.
  TimelineEvent? _takeReplyTarget() {
    if (interactionType != EventInteractionType.reply) return null;
    final replyTo = interactingEvent;
    setInteractingEvent(null);
    return replyTo;
  }

  void editLastMessage() {
    if (!room.permissions.canUserEditMessages) return;
    if (interactionType != null) return;

    for (int i = 0; i < min(20, room.timeline!.events.length); i++) {
      var event = room.timeline!.events[i];

      if (event.senderId != room.client.self!.identifier) continue;

      if (!(event is TimelineEventMessage)) continue;

      setInteractingEvent(event, type: EventInteractionType.edit);
      break;
    }
  }

  void onInputTextUpdated(String currentText) {
    previewPrefetcher.onTextChanged(context, room, currentText);

    if (isThread) {
      return;
    }

    var component = room.client.getComponent<CommandComponent>();
    if (component?.isPossiblyCommand(currentText) == true) {
      return;
    }

    var prefixComp = room.client.getComponent<AccountSwitchPrefix>();
    if (prefixComp?.isPossiblyUsingPrefix(currentText) == true) {
      return;
    }

    if (currentText.isEmpty) {
      stopTyping();
      typingStatusDebouncer.cancel();
      lastSetTyping = DateTime.fromMicrosecondsSinceEpoch(0);
    } else {
      if ((DateTime.now().difference(lastSetTyping)).inSeconds > 3) {
        typingIndicators?.setTypingStatus(true);
        lastSetTyping = DateTime.now();
      }
      typingStatusDebouncer.run(stopTyping);
    }
  }

  void stopTyping() {
    typingIndicators?.setTypingStatus(false);
  }

  /// Every chat on screen (a thread can be open beside the room's), so a
  /// drop goes to one of them only.
  static final Set<ChatState> _open = {};

  Rect? get _bounds {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void onFileDropped(DropDoneDetails event) async {
    if (!mounted ||
        !chatTakesDrop(
            mine: _bounds,
            isThread: widget.threadId != null,
            others: _open
                .where((chat) => chat != this && chat.mounted)
                .map((chat) => chat._bounds)
                .nonNulls,
            at: event.globalPosition)) {
      return;
    }
    final skipped = <String>[];
    final messenger = ScaffoldMessenger.maybeOf(context);
    // A file over the server's limit is refused unread, as one picked.
    final limit = await limitWithin(uploadLimitOf(room));
    final dropped = await attachmentsFromDroppedFiles(event.files,
        maxBytes: limit,
        onRefused: (bytes, limit) => messenger?.showSnackBar(
            SnackBar(content: Text(messageFileOverUploadLimit(bytes, limit)))),
        onSkipped: (name, error) {
          Log.w("Could not attach dropped file $name: $error");
          skipped.add(name);
        });
    if (skipped.isNotEmpty && mounted) {
      AdaptiveDialog.showError(context,
          errorChatDropNotAttached(skipped.join(", ")), StackTrace.current,
          title: labelChatDropNotAttachedTitle);
    }

    for (final attachment in dropped) {
      if (mounted) {
        var processedAttachment =
            await AdaptiveDialog.show<PendingFileAttachment>(context,
                scrollable: false,
                builder: (context) => AttachmentProcessor(
                      attachment: attachment,
                    ));

        if (processedAttachment != null) _attach(processedAttachment);
      }
    }
  }

  Future<void> sendFavoriteGif(FavoriteGif gif) async {
    final replyTo = _takeReplyTarget();
    await room.client
        .getComponent<GifComponent>()
        ?.sendFavoriteGif(room, gif, replyTo);
  }
}
