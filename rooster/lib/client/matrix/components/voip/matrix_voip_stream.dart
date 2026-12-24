import 'dart:async';

import 'package:rooster/client/components/voip/voip_stream.dart';
import 'package:rooster/client/matrix/components/voip/matrix_voip_session.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/main.dart';
import 'package:rooster/utils/list_extension.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:matrix/matrix.dart';

class MatrixVoipStream implements VoipStream {
  WrappedMediaStream stream;
  MatrixVoipSession session;

  RTCVideoRenderer? renderer;

  StreamController _onChanged = StreamController.broadcast();

  @override
  Stream<void> get onStreamChanged => _onChanged.stream;

  MatrixVoipStream(this.stream, this.session) {
    setVolume(preferences.getVoipUserVolume(streamUserId));
    initRenderer();
    _streamSub = stream.onStreamChanged.stream.listen(_onStreamChanged);
  }

  StreamSubscription? _streamSub;
  bool _disposed = false;
  bool _openingRenderer = false;

  /// The stream is gone, or its call is. The renderer holds a native texture
  /// (an <audio> and a <video> element on the web) until it is disposed.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final r = renderer;
    renderer = null;
    _streamSub?.cancel();
    _onChanged.close();
    if (r != null) await _release(r);
  }

  static Future<void> _release(RTCVideoRenderer r) async {
    try {
      r.srcObject = null;
      await r.dispose();
    } catch (e, s) {
      Log.onError(e, s, content: "Could not dispose of a call's renderer");
    }
  }

  void _onStreamChanged(MediaStream event) {
    if (_disposed) return;
    if (renderer != null) {
      renderer!.srcObject = event;
    } else {
      initRenderer();
    }

    _onChanged.add(());
  }

  Future<void> initRenderer() async {
    if (_disposed || _openingRenderer) return;
    if (stream.stream?.getVideoTracks().isNotEmpty == true) {
      _openingRenderer = true;
      final r = RTCVideoRenderer();
      try {
        await r.initialize();
      } finally {
        _openingRenderer = false;
      }
      // The call ended while it was opening.
      if (_disposed) return _release(r);
      r.srcObject = stream.stream;

      renderer = r;
      // ROOSTER: views built before the renderer existed (e.g. the voice
      // panel's live preview) need to know there is now something to draw.
      _onChanged.add(());
    }
  }

  @override
  VoipStreamType get type {
    if (stream.purpose == SDPStreamMetadataPurpose.Screenshare) {
      return VoipStreamType.screenshare;
    }

    if (stream.videoMuted) {
      return VoipStreamType.audio;
    } else {
      return VoipStreamType.video;
    }
  }

  @override
  String get streamUserId => stream.participant.userId;

  @override
  String get streamOwnerId => stream.participant.userId;

  @override
  String get label => stream.stream?.getTracks().first.label ?? "";

  @override
  double get audiolevel {
    var tracks = stream.stream?.getAudioTracks();
    var track = tracks?.firstOrNull;

    if (track == null) {
      return 0;
    }

    var stats = session.stats;

    if (stats == null) {
      return 0;
    }

    var stat = stats.tryFirstWhere((element) {
      if (element.values.containsKey("trackIdentifier") == false) {
        return false;
      }

      if (element.values.containsKey("audioLevel") == false) {
        return false;
      }

      return element.values["trackIdentifier"] == track.id;
    });

    if (stat == null) return 0;
    return stat.values["audioLevel"] > 0.2 ? 1.0 : 0;
  }

  @override
  double? get aspectRatio {
    if (renderer != null) {
      final width = renderer!.videoWidth;
      final height = renderer!.videoHeight;
      if (width > 0 && height > 0) {
        var ratio = renderer!.videoWidth / renderer!.videoHeight;
        return ratio;
      }
    }

    return 1;
  }

  @override
  String get streamId => stream.stream?.id ?? "UNKNOWN_STREAM_ID";

  @override
  bool operator ==(Object other) {
    if (other is! MatrixVoipStream) return false;
    return streamId == other.streamId;
  }

  @override
  int get hashCode => streamId.hashCode;

  @override
  Widget? buildVideoRenderer(BoxFit fit, Key key) {
    if (renderer == null) {
      return CircularProgressIndicator();
    }

    // ROOSTER: each view gets its own renderer instead of sharing [renderer].
    // The same stream can be on screen twice (call view + the voice panel's
    // live preview) and on web an RTCVideoView owns the renderer's single
    // <video> element, so two views on one renderer fight over it.
    return _MatrixVideoView(this, fit: fit, key: key);
  }

  @override
  VoipStreamDirection get direction => stream.isLocal()
      ? VoipStreamDirection.outgoing
      : VoipStreamDirection.incoming;

  @override
  bool get isMuted => stream.audioMuted;

  @override
  bool get isDeafened => false;

  @override
  // TODO: implement stats
  String get stats => session.stats.toString();

  @override
  Future<void> setVolume(double volume) async {
    preferences.setVoipUserVolume(streamUserId, volume);

    var tracks = stream.stream?.getAudioTracks();

    if (tracks != null) {
      for (var track in tracks) {
        await Helper.setVolume(volume, track);
      }
    }
  }

  @override
  double get volume => preferences.getVoipUserVolume(streamUserId);

  // A 1:1 call has one remote party, whose screen share always plays.
  @override
  bool get requiresWatching => false;

  @override
  bool get isWatching => true;

  @override
  Future<void> watch() async {}

  @override
  Future<void> stopWatching() async {}
}

/// Points [renderer], which belongs to a single view, at [stream] for its
/// video only.
///
/// On web every renderer plays a remote stream's audio through an <audio>
/// element of its own, and [MatrixVoipStream.renderer] already plays it, so
/// the view's renderer is muted. The element is created by the `srcObject`
/// setter, which is why muting comes after it. Native renderers never play
/// audio, and their `muted` setter mutes the track itself, so they are left
/// alone.
void attachVideoOnly(VideoRenderer renderer, MediaStream? stream,
    {bool isWeb = kIsWeb}) {
  renderer.srcObject = stream;
  if (isWeb && stream != null) {
    renderer.muted = true;
  }
}

/// Renders a [MatrixVoipStream] with a renderer owned by this view, mirroring
/// how LiveKit's `VideoTrackRenderer` works. Disposed with the view.
class _MatrixVideoView extends StatefulWidget {
  const _MatrixVideoView(this.stream, {required this.fit, super.key});
  final MatrixVoipStream stream;
  final BoxFit fit;

  @override
  State<_MatrixVideoView> createState() => _MatrixVideoViewState();
}

class _MatrixVideoViewState extends State<_MatrixVideoView> {
  RTCVideoRenderer? _renderer;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.stream.onStreamChanged.listen((_) {
      final source = widget.stream.stream.stream;
      if (_renderer != null && source != null) {
        attachVideoOnly(_renderer!, source);
      }
      if (mounted) setState(() {});
    });
    _init();
  }

  Future<void> _init() async {
    final r = RTCVideoRenderer();
    await r.initialize();
    if (!mounted) {
      await r.dispose();
      return;
    }
    attachVideoOnly(r, widget.stream.stream.stream);
    setState(() => _renderer = r);
  }

  @override
  void dispose() {
    _sub?.cancel();
    final r = _renderer;
    _renderer = null;
    if (r != null) {
      r.srcObject = null;
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _renderer;
    if (r == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (widget.fit == BoxFit.contain) {
      return AspectRatio(
          aspectRatio: widget.stream.aspectRatio ?? 1, child: RTCVideoView(r));
    }

    return RTCVideoView(
      r,
      objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
    );
  }
}
