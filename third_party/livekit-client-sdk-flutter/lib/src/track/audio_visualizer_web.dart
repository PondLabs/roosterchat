import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../events.dart' show AudioVisualizerEvent;
import '../logger.dart' show logger;
import 'audio_visualizer.dart';
import 'local/local.dart' show AudioTrack;
import 'web/_audio_analyser.dart';

class AudioVisualizerWeb extends AudioVisualizer {
  AudioAnalyser? _audioAnalyser;
  MultiBandTrackVolumeOptions options = MultiBandTrackVolumeOptions();
  Timer? _timer;
  final AudioTrack? _audioTrack;
  MediaStreamTrack get mediaStreamTrack => _audioTrack!.mediaStreamTrack;

  final AudioVisualizerOptions visualizerOptions;

  AudioVisualizerWeb(this._audioTrack, {required this.visualizerOptions}) {
    onDispose(() async {
      await events.dispose();
    });
  }

  @override
  Future<void> start() async {
    if (_audioAnalyser != null) {
      return;
    }

    final bands = visualizerOptions.barCount;

    // Override smoothingTimeConstant to a very low valiue if smoothTransition is false
    var currentAnalyserOptions = options.analyserOptions ?? const AudioAnalyserOptions();
    if (!visualizerOptions.smoothTransition) {
      currentAnalyserOptions = AudioAnalyserOptions(
        fftSize: currentAnalyserOptions.fftSize,
        maxDecibels: currentAnalyserOptions.maxDecibels,
        minDecibels: currentAnalyserOptions.minDecibels,
        smoothingTimeConstant: 0.02,
      );
    }

    _audioAnalyser = createAudioAnalyser(_audioTrack!, currentAnalyserOptions);

    final bufferLength = _audioAnalyser?.analyser.frequencyBinCount ?? 0;
    // ROOSTER: allocate the JS Float32Array once and materialize its Dart view
    // once per tick instead of calling tmp.toDart 2,049 times every 32 ms.
    final tmp = JSFloat32Array.withLength(bufferLength);
    final loPass = math.min(options.loPass!.toInt(), bufferLength);
    final hiPass = math.min(options.hiPass!.toInt(), bufferLength);
    final span = math.max(0, hiPass - loPass);
    final chunkSize = math.max(1, (span / (bands + 1)).ceil());

    _timer = Timer.periodic(
      Duration(milliseconds: options.updateInterval!.toInt()),
      (timer) {
        try {
          _audioAnalyser?.analyser.getFloatFrequencyData(tmp);
          final dartBuf = tmp.toDart;
          Float32List chunks = Float32List(visualizerOptions.barCount);

          for (var i = 0; i < bands; i++) {
            final start = loPass + i * chunkSize;
            final end = math.min(loPass + (i + 1) * chunkSize, hiPass);
            var sum = 0.0;
            for (var j = start; j < end; j++) {
              final value = dartBuf[j];
              if (!value.isInfinite && !value.isNaN) {
                sum += normalizeDb(value);
              }
            }
            chunks[i] = sum / chunkSize;
          }

          if (visualizerOptions.centeredBands) {
            chunks = centerBands(chunks);
          }

          events.emit(AudioVisualizerEvent(
            track: _audioTrack,
            event: chunks,
          ));
        } catch (e) {
          logger.warning('Error in visualizer: $e');
        }
      },
    );
  }

  Float32List centerBands(Float32List sortedBands) {
    final centeredBands = Float32List(sortedBands.length);
    var leftIndex = sortedBands.length / 2;
    var rightIndex = leftIndex;

    for (var index = 0; index < sortedBands.length; index++) {
      final value = sortedBands[index];
      if (index % 2 == 0) {
        // Place value to the right
        centeredBands[rightIndex.toInt()] = value;
        rightIndex += 1;
      } else {
        // Place value to the left
        leftIndex -= 1;
        centeredBands[leftIndex.toInt()] = value;
      }
    }

    return centeredBands;
  }

  @override
  Future<void> stop() async {
    if (_audioAnalyser == null) {
      return;
    }

    events.emit(AudioVisualizerEvent(
      track: _audioTrack!,
      event: [],
    ));

    _timer?.cancel();
    _timer = null;

    await _audioAnalyser?.cleanup();
    _audioAnalyser = null;
  }
}

class MultiBandTrackVolumeOptions {
  /// cut off of frequency bins on the lower end
  /// Note: this is not a frequency measure, but in relation to analyserOptions.fftSize,
  final num? loPass;

  /// cut off of frequency bins on the higher end
  /// Note: this is not a frequency measure, but in relation to analyserOptions.fftSize,
  final num? hiPass;

  /// update should run every x ms
  final num? updateInterval;

  final AudioAnalyserOptions? analyserOptions;

  const MultiBandTrackVolumeOptions({
    this.loPass = 0,
    this.hiPass = 170,
    // ROOSTER: 100 ms (10 Hz) matches the 400 ms speaking-hold indicator while
    // cutting JS-interop visualizer work by 3x per participant.
    this.updateInterval = 100,
    this.analyserOptions = const AudioAnalyserOptions(),
  });
}

double normalizeDb(num value) {
  const minDb = -100.0;
  const maxDb = -10.0;

  var db = 1.0 - (math.max(minDb, math.min(maxDb, value)) * -1.0).toDouble() / 100.0;
  db = math.sqrt(db);

  return db;
}

List<num> normalizeFrequencies(List<double> frequencies) {
  // Normalize all frequency values
  return frequencies.map((value) {
    if (value.isInfinite || value.isNaN) {
      return 0;
    }
    return normalizeDb(value);
  }).toList();
}

AudioVisualizer createVisualizerImpl(AudioTrack track, {AudioVisualizerOptions? options}) =>
    AudioVisualizerWeb(track, visualizerOptions: options ?? AudioVisualizerOptions());
