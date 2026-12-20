import 'dart:async';

import 'package:flutter/material.dart';
import 'package:rooster/client/client.dart';
import 'package:rooster/client/components/push_notification/notification_content.dart';
import 'package:rooster/client/components/push_notification/notification_manager.dart';
import 'package:rooster/utils/common_strings.dart';
import 'package:rooster/utils/event_bus.dart';

/// Show the latest message from another space without covering the composer.
class SpaceMessageToasts extends StatefulWidget {
  const SpaceMessageToasts({
    super.key,
    required this.currentSpace,
    required this.currentRoom,
    required this.child,
  });

  final Space? currentSpace;
  final Room? currentRoom;
  final Widget child;

  @override
  State<SpaceMessageToasts> createState() => _SpaceMessageToastsState();
}

class _SpaceMessageToastsState extends State<SpaceMessageToasts> {
  Timer? _timer;
  MessageNotificationContent? _message;
  Space? _space;

  @override
  void initState() {
    super.initState();
    NotificationManager.showSpaceToast = _show;
  }

  bool _show(MessageNotificationContent message, Space space) {
    final current = widget.currentSpace;
    if (widget.currentRoom?.identifier == message.roomId ||
        (current != null &&
            current.client == space.client &&
            current.roomsWithChildren
                .any((room) => room.identifier == message.roomId))) {
      return false;
    }
    _timer?.cancel();
    setState(() {
      _message = message;
      _space = space;
    });
    _timer = Timer(const Duration(seconds: 5), _dismiss);
    return true;
  }

  void _dismiss() {
    _timer?.cancel();
    setState(() {
      _message = null;
      _space = null;
    });
  }

  @override
  void didUpdateWidget(SpaceMessageToasts oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_message != null &&
        widget.currentRoom?.identifier == _message!.roomId) {
      _dismiss();
    }
  }

  @override
  void dispose() {
    if (NotificationManager.showSpaceToast == _show) {
      NotificationManager.showSpaceToast = null;
    }
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    return Stack(fit: StackFit.expand, children: [
      widget.child,
      if (message != null)
        SafeArea(
          minimum: const EdgeInsets.all(12),
          child: Align(
            alignment: Alignment.topRight,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Semantics(
                liveRegion: true,
                child: Material(
                  elevation: 6,
                  color: ColorScheme.of(context).surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      _dismiss();
                      EventBus.doOpenRoom(message.roomId,
                          clientId: message.clientId);
                    },
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
                      child: Row(children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_space!.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      Theme.of(context).textTheme.labelMedium),
                              Text(
                                  MessageNotificationContent
                                      .labelNotificationSenderInRoom(
                                          message.senderName, message.roomName),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      Theme.of(context).textTheme.titleSmall),
                              Text(message.content,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      Theme.of(context).textTheme.bodyMedium),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: CommonStrings.promptDismiss,
                          onPressed: _dismiss,
                          icon: const Icon(Icons.close_rounded, size: 18),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ]);
  }
}
