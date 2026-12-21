import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:rooster/config/platform_utils.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/utils/voice_controls/voice_call_watcher.dart';

/// Keeps a call going on Android while the app is not on screen: a
/// foreground service (CallService.kt), and its notification, for as long as
/// we are in one. Without it Android silences the microphone.
class AndroidCallService {
  AndroidCallService({MethodChannel? channel, VoiceCallWatcher? watcher})
      : _channel = channel ?? const MethodChannel(channelName),
        _watcher = watcher ?? VoiceCallWatcher.instance;

  static const channelName = "com.pondlabs.rooster/utils";

  static final AndroidCallService instance = AndroidCallService();

  static bool get supported => PlatformUtils.isAndroid;

  static String get labelAndroidCallNotification =>
      Intl.message("You're in a call",
          name: "labelAndroidCallNotification",
          desc: "Title of the Android notification shown for as long as the "
              "user is in a call; tapping it opens the app");

  static String get labelAndroidCallNotificationChannel =>
      Intl.message("Ongoing call",
          name: "labelAndroidCallNotificationChannel",
          desc: "Name of the Android notification category for the call the "
              "user is in, listed in the system's notification settings for "
              "the app");

  final MethodChannel _channel;
  final VoiceCallWatcher _watcher;
  StreamSubscription? _changes;
  bool _running = false;

  Future<void> start() async {
    _watcher.start();
    _changes = _watcher.changes.listen((_) => _follow());
    await _follow();
  }

  Future<void> stop() async {
    await _changes?.cancel();
    _changes = null;
  }

  /// Only joining and leaving count. Android refuses to start a service from
  /// behind another app, which is where a mute can come from.
  Future<void> _follow() async {
    final inCall = _watcher.state.inCall;
    if (inCall == _running) return;
    _running = inCall;
    try {
      await (inCall
          ? _channel.invokeMethod("startCallService", {
              "title": labelAndroidCallNotification,
              "channel": labelAndroidCallNotificationChannel,
            })
          : _channel.invokeMethod("stopCallService"));
    } catch (e, s) {
      Log.onError(e, s, content: "Could not keep the call going off screen");
    }
  }
}
