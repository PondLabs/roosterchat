import 'dart:async';

import 'package:collection/collection.dart';
import 'package:rooster/client/client.dart';
import 'package:rooster/config/platform_utils.dart';
import 'package:rooster/client/components/voip/android_screencapture_source.dart';
import 'package:rooster/client/components/voip/deafen_rule.dart';
import 'package:rooster/client/components/voip/screen_capture_support.dart';
import 'package:rooster/client/components/voip/voip_session.dart';
import 'package:rooster/client/components/voip/voip_stream.dart';
import 'package:rooster/client/components/voip/webrtc_default_devices.dart';
import 'package:rooster/client/components/voip/webrtc_screencapture_source.dart';
import 'package:rooster/client/matrix/components/rtc_data_channel/matrix_rtc_data_channel_component.dart';
import 'package:rooster/client/matrix/components/voip/matrix_voip_stream.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/main.dart';
import 'package:flutter/src/widgets/framework.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:matrix/matrix.dart' as matrix;

class MatrixVoipSession implements VoipSession {
  matrix.CallSession session;

  @override
  late Client client;

  final StreamController<void> _onStateChanged = StreamController.broadcast();
  final StreamController<void> _onVolumeChanged = StreamController.broadcast();

  List<StatsReport>? stats;

  RTCDataChannel? channel;

  bool _active = true;

  ScreenCaptureSource? currentScreenshare;

  final StreamController<VoipState> _onConnectionChanged =
      StreamController.broadcast();

  @override
  Stream<VoipState> get onConnectionStateChanged => _onConnectionChanged.stream;

  MatrixVoipSession(this.session, MatrixClient this.client) {
    session.onCallStateChanged.stream.listen((event) {
      _onStateChanged.add(null);
      _onConnectionChanged.add(state);
      if (state == VoipState.ended) _disposeStreams();
    });

    Timer.periodic(Duration(milliseconds: 200), (timer) {
      if (state == VoipState.ended) timer.cancel();
      _onVolumeChanged.add(());
    });

    initStreams();
    session.onStreamAdd.stream.listen(onStreamAdded);
    session.onStreamRemoved.stream.listen(onStreamRemoved);

    final dataComponent = client.getComponent<MatrixRTCDataChannelComponent>();
    if (dataComponent != null) {
      session.pc?.onDataChannel =
          (channel) => dataComponent.dataChannelOpenedCallback(this, channel);
    }
  }

  @override
  String? get remoteUserId => session.remoteUserId;

  @override
  String get roomId => session.room.id;

  @override
  String get sessionId => "${client.identifier}_${session.callId}";

  @override
  Stream<void> get onStateChanged => _onStateChanged.stream;

  final DeafenRule _deafen = DeafenRule();

  bool get _isDeafened => _deafen.deafened;

  @override
  bool get isDeafened => _isDeafened;

  @override
  bool get isMicrophoneMuted => session.isMicrophoneMuted;

  @override
  String? get remoteUserName => session.remoteUser?.displayName;

  @override
  bool get supportsScreenshare => canCaptureScreen;

  @override
  bool get isSharingScreen => session.localScreenSharingStream != null;

  @override
  bool get isCameraEnabled =>
      session.localUserMediaStream?.isVideoMuted() == false;

  @override
  VoipStream? get remoteUserMediaStream {
    // The one in [streams]: a new one each time opened a renderer each time.
    final id = session.remoteUserMediaStream?.stream?.id;
    if (id == null) return null;
    return streams.firstWhereOrNull((stream) => stream.streamId == id);
  }

  void _disposeStreams() {
    for (final stream in streams.whereType<MatrixVoipStream>()) {
      unawaited(stream.dispose());
    }
  }

  @override
  late List<VoipStream> streams;

  @override
  bool operator ==(Object other) {
    if (other is! MatrixVoipSession) return false;
    return sessionId == other.sessionId;
  }

  @override
  int get hashCode => sessionId.hashCode;

  @override
  VoipState get state {
    return switch (session.state) {
      matrix.CallState.kInviteSent => VoipState.outgoing,
      matrix.CallState.kCreateOffer => VoipState.outgoing,
      matrix.CallState.kCreateAnswer => VoipState.connecting,
      matrix.CallState.kConnecting => VoipState.connecting,
      matrix.CallState.kConnected => VoipState.connected,
      matrix.CallState.kRinging => VoipState.incoming,
      matrix.CallState.kEnded => VoipState.ended,
      _ => VoipState.unknown
    };
  }

