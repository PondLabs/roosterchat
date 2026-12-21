import 'dart:async';
import 'dart:ui';

import 'package:rooster/debug/log.dart';
import 'package:rooster/diagnostic/speed_log/media_show_trace.dart';
import 'package:rooster/utils/mime.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_blurhash/flutter_blurhash.dart';

enum LODImageType {
  blurhash,
  thumbnail,
  fullres,
}

class LODImageProvider extends ImageProvider<String> {
  LODImageProvider(
      {this.blurhash,
      this.loadThumbnail,
      this.loadFullRes,
      this.thumbnailHeight,
      required this.id,
      this.fullResHeight,
      this.traceShows = false,
      this.forgetsFailures = false,
      this.autoLoadFullRes = true});
  String id;

  /// A load that failed is forgotten: the picture leaves the image cache,
  /// and the next display, or [fetchThumbnail] / [fetchFullRes], asks
  /// again (a chat's pictures). Otherwise it stays failed for the session
  /// (avatars, emojis), so a list shown again asks nothing.
  final bool forgetsFailures;

  /// Each level shown is a `media_show` span in the speed log
  /// ([MediaShowTrace]): a chat's pictures, not avatars nor emojis.
  final bool traceShows;
  String? blurhash;
  String? get mimeType => completer?.mimeType;
  bool autoLoadFullRes;
  Future<Uint8List?> Function()? loadThumbnail;
  Future<Uint8List?> Function()? loadFullRes;

  StreamController<void> _lodChangedController = StreamController.broadcast();

  Stream<void> get onLODChanged => _lodChangedController.stream;
  WeakReference<LODImageCompleter>? _completerRef;
  LODImageCompleter? get completer => _completerRef?.target;
  set completer(LODImageCompleter? value) {
    _completerRef = value == null ? null : WeakReference(value);
  }

  int? thumbnailHeight;
  int? fullResHeight;

  Future<bool> hasCachedFullres() async {
    return false;
  }

  Future<bool> hasCachedThumbnail() async {
    return false;
  }

  @override
  Future<String> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<String>(id);
  }

  @override
  void resolveStreamForKey(ImageConfiguration configuration, ImageStream stream,
      String key, ImageErrorListener handleError) {
    super.resolveStreamForKey(configuration, stream, key, handleError);

    completer = stream.completer as LODImageCompleter;
  }

  @override
  ImageStreamCompleter loadImage(String key, ImageDecoderCallback decode) {
    completer = LODImageCompleter(
        blurhash: blurhash,
        loadThumbnail: loadThumbnail,
        loadFullRes: loadFullRes,
        callback: decode,
        onLODChanged: () {
          _lodChangedController.add(null);
        },
        hasCachedFullres: hasCachedFullres,
        hasCachedThumbnail: hasCachedThumbnail,
        thumbnailHeight: thumbnailHeight,
        fullResHeight: fullResHeight,
        autoLoadFullres: autoLoadFullRes,
        traceShows: traceShows,
        forgetsFailures: forgetsFailures,
        // Failed: out of the image cache, so the next display of this
        // picture starts over instead of finding the failure.
        onFailed: forgetsFailures
            ? () => PaintingBinding.instance.imageCache.evict(key)
            : null);
    return completer!;
  }

  /// Makes sure there is a completer to fetch through: resolving creates
  /// one (through the image cache, which keeps it alive while the image is
  /// cached) without leaving a listener on it, which is what used to keep
  /// every image fetched this way decoded, and animating, for ever.
  void _ensureCompleter() {
    if (completer == null) {
      resolve(const ImageConfiguration());
    }
  }

  Future<void> fetchThumbnail() async {
    _ensureCompleter();

    await completer?.fetchThumbnail();
  }

  Future<void> fetchFullRes() async {
    _ensureCompleter();

    await completer?.fetchFullRes();
  }
}

class LODImageCompleter extends ImageStreamCompleter {
  String? blurhash;
  Future<bool> Function()? hasCachedThumbnail;
  Future<bool> Function()? hasCachedFullres;
  Future<Uint8List?> Function()? loadThumbnail;
  Future<Uint8List?> Function()? loadFullRes;
  Function()? onLODChanged;
  LODImageType? currentlyLoadedImage;
  final double _scale = 1;
  ImageInfo? currentImage;
  FrameInfo? _nextFrame;
  Codec? _codec;

