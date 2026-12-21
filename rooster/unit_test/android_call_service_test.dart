// A call goes on while the app is off screen: Android needs a foreground
// service with the microphone type, or it silences us.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rooster/client/call_manager.dart';
import 'package:rooster/client/client_manager.dart';
import 'package:rooster/client/components/voip/voip_session.dart';
import 'package:rooster/utils/voice_controls/android_call_service.dart';
import 'package:rooster/utils/voice_controls/voice_call_watcher.dart';

class _Session implements VoipSession {
  @override
  VoipState state = VoipState.connected;
  @override
  bool isMicrophoneMuted = false;
  @override
  bool isDeafened = false;

  final changed = StreamController<void>.broadcast();
  @override
  Stream<void> get onStateChanged => changed.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("the service runs from joining to leaving, whatever happens between",
      () async {
    const channel = MethodChannel("test/call_service");
    final sent = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      sent.add(call.method);
      return null;
    });
    final calls = CallManager(ClientManager());
    final watcher = VoiceCallWatcher(() => calls)..start(poll: null);
    final service = AndroidCallService(channel: channel, watcher: watcher);
    addTearDown(() async {
      await service.stop();
      watcher.stop();
    });

    await service.start();
    expect(sent, isEmpty);

    final session = _Session();
    calls.currentSessions.add(session);
    await pumpEventQueue();
    expect(sent, ["startCallService"]);

    // Android refuses a start from behind another app: a mute asks nothing.
    session.isMicrophoneMuted = true;
    session.changed.add(null);
    await pumpEventQueue();
    expect(sent, ["startCallService"]);

    calls.currentSessions.remove(session);
    await pumpEventQueue();
    expect(sent, ["startCallService", "stopCallService"]);
  });

  test("the manifest lets the service have the microphone", () {
    final manifest =
        File("android/app/src/main/AndroidManifest.xml").readAsStringSync();
    expect(manifest,
        contains("android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"));
    expect(
        manifest, contains("android.permission.FOREGROUND_SERVICE_MICROPHONE"));
    expect(
        RegExp(r'<service\s+android:name="\.CallService"[^>]*>')
            .firstMatch(manifest)?[0],
        contains('foregroundServiceType="mediaPlayback|microphone"'));
  });
}