  @override
  String get roomName =>
      session.room.getLocalizedDisplayname(const RoomNameLocalizations());

  @override
  Future<void> acceptCall(
      {bool withMicrophone = false, bool withCamera = false}) async {
    await WebrtcDefaultDevices.selectOutputDevice();

    var defaultStream = await WebrtcDefaultDevices.getDefaultMicrophone();

    if (defaultStream != null) {
      return session.answerWithStreams([
        matrix.WrappedMediaStream(
            stream: defaultStream,
            room: session.room,
            participant: session.localParticipant!,
            purpose: matrix.SDPStreamMetadataPurpose.Usermedia,
            client: session.room.client,
            audioMuted: false,
            videoMuted: true,
            isGroupCall: false,
            voip: session.voip),
      ]);
    } else {
      return session.answer();
    }
  }

  @override
  Future<void> declineCall() {
    return session.hangup(reason: matrix.CallErrorCode.userHangup);
  }

  @override
  Future<void> hangUpCall() {
    _active = false;
    return session.hangup(reason: matrix.CallErrorCode.userHangup);
  }

  @override
  Future<void> setMicrophoneMute(bool state) async {
    // As in Discord, unmuting while deafened undeafens too (DeafenRule).
    if (!state && _isDeafened) {
      _deafen.unmute();
      await _applyDeafened(micMuted: false);
      return;
    }
    return session.setMicrophoneMuted(state);
  }

  @override
  Future<void> applyAudioOutput() async {
    await WebrtcDefaultDevices.selectOutputDevice();
  }

  @override
  Future<void> setDeafened(bool state) async {
    if (state) {
      _deafen.deafen(micMuted: isMicrophoneMuted);
      await _applyDeafened(micMuted: true);
    } else {
      // Back to the mute from before deafening (DeafenRule).
      await _applyDeafened(
          micMuted: _deafen.undeafen(micMuted: isMicrophoneMuted));
    }
  }

  Future<void> _applyDeafened({required bool micMuted}) async {
    await session.setMicrophoneMuted(micMuted);

    if (_isDeafened) {
      for (var remoteStream in session.getRemoteStreams) {
        var tracks = remoteStream.stream?.getAudioTracks();
        if (tracks != null) {
          for (var track in tracks) {
            await Helper.setVolume(0.0, track);
          }
        }
      }
    } else {
      for (var remoteStream in session.getRemoteStreams) {
        var tracks = remoteStream.stream?.getAudioTracks();
        if (tracks != null) {
          var vol =
              preferences.getVoipUserVolume(remoteStream.participant.userId);
          for (var track in tracks) {
            await Helper.setVolume(vol, track);
          }
        }
      }
    }

    _onStateChanged.add(null);
  }

  Future<void> setCameraEnabled(bool state) {
    return session.setLocalVideoMuted(!state);
  }

  DateTime _lastUpdatedStats = DateTime.fromMicrosecondsSinceEpoch(0);
  @override
  Future<void> updateStats() async {
    var now = DateTime.now();
    var diff = now.difference(_lastUpdatedStats).inMilliseconds;

    if (diff < 200) {
      return;
    }

    if (_active) {
      stats = await session.pc?.getStats();
      _lastUpdatedStats = now;
    }
  }