  /// When the shown frame appeared; null when it was shown between two app
  /// frames, which have no timestamp: its time counts from the next one.
  Duration? _shownTimestamp;
  ImageDecoderCallback callback;
  Duration? _frameDuration;
  bool _frameCallbackScheduled = false;
  bool autoLoadFullres;
  String? mimeType;
  int _framesEmitted = 0;
  int? thumbnailHeight;
  int? fullResHeight;
  double scale = 1;
  Timer? _timer;
  Future? fullResLoading = null;
  Future? thumbnailLoading = null;

  /// Called when loading failed with no picture to show.
  void Function()? onFailed;

  /// See [LODImageProvider.traceShows].
  bool traceShows;

  /// See [LODImageProvider.forgetsFailures].
  bool forgetsFailures;

  /// Loading failed, and is not asked again ([forgetsFailures] false).
  bool _gaveUp = false;

  LODImageCompleter(
      {this.blurhash,
      required this.callback,
      this.loadThumbnail,
      this.loadFullRes,
      this.hasCachedFullres,
      this.hasCachedThumbnail,
      this.thumbnailHeight,
      this.onLODChanged,
      this.fullResHeight,
      this.onFailed,
      this.traceShows = false,
      this.forgetsFailures = false,
      this.autoLoadFullres = true}) {
    loadImages();
  }

  Future<void> loadImages() async {
    if (loadFullRes != null &&
        autoLoadFullres &&
        hasCachedFullres != null &&
        await (hasCachedFullres!.call()) == true) {
      _loadFullRes();
      return;
    }

    if (loadThumbnail != null &&
        hasCachedThumbnail != null &&
        await (hasCachedThumbnail!.call()) == true) {
      _loadThumbnail();
      return;
    }

    if (blurhash != null) _loadBlurhash();
    if (loadThumbnail != null) _loadThumbnail();
    if (loadFullRes != null && autoLoadFullres) _loadFullRes();
  }

  Future<void> _loadBlurhash() async {
    var image =
        await blurHashDecodeImage(blurHash: blurhash!, width: 10, height: 10);

    if (currentlyLoadedImage == null) {
      currentlyLoadedImage = LODImageType.blurhash;
      final info = ImageInfo(image: image);
      currentImage = info;
      setImage(info);
    } else {
      image.dispose();
    }

    onLODChanged?.call();
  }

  Future<void> _loadThumbnail() async {
    if (_gaveUp) return;
    if (thumbnailLoading != null) return thumbnailLoading;
    if (currentlyLoadedImage == LODImageType.thumbnail) return;
    if (currentlyLoadedImage == LODImageType.fullres) return;

    final loading = thumbnailLoading =
        _load(LODImageType.thumbnail, loadThumbnail!, thumbnailHeight);
    await loading;
    // Cleared, failed or not: the next fetch asks again.
    if (identical(thumbnailLoading, loading)) thumbnailLoading = null;
    onLODChanged?.call();
  }

  Future<void> fetchFullRes() async {
    return _loadFullRes();
  }

  Future<void> fetchThumbnail() async {
    return _loadThumbnail();
  }

  Future<void> _loadFullRes() async {
    if (_gaveUp) return;
    if (fullResLoading != null) {
      return fullResLoading;
    }

    if (currentlyLoadedImage == LODImageType.fullres) {
      return;
    }

    if (loadFullRes == null) {
      return;
    }

    final loading = fullResLoading =
        _load(LODImageType.fullres, loadFullRes!, fullResHeight);
    await loading;
    if (identical(fullResLoading, loading)) fullResLoading = null;
    onLODChanged?.call();
  }

  /// Loads and shows one level of the picture. Never throws: a failure is
  /// reported to the stream ([_failed]).
  Future<void> _load(LODImageType type, Future<Uint8List?> Function() load,
      int? height) async {
    final trace = traceShows
        ? MediaShowTrace.start(thumbnail: type == LODImageType.thumbnail)
        : null;
    try {
      var bytes = trace == null ? await load() : await trace.run(load);
      if (bytes == null) {
        trace?.dropped();
        return;
      }

      mimeType = Mime.lookupType("", data: bytes);
      var codec = await callback(
        await ImmutableBuffer.fromUint8List(bytes),
        getTargetSize: (intrinsicWidth, intrinsicHeight) {
          if (height == null ||
              (intrinsicHeight > 0 && intrinsicHeight <= height)) {
            return const TargetImageSize();
          }
          return TargetImageSize(height: height);
        },
      );
      trace?.decoded();

      final painted = hasListeners;
      await _setCodec(type, codec);
      trace?.shown(painted: painted);
    } catch (error, stack) {
      trace?.failed();
      _failed(type, error, stack);
    }
  }

