import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

class StarTrailsBackground extends StatefulWidget {
  const StarTrailsBackground({super.key, this.child});
  final Widget? child;

  @override
  State<StarTrailsBackground> createState() => _StarTrailsBackgroundState();
}

class _StarTrailsBackgroundState extends State<StarTrailsBackground> {
  static bool loadingShader = false;
  static FragmentShader? shader;
  final ValueNotifier<double> _time = ValueNotifier<double>(0);
  Timer? _timer;
  bool _animate = true;
  bool _tickerEnabled = false;
  bool _frameCallbackScheduled = false;
  Duration? _previous;
  int _slowFrames = 0;

  void loadShader() async {
    loadingShader = true;

    var program =
        await FragmentProgram.fromAsset('assets/shader/constellation.frag');
    shader = program.fragmentShader();

    WidgetsBinding.instance.addPostFrameCallback((timeStamp) async {
      if (mounted) {
        setState(() {
          loadingShader = false;
        });
      }
    });
  }

  @override
  void initState() {
    super.initState();
    if (shader == null && loadingShader == false) {
      loadShader();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled == _tickerEnabled) return;
    _tickerEnabled = enabled;
    if (_tickerEnabled && _animate) {
      _previous = null;
      _startTimer();
      _scheduleFrameTimingCheck();
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _startTimer() {
    if (_timer != null) return;
    // Drive the shader via Timer.periodic + ValueNotifier + CustomPaint(repaint)
    // instead of setState() (which rebuilt widget.child 60x/s) or a Ticker
    // (which synchronously marks hasScheduledFrame=true inside every frame and
    // prevents pumpAndSettle() from ever settling under fullyLive tests).
    _timer = Timer.periodic(const Duration(milliseconds: 16), _frameTimer);
  }

  void _scheduleFrameTimingCheck() {
    if (_frameCallbackScheduled || !_animate || !_tickerEnabled) return;
    _frameCallbackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback(_updateFrameTiming);
  }

  void _frameTimer(Timer timer) {
    if (!_animate || !_tickerEnabled) {
      timer.cancel();
      if (identical(_timer, timer)) _timer = null;
      return;
    }
    if (shader != null) {
      _time.value += (1 / 60) * 0.3;
    }
  }

  void _updateFrameTiming(Duration timeStamp) {
    _frameCallbackScheduled = false;
    if (!mounted || !_animate || !_tickerEnabled) return;
    final prev = _previous;
    if (prev != null) {
      final diffMs = (timeStamp - prev).inMilliseconds;
      if (diffMs > 34) {
        _slowFrames += 1;
        if (_slowFrames > 10) {
          print("Disabling splash animation due to poor performance");
          _animate = false;
          _timer?.cancel();
          _timer = null;
          return;
        }
      }
    }
    _previous = timeStamp;
    _scheduleFrameTimingCheck();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (shader == null) {
      return const Center(child: CircularProgressIndicator());
    } else {
      return RepaintBoundary(
        child: CustomPaint(
          painter: StarTrailsPainter(shader!, _time),
          child: widget.child,
        ),
      );
    }
  }
}

class StarTrailsPainter extends CustomPainter {
  final FragmentShader shader;
  final ValueNotifier<double> time;
  final Paint _paint = Paint();

  StarTrailsPainter(this.shader, this.time) : super(repaint: time);

  @override
  void paint(Canvas canvas, Size size) {
    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, (time.value * 0.3) + 10);

    _paint.shader = shader;
    canvas.drawRect(Offset.zero & size, _paint);
  }

  @override
  bool shouldRepaint(covariant StarTrailsPainter oldDelegate) =>
      oldDelegate.shader != shader || oldDelegate.time != time;
}