  @override
  Future<void> setScreenShare(ScreenCaptureSource source) async {
    MediaStream? stream;

    if (source is WebrtcBrowserScreenCaptureSource) {
      stream = await webrtc.navigator.mediaDevices.getDisplayMedia({
        'video': {
          'frameRate': preferences.streamFramerate.value,
        },
        'audio': source.captureAudio,
      });
    }

    if (source is WebrtcAndroidScreencaptureSource) {
      stream = await webrtc.navigator.mediaDevices.getDisplayMedia({
        'video': {
          'mandatory': {'frameRate': preferences.streamFramerate.value}
        },
        'audio': source.captureAudio,
      });
    }

    if (source is WebrtcScreencaptureSource) {
      stream = await webrtc.navigator.mediaDevices.getDisplayMedia({
        'video': {
          'width': 1920,
          'height': 1080,
          'deviceId': {'exact': source.source.id},
          'mandatory': {'frameRate': preferences.streamFramerate.value}
        },
        'audio': source.captureAudio,
      });
    }

    if (stream != null) {
      currentScreenshare = source;
      await stopScreenshare();
      // The OS / browser picker can end the capture on its own (e.g.
      // "Stop sharing" in the browser bar). Mirror what the SDK does for its
      // own screen shares so the stream is removed and the UI updates.
      for (final track in stream.getVideoTracks()) {
        track.onEnded = () => stopScreenshare();
      }
      session.addLocalStream(
          stream, matrix.SDPStreamMetadataPurpose.Screenshare);
    }
  }

  @override
  Future<void> stopScreenshare() async {
    for (var element in session.getLocalStreams.where((element) =>
        element.purpose == matrix.SDPStreamMetadataPurpose.Screenshare)) {
      await session.removeLocalStream(element);
    }
  }

  @override
  Future<void> setCamera(MediaDeviceInfo? device) async {
    if (session.localUserMediaStream!.stream!
            .getTracks()
            .any((element) => element.kind == "video") ==
        false) {
      await session.insertVideoTrackToAudioOnlyStream();
    }

    await session.setLocalVideoMuted(false);
    // The SDK only reports the mute change on the stream itself, so
    // tell listeners (voice panel, call view) the session changed.
    _onStateChanged.add(null);
  }

  @override
  Future<void> stopCamera() async {
    await session.setLocalVideoMuted(true);
    _onStateChanged.add(null);
  }

  void initStreams() {
    List<MatrixVoipStream> result = List.empty(growable: true);
    streams = result;
    // Made only to say that the call ended (MatrixVoipComponent): it shows
    // nothing, and nobody would close what it opened.
    if (state == VoipState.ended) return;

    var s = List<matrix.WrappedMediaStream>.from(session.getLocalStreams,
        growable: true);
    s.addAll(session.getRemoteStreams);

    for (var stream in s) {
      if (!shouldAddStream(stream)) {
        continue;
      }

      if (!result
          .any((element) => element.stream.stream?.id == stream.stream?.id)) {
        result.add(MatrixVoipStream(stream, this));
      }
    }
  }

  bool shouldAddStream(matrix.WrappedMediaStream stream) {
    if (stream.purpose == matrix.SDPStreamMetadataPurpose.Screenshare &&
        stream.videoMuted) {
      return false;
    }

    if (![
      matrix.SDPStreamMetadataPurpose.Screenshare,
      matrix.SDPStreamMetadataPurpose.Usermedia
    ].contains(stream.purpose)) {
      return false;
    }

    return true;
  }

  void onStreamAdded(matrix.WrappedMediaStream event) {
    if (shouldAddStream(event)) {
      final s = MatrixVoipStream(event, this);
      if (_isDeafened) {
        var tracks = event.stream?.getAudioTracks();
        if (tracks != null) {
          for (var track in tracks) {
            Helper.setVolume(0.0, track);
          }
        }
      }
      streams.add(s);
      _onStateChanged.add(null);
    }
  }

  void onStreamRemoved(matrix.WrappedMediaStream event) {
    final gone = streams.where((e) => e.streamId == event.stream?.id).toList();
    streams.removeWhere(gone.contains);
    for (final stream in gone.whereType<MatrixVoipStream>()) {
      unawaited(stream.dispose());
    }
    _onStateChanged.add(null);
  }

  @override
  Future<ScreenCaptureSource?> pickScreenCapture(BuildContext context) async {
    // The browser picks the screen itself in getDisplayMedia; the desktop
    // source list this asked for is not implemented there, so the button
    // did nothing on the web.
    if (PlatformUtils.isWeb) {
      return WebrtcBrowserScreenCaptureSource();
    }
    return WebrtcScreencaptureSource.showSelectSourcePrompt(context);
  }

  @override
  double get generalAudioLevel => (remoteUserMediaStream?.audiolevel ?? 0) * 3;

  @override
  Stream<void> get onUpdateVolumeVisualizers => _onVolumeChanged.stream;
}
