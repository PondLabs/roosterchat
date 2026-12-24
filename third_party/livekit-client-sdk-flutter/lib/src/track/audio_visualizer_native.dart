import 'dart:async';

import 'package:flutter/services.dart' show EventChannel;

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../events.dart' show AudioVisualizerEvent;
import '../support/native.dart' show Native;
import '../track/local/local.dart';
import 'audio_visualizer.dart';

class AudioVisualizerNative extends AudioVisualizer {
  EventChannel? _eventChannel;
  StreamSubscription? _streamSubscription;

  final AudioTrack? _audioTrack;
  final AudioVisualizerOptions visualizerOptions;

  MediaStreamTrack get mediaStreamTrack => _audioTrack!.mediaStreamTrack;

  AudioVisualizerNative(this._audioTrack, {required this.visualizerOptions}) {
    onDispose(() async {
      await events.dispose();
    });
  }

  @override
  Future<void> start() async {
    // ROOSTER: a second start while the first is on its way replaced the native
    // sink, and a stop in that time did nothing, so the sink stayed for good.
    if (_eventChannel != null || _starting) {
      return;
    }
    _starting = true;
    _stopped = false;
    final trackId = mediaStreamTrack.id!;
    try {
      await _startNative(trackId);
    } finally {
      _starting = false;
    }
  }

  bool _starting = false;
  bool _stopped = false;

  Future<void> _startNative(String trackId) async {
    await Native.startVisualizer(
      trackId,
      isCentered: visualizerOptions.centeredBands,
      barCount: visualizerOptions.barCount,
      visualizerId: visualizerId,
      smoothTransition: visualizerOptions.smoothTransition,
    );

    if (_stopped) {
      await Native.stopVisualizer(trackId, visualizerId: visualizerId);
      return;
    }

    _eventChannel = EventChannel('io.livekit.audio.visualizer/eventChannel-$trackId-$visualizerId');
    _streamSubscription = _eventChannel?.receiveBroadcastStream().listen((event) {
      events.emit(AudioVisualizerEvent(
        track: _audioTrack!,
        event: event,
      ));
    });
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    if (_eventChannel == null) {
      return;
    }

    // Cancel subscription before native stop, otherwise the native
    // StreamHandler is already removed and cancel throws MissingPluginException.
    await _streamSubscription?.cancel();
    _streamSubscription = null;
    _eventChannel = null;

    await Native.stopVisualizer(mediaStreamTrack.id!, visualizerId: visualizerId);
  }
}

AudioVisualizer createVisualizerImpl(AudioTrack track, {AudioVisualizerOptions? options}) =>
    AudioVisualizerNative(track, visualizerOptions: options ?? AudioVisualizerOptions());
