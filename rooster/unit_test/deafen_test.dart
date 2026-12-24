import 'dart:async';
import 'package:rooster/client/call_manager.dart';
import 'package:rooster/client/client_manager.dart';
import 'package:rooster/client/components/voip/voip_session.dart';
import 'package:rooster/client/components/voip/voip_stream.dart';
import 'package:test/test.dart';

class FakeVoipSession implements VoipSession {
  @override
  bool isMicrophoneMuted = false;

  @override
  bool isDeafened = false;

  final List<FakeVoipStream> _streams = [];

  @override
  List<VoipStream> get streams => _streams;

  final StreamController<void> _stateChanged = StreamController.broadcast();
  @override
  Stream<void> get onStateChanged => _stateChanged.stream;

  final StreamController<VoipState> _connectionChanged =
      StreamController.broadcast();
  @override
  Stream<VoipState> get onConnectionStateChanged => _connectionChanged.stream;

  final StreamController<void> _volumeChanged = StreamController.broadcast();
  @override
  Stream<void> get onUpdateVolumeVisualizers => _volumeChanged.stream;

  @override
  Future<void> setMicrophoneMute(bool state) async {
    isMicrophoneMuted = state;
    // Unmuting while deafened undeafens too, as in Discord.
    if (!state && isDeafened) {
      isDeafened = false;
      _restoreStreamsVolume();
    }
    _stateChanged.add(null);
  }

  @override
  Future<void> setDeafened(bool state) async {
    isDeafened = state;
    if (state) {
      isMicrophoneMuted = true;
      _silenceStreamsVolume();
    } else {
      isMicrophoneMuted = false;
      _restoreStreamsVolume();
    }
    _stateChanged.add(null);
  }

  void _silenceStreamsVolume() {
    for (var stream in _streams) {
      if (stream.direction == VoipStreamDirection.incoming) {
        stream.currentPlayingVolume = 0.0;
      }
    }
  }

  void _restoreStreamsVolume() {
    for (var stream in _streams) {
      if (stream.direction == VoipStreamDirection.incoming) {
        stream.currentPlayingVolume = stream.userConfiguredVolume;
      }
    }
  }

  void addStream(FakeVoipStream stream) {
    _streams.add(stream);
    if (isDeafened && stream.direction == VoipStreamDirection.incoming) {
      stream.currentPlayingVolume = 0.0;
    } else {
      stream.currentPlayingVolume = stream.userConfiguredVolume;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeVoipStream implements VoipStream {
  @override
  final VoipStreamDirection direction;
  @override
  final VoipStreamType type;
  @override
  final String streamUserId;

  double userConfiguredVolume = 1.0;
  double currentPlayingVolume = 1.0;

  FakeVoipStream({
    required this.direction,
    required this.type,
    required this.streamUserId,
    this.userConfiguredVolume = 1.0,
  }) {
    currentPlayingVolume = userConfiguredVolume;
  }

  @override
  Future<void> setVolume(double volume) async {
    userConfiguredVolume = volume;
    currentPlayingVolume = volume;
  }

  @override
  double get volume => currentPlayingVolume;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group("CallManager Deafen Coordination", () {
    test("deafen(), undeafen() and toggleDeafen() control active sessions", () {
      final clientManager = ClientManager();
      final callManager = CallManager(clientManager);
      final session = FakeVoipSession();
      callManager.currentSessions.add(session);

      expect(callManager.isDeafened, isFalse);

      callManager.deafen();
      expect(callManager.isDeafened, isTrue);
      expect(session.isDeafened, isTrue);
      expect(session.isMicrophoneMuted, isTrue);

      callManager.undeafen();
      expect(callManager.isDeafened, isFalse);
      expect(session.isDeafened, isFalse);
      expect(session.isMicrophoneMuted, isFalse);

      callManager.toggleDeafen();
      expect(callManager.isDeafened, isTrue);

      callManager.toggleDeafen();
      expect(callManager.isDeafened, isFalse);
    });

    test(
        "CallManager unmute() and toggleMute() un-deafens when deafened (Discord rule)",
        () {
      final clientManager = ClientManager();
      final callManager = CallManager(clientManager);
      final session = FakeVoipSession();
      callManager.currentSessions.add(session);

      callManager.deafen();
      expect(callManager.isDeafened, isTrue);
      expect(session.isMicrophoneMuted, isTrue);

      // Unmuting undeafens and opens the microphone.
      callManager.unmute();
      expect(callManager.isDeafened, isFalse);
      expect(session.isDeafened, isFalse);
      expect(session.isMicrophoneMuted, isFalse);

      // The same through toggleMute().
      callManager.deafen();
      expect(callManager.isDeafened, isTrue);
      expect(session.isMicrophoneMuted, isTrue);

      callManager.toggleMute();
      expect(callManager.isDeafened, isFalse);
      expect(session.isDeafened, isFalse);
      expect(session.isMicrophoneMuted, isFalse);
    });
  });
}