  /// Loading [type] failed. With a picture shown, or the other level still
  /// loading, nothing changes; otherwise the stream gets the error (the
  /// failed state) and [onFailed] is called.
  void _failed(LODImageType type, Object error, StackTrace stack) {
    if (currentlyLoadedImage == LODImageType.thumbnail ||
        currentlyLoadedImage == LODImageType.fullres) {
      // The picture stays as it is, so this is the only trace of it: GIFs
      // stood still for a while and nothing said why.
      Log.onError(error, stack,
          content: "Could not load the ${type.name} of a picture");
      return;
    }
    final other =
        type == LODImageType.thumbnail ? fullResLoading : thumbnailLoading;
    if (other != null) return;
    if (!forgetsFailures) _gaveUp = true;
    onFailed?.call();
    reportError(
      context: ErrorDescription('loading a picture'),
      exception: error,
      stack: stack,
      silent: true,
    );
  }

  Future<void> _setCodec(LODImageType type, Codec codec) async {
    // Do not downgrade an already loaded fullres image if a slower thumbnail
    // finishes later.
    if (currentlyLoadedImage == LODImageType.fullres &&
        type != LODImageType.fullres) {
      codec.dispose();
      return;
    }
    _timer?.cancel();
    _timer = null;
    _nextFrame?.image.dispose();
    _nextFrame = null;
    _codec?.dispose();
    _codec = codec;
    _frameDuration = null;
    _framesEmitted = 0;
    currentlyLoadedImage = type;
    await _decodeNextFrameAndSchedule();
  }

  Future<void> _decodeNextFrameAndSchedule() async {
    final codec = _codec;
    if (codec == null) return;

    _nextFrame?.image.dispose();
    _nextFrame = null;

    final frame = await codec.getNextFrame();
    if (!identical(_codec, codec)) {
      frame.image.dispose();
      return;
    }

    if (codec.frameCount == 1) {
      final info = ImageInfo(
        image: frame.image,
        scale: _scale,
        debugLabel: debugLabel,
      );
      currentImage = info;
      setImage(info);
      _framesEmitted += 1;
      // Release the single-frame decoder immediately once its image is cached
      // on the ImageStreamCompleter.
      codec.dispose();
      _codec = null;
      return;
    }

    if (_framesEmitted == 0) {
      final info = ImageInfo(
        image: frame.image,
        scale: _scale,
        debugLabel: debugLabel,
      );
      currentImage = info;
      setImage(info);
      _framesEmitted = 1;
      _frameDuration = frame.duration;
      _shownTimestamp = null;
      if (hasListeners) {
        await _decodeNextFrameAndSchedule();
      }
      return;
    }

    _nextFrame = frame;
    if (hasListeners) {
      _scheduleAppFrame();
    }
  }

  void _scheduleAppFrame() {
    if (_frameCallbackScheduled) {
      return;
    }
    _frameCallbackScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback(_handleAppFrame);
  }

  void _handleAppFrame(Duration timestamp) {
    _frameCallbackScheduled = false;
    if (!hasListeners || _nextFrame == null || _codec == null) {
      return;
    }
    final shownTimestamp = _shownTimestamp ??= timestamp;
    if (_isFirstFrame() || _hasFrameDurationPassed(timestamp)) {
      final frame = _nextFrame!;
      _nextFrame = null;
      final info = ImageInfo(
        image: frame.image,
        scale: _scale,
        debugLabel: debugLabel,
      );
      currentImage = info;
      setImage(info);
      _framesEmitted += 1;
      _shownTimestamp = timestamp;
      _frameDuration = frame.duration;
      final int completedCycles = _framesEmitted ~/ _codec!.frameCount;
      if (_codec!.repetitionCount == -1 ||
          completedCycles <= _codec!.repetitionCount) {
        _decodeNextFrameAndSchedule();
      }
      return;
    }
    final Duration delay = _frameDuration! - (timestamp - shownTimestamp);
    _timer?.cancel();
    _timer = Timer(delay * timeDilation, () {
      _scheduleAppFrame();
    });
  }

  @override
  void addListener(ImageStreamListener listener) {
    final hadListeners = hasListeners;
    super.addListener(listener);
    if (!hadListeners && _codec != null && _codec!.frameCount > 1) {
      if (_nextFrame != null) {
        _scheduleAppFrame();
      } else {
        _decodeNextFrameAndSchedule();
      }
    }
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
      _nextFrame?.image.dispose();
      _nextFrame = null;
    }
  }

  bool _isFirstFrame() {
    return _frameDuration == null;
  }

  bool _hasFrameDurationPassed(Duration timestamp) {
    return timestamp - _shownTimestamp! >= _frameDuration!;
  }
}
