import 'package:rooster/client/attachment.dart';
import 'package:rooster/client/components/emoticon/dynamic_emoticon_pack.dart';
import 'package:rooster/client/components/emoticon/emoticon.dart';
import 'package:rooster/client/components/emoticon/emoticon_component.dart';
import 'package:rooster/client/components/emoticon_recent/recent_emoticon_component.dart';
import 'package:rooster/client/components/gif/gif_component.dart';
import 'package:rooster/client/components/message_effects/message_effect_component.dart';
import 'package:rooster/client/components/photo_album_room/photo_album_room_component.dart';
import 'package:rooster/client/components/pinned_messages/pinned_messages_component.dart';
import 'package:rooster/client/components/polls/poll_component.dart';
import 'package:rooster/client/components/push_notification/notification_content.dart';
import 'package:rooster/client/components/push_notification/notification_manager.dart';
import 'package:rooster/client/matrix/components/moderation/matrix_room_moderation.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/client/matrix/media/async_photo_send.dart';
import 'package:rooster/client/matrix/media/interrupted_photo_uploads.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event.dart';
import 'package:rooster/client/timeline.dart';
import 'package:rooster/client/timeline_events/timeline_event.dart';
import 'package:rooster/client/timeline_events/timeline_event_emote.dart';
import 'package:rooster/client/timeline_events/timeline_event_encrypted.dart';
import 'package:rooster/client/timeline_events/timeline_event_message.dart';
import 'package:rooster/client/timeline_events/timeline_event_sticker.dart';
import 'package:rooster/config/layout_config.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/main.dart';
import 'package:rooster/ui/atoms/code_block.dart';
import 'package:rooster/ui/molecules/emoji_picker.dart';
import 'package:rooster/ui/molecules/gif_picker.dart';
import 'package:rooster/ui/molecules/notification_debugger.dart';
import 'package:rooster/ui/molecules/room_timeline_widget/timeline_selection_area.dart';
import 'package:rooster/ui/navigation/adaptive_dialog.dart';
import 'package:rooster/ui/organisms/moderation/moderation_reason_dialog.dart';
import 'package:rooster/ui/organisms/moderation/report_content_dialog.dart';
import 'package:rooster/utils/autofill_utils.dart';
import 'package:rooster/utils/common_strings.dart';
import 'package:rooster/utils/download_utils.dart';
import 'package:rooster/utils/error_utils.dart';
import 'package:rooster/utils/event_bus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

class TimelineEventMenu {
  final Timeline timeline;
  final TimelineEvent event;

  late final List<TimelineEventMenuEntry> primaryActions;
  late final List<TimelineEventMenuEntry> secondaryActions;
  late final List<Emoticon> recentReactions;
  TimelineEventMenuEntry? addReactionAction;

  final Function(TimelineEvent event)? setEditingEvent;
  final Function(TimelineEvent event)? setReplyingEvent;
  final Function()? onActionFinished;

  final bool isThreadTimeline;

  String get promptPinMessage => Intl.message(
        "Pin Message",
        desc: "Label for the menu option to pin a message",
        name: "promptPinMessage",
      );

  String get promptUnpinMessage => Intl.message(
        "Unpin Message",
        desc: "Label for the menu option to unpin a message",
        name: "promptUnpinMessage",
      );

  String get promptReplyInThread => Intl.message(
        "Reply In Thread",
        desc: "Label for the menu option to reply to a message inside a thread",
        name: "promptReplyInThread",
      );

  String get promptShowSource => Intl.message(
        "Show Source",
        desc: "Label for the menu option to view the JSON source of an event",
        name: "promptShowSource",
      );

  String get promptReplayMessageEffect => Intl.message(
        "Replay Effect",
        desc:
            "If a message was sent with an effect, this prompts to replay the effect",
        name: "promptReplayMessageEffect",
      );

  String get promptCancelEventSend => Intl.message(
        "Cancel",
        desc:
            "When a message failed to send, this prompts to cancel sending the event",
        name: "promptCancelEventSend",
      );

  String get promptRetryEventSend => Intl.message(
        "Retry",
        desc:
            "When a message failed to send, this prompts to retry sending the event",
        name: "promptRetryEventSend",
      );

  String get messageRetryFileNoLongerHeld => Intl.message(
      "This file is no longer on this device. Attach it again to send it.",
      name: "messageRetryFileNoLongerHeld",
      desc: "Shown after 'Retry' on a file message that failed to send, when "
          "the app was restarted since and no longer has the file");

  String get promptEndPoll => Intl.message(
        "End Poll",
        desc: "Prompt the user to end a poll",
        name: "promptEndPoll",
      );

  String get promptFavoriteGif => Intl.message(
        "Favorite GIF",
        desc: "Prompt the user to mark a gif as a favorite",
        name: "promptFavoriteGif",
      );

  String get messagePollEndConfirmation =>
      Intl.message("Are you sure you want to end the poll?",
          name: "messagePollEndConfirmation",
          desc: "Asked before ending a poll from its message's menu");

  String get promptMessageRetryDecrypt => Intl.message("Retry Decrypt",
      name: "promptMessageRetryDecrypt",
      desc: "Menu entry on a message that could not be decrypted: asks for "
          "its keys again and tries to decrypt it");

  String get labelMessageSourceTitle => Intl.message("Source",
      name: "labelMessageSourceTitle",
      desc: "Title of the dialog that shows the raw JSON of a message "
          "(after 'Show Source' in its menu)");

  String get promptMessageShowNotification => Intl.message("Show Notification",
      name: "promptMessageShowNotification",
      desc: "Developer mode menu entry on a message: shows the notification "
          "it would make");

  String get promptMessageDiagnoseNotification =>
      Intl.message("Diagnose Notification",
          name: "promptMessageDiagnoseNotification",
          desc: "Developer mode menu entry on a message: opens a tool that "
              "explains whether and why it notifies");

  TimelineEventMenu({
    required this.timeline,
    required this.event,
    this.setEditingEvent,
    this.setReplyingEvent,
    this.onActionFinished,
    this.isThreadTimeline = false,
    required BuildContext context,
  }) {
    bool canEditEvent = false;
    bool canSaveAttachment = false;
    bool canAddReaction = false;
    bool canReplyInThread = false;
    bool canCopy = false;
    bool canEditPinState = false;
    bool canPin = false;
    bool canUnpin = false;
    bool hasEffect = false;
    bool canReply = false;
    bool canDeleteEvent = false;
    bool canEndPoll = false;

    // "Retry" only on a message that failed. "Cancel" also on one being
    // sent until its event's request leaves (a file preparing or
    // uploading, a text waiting in the room's queue): after that the
    // server may have it, and if that send fails it is a failed message.
    final pending = event;
    // Not the failed message of a photo whose upload the app's closing cut
    // short: its bytes are gone.
    bool canRetrySend = event.status == TimelineEventStatus.error &&
        !(pending is MatrixTimelineEvent &&
            isInterruptedPhotoMessage(pending.event));
    // A photo sent before its upload also while the photo goes up
    // (`async_photo_send.dart`): its uploads stop and it is taken back.
    bool canCancelSend = event.status == TimelineEventStatus.error ||
        (event.status == TimelineEventStatus.sending &&
            pending is MatrixTimelineEvent &&
            pending.event.room.canCancelSend(
                pending.event.transactionId ?? pending.eventId)) ||
        (pending is MatrixTimelineEvent &&
            asyncPhotoSendOfEvent(pending.event)?.uploading == true);
    bool canFavoriteGif = false;
    bool canUnfavoriteGif = false;

    var effects = timeline.room.client.getComponent<MessageEffectComponent>();
    var emoticons = timeline.room.getComponent<RoomEmoticonComponent>();
    var pins = timeline.room.getComponent<PinnedMessagesComponent>();
    var photos = timeline.room.getComponent<PhotoAlbumRoom>();
    var polls = timeline.client.getComponent<PollComponent>();
    var gifs = timeline.client.getComponent<GifComponent>();
    var selection = TimelineTextSelection.maybeOf(context);

    if (event.status == TimelineEventStatus.synced) {
      canEditEvent = event is TimelineEventMessage &&
          timeline.room.permissions.canUserEditMessages &&
          event.senderId == timeline.room.client.self!.identifier &&
          setEditingEvent != null;

      canDeleteEvent = timeline.canDeleteEvent(event) &&
          event.status == TimelineEventStatus.synced;

      canReply = event is TimelineEventMessage ||
          event is TimelineEventSticker ||
          event is TimelineEventEmote;

      canFavoriteGif =
          gifs?.isGif(event) == true && gifs?.isFavoriteGif(event) == false;
      canUnfavoriteGif =
          gifs?.isGif(event) == true && gifs?.isFavoriteGif(event) == true;

      if (photos != null) {
        canReply = false;
        canEditEvent = false;
      }

      if (event is TimelineEventMessage) {
        canSaveAttachment =
            (event as TimelineEventMessage).attachments?.isNotEmpty == true;
      }

      canAddReaction =
          (event is TimelineEventMessage || event is TimelineEventSticker) &&
              emoticons != null;

      canReplyInThread = !isThreadTimeline && event is TimelineEventMessage;

      canCopy = event is TimelineEventMessage;

      if (polls?.isPollEvent(event) == true &&
          polls?.canEndPoll(timeline.room, event, timeline) == true) {
        canEndPoll = true;
      }

      canEditPinState = pins?.canPinMessages == true &&
          (event is TimelineEventMessage ||
              event is TimelineEventSticker ||
              event is TimelineEventEmote);

      bool isPinned = pins?.isMessagePinned(event.eventId) == true;

      canPin = canEditPinState && !isPinned;
      canUnpin = canEditPinState && isPinned;

      hasEffect = effects?.hasEffect(event) == true;
    }

    var reactions =
        timeline.room.client.getComponent<RecentEmoticonComponent>();
    if (reactions != null && canAddReaction) {
      recentReactions = reactions.getRecentReactionEmoticon(timeline.room);
    } else {
      recentReactions = List.empty();
    }

    if (canAddReaction) {
      // Defer building availableEmoji and the frequently-used pack until the
      // user actually opens the reaction picker, rather than on every hover.
      final recent = reactions != null ? recentReactions : null;
      final emoticonComponent = emoticons!;

      addReactionAction = TimelineEventMenuEntry(
        name: CommonStrings.promptAddReaction,
        icon: Icons.add_reaction,
        secondaryMenuBuilder: (context, dismissSecondaryMenu) {
          final availableEmoji = emoticonComponent.availableEmoji;

          if (recent != null && recent.isNotEmpty) {
            availableEmoji.insert(
                0,
                DynamicEmoticonPack(
                    identifier: "dynamic_pack_frequently_used_reactions",
                    displayName: EmojiPicker.labelChatEmojiFrequentlyUsed,
                    icon: Icons.schedule,
                    emoticons: recent,
                    usage: EmoticonUsage.all));
          }

          return EmojiPicker(availableEmoji,
              searchDelegate: (search) => AutofillUtils.searchEmoticon(search,
                      client: timeline.client, room: timeline.room, limit: 50)
                  .whereType<AutofillSearchResultEmoticon>()
                  .toList(),
              preferredTooltipDirection: AxisDirection.left,
              onEmoticonPressed: (emote) async {
                timeline.room.addReaction(event, emote);
                await Future.delayed(const Duration(milliseconds: 100));
                dismissSecondaryMenu();
              });
        },
      );
    }

    primaryActions = [
      if (MediaQuery.sizeOf(context).mobile) ...[
        if (canFavoriteGif)
          TimelineEventMenuEntry(
            name: promptFavoriteGif,
            icon: Icons.star_rounded,
            action: (context) {
              gifs?.setFavoriteFromEvent(event);
              onActionFinished?.call();
            },
          ),
        if (canUnfavoriteGif)
          TimelineEventMenuEntry(
            name: GifPicker.promptUnfavoriteGif,
            icon: Icons.star_border_rounded,
            action: (context) {
              gifs?.removeFavoriteFromEvent(event);
              onActionFinished?.call();
            },
          ),
      ],
      if (canEndPoll)
        TimelineEventMenuEntry(
          name: promptEndPoll,
          icon: Icons.poll,
          action: (context) async {
            if (await AdaptiveDialog.confirmation(context,
                    title: promptEndPoll, prompt: messagePollEndConfirmation) ==
                true) polls?.endPoll(timeline.room, event);

            onActionFinished?.call();
          },
        ),
      if (event is TimelineEventEncrypted)
        TimelineEventMenuEntry(
          name: promptMessageRetryDecrypt,
          icon: Icons.lock_open,
          action: (context) {
            var mx = (event as MatrixTimelineEvent).event;

            ErrorUtils.tryRun(context, () async {
              await mx.requestKey();
            });

            onActionFinished?.call();
          },
        ),
      if (canRetrySend)
        TimelineEventMenuEntry(
          name: promptRetryEventSend,
          icon: Icons.refresh,
          action: (BuildContext context) {
            final messenger = ScaffoldMessenger.maybeOf(context);
            timeline.room
                .retrySend(event)
                .catchError((Object error, StackTrace stack) {
              if (error is AttachmentNoLongerHeld) {
                messenger?.showSnackBar(
                    SnackBar(content: Text(messageRetryFileNoLongerHeld)));
              } else {
                Log.onError(error, stack, content: "Could not retry a send");
              }
            });
            onActionFinished?.call();
          },
        ),
      if (canCancelSend)
        TimelineEventMenuEntry(
          name: promptCancelEventSend,
          icon: Icons.cancel,
          action: (BuildContext context) {
            timeline.room.cancelSend(event);
            onActionFinished?.call();
          },
        ),
      if (hasEffect)
        TimelineEventMenuEntry(
          name: promptReplayMessageEffect,
          icon: Icons.celebration,
          action: (BuildContext context) {
            effects?.doEffect(event);
            onActionFinished?.call();
          },
        ),
      if (canEditEvent)
        TimelineEventMenuEntry(
          name: CommonStrings.promptEdit,
          icon: Icons.edit,
          action: (BuildContext context) {
            setEditingEvent?.call(event);
            onActionFinished?.call();
          },
        ),
      if (canReply)
        TimelineEventMenuEntry(
          name: CommonStrings.promptReply,
          icon: Icons.reply,
          action: (BuildContext context) {
            setReplyingEvent?.call(event);
            onActionFinished?.call();
          },
        ),
      if (canSaveAttachment)
        TimelineEventMenuEntry(
            name: CommonStrings.promptDownload,
            icon: Icons.download,
            action: (BuildContext context) {
              var attachment =
                  (event as TimelineEventMessage).attachments?.firstOrNull;
              if (attachment != null) {
                DownloadUtils.downloadAttachment(attachment);
              }
              onActionFinished?.call();
            }),
      if (canDeleteEvent)
        TimelineEventMenuEntry(
          name: CommonStrings.promptDelete,
          icon: Icons.delete,
          action: (BuildContext context) {
            final room = timeline.room;
            if (room is MatrixRoom &&
                event.senderId != room.client.self?.identifier) {
              // A moderator deleting someone else's message may say why.
              ModerationReasonDialog.confirmAndRun(context,
                  title: CommonStrings.promptDelete,
                  prompt: ModerationStrings.messageModerationDeleteConfirmation,
                  confirmText: CommonStrings.promptDelete,
                  action: (reason) => MatrixRoomModeration(room.matrixRoom)
                      .redact(event.eventId, reason: reason)).then(
                  (_) => onActionFinished?.call());
            } else if (preferences.askBeforeDeletingMessageEnabled.value) {
              AdaptiveDialog.confirmation(context).then((value) {
                if (value == true) {
                  timeline.deleteEvent(event);
                }
                onActionFinished?.call();
              });
            } else {
              timeline.deleteEvent(event);
              onActionFinished?.call();
            }
          },
        ),
    ];

    secondaryActions = [
      if (canReplyInThread)
        TimelineEventMenuEntry(
          name: promptReplyInThread,
          icon: Icons.message_rounded,
          action: (context) {
            EventBus.openThread.add((
              timeline.client.identifier,
              timeline.room.identifier,
              event.eventId,
            ));
            onActionFinished?.call();
          },
        ),
      if (canPin)
        TimelineEventMenuEntry(
          name: promptPinMessage,
          icon: Icons.push_pin,
          action: (context) {
            pins!.pinMessage(event.eventId);
            onActionFinished?.call();
          },
        ),
      if (canUnpin)
        TimelineEventMenuEntry(
          name: promptUnpinMessage,
          icon: Icons.push_pin,
          action: (context) {
            pins!.unpinMessage(event.eventId);
            onActionFinished?.call();
          },
        ),
      if (canCopy)
        TimelineEventMenuEntry(
            name: CommonStrings.promptCopy,
            icon: Icons.copy,
            action: (context) {
              var body = (event as TimelineEventMessage).plainTextBody;
              Clipboard.setData(ClipboardData(
                text: selection?.textToCopy(body) ?? body,
              ));
            }),
      // Someone else's message, once the server has it.
      if (pending is MatrixTimelineEvent &&
          event.status == TimelineEventStatus.synced &&
          pending.event.senderId != pending.event.room.client.userID)
        TimelineEventMenuEntry(
          name: ReportContentDialog.promptReportMessage,
          icon: Icons.flag_outlined,
          action: (BuildContext context) {
            onActionFinished?.call();
            final mx = pending.event;
            ReportContentDialog.reportEvent(
                context, mx.room.client, mx.room.id, mx.eventId);
          },
        ),
      TimelineEventMenuEntry(
        name: promptShowSource,
        icon: Icons.code,
        action: (BuildContext context) {
          onActionFinished?.call();

          AdaptiveDialog.show(
            context,
            title: labelMessageSourceTitle,
            builder: (context) {
              return SizedBox(
                width: 1000,
                child: SelectionArea(
                  child: ExpandableCodeBlock(
                      expanded: true, text: event.source, language: "json"),
                ),
              );
            },
          );
        },
      ),
      if (preferences.developerMode.value &&
          (event is TimelineEventMessage || event is TimelineEventSticker))
        TimelineEventMenuEntry(
          name: promptMessageShowNotification,
          icon: Icons.notification_add,
          action: (BuildContext context) async {
            var room = timeline.room;

            var content = await MessageNotificationContent.fromEvent(
              event,
              room,
            );
            if (content != null) {
              NotificationManager.notify(content, forceShow: true);
            }

            onActionFinished?.call();
          },
        ),
      if (preferences.developerMode.value)
        TimelineEventMenuEntry(
          name: promptMessageDiagnoseNotification,
          icon: Icons.notification_important,
          action: (BuildContext context) async {
            AdaptiveDialog.show(context,
                builder: (context) => NotificationDebugger(
                      event: event,
                      client: timeline.client,
                      room: timeline.room,
                    ));
          },
        ),
    ];
  }
}

class TimelineEventMenuEntry {
  final String name;
  final Function(BuildContext context)? action;
  final IconData icon;

  final Widget Function(BuildContext context, Function() dismissMenu)?
      secondaryMenuBuilder;

  TimelineEventMenuEntry({
    required this.name,
    required this.icon,
    this.action,
    this.secondaryMenuBuilder,
  });
}
