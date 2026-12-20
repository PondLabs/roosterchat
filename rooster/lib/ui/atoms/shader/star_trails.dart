import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class StarTrailsBackground extends StatefulWidget {
  const StarTrailsBackground({super.key, this.child});
  final Widget? child;

  @override
  State<StarTrailsBackground> createState() => _StarTrailsBackgroundState();
}

class _StarTrailsBackgroundState extends State<StarTrailsBackground>
    with SingleTickerProviderStateMixin {
  static bool loadingShader = false;
  static FragmentShader? shader;
  final ValueNotifier<double> _time = ValueNotifier<double>(0);
  late final Ticker _ticker;
  Duration? _lastElapsed;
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

    // Drive the shader via vsync Ticker + CustomPaint(repaint: _time) instead
    // of Timer.periodic(16ms) + setState(), avoiding rebuilding widget.child
    // 60 times/second.
    _ticker = createTicker(_onTick)..start();
  }

  void _onTick(Duration elapsed) {
    final prev = _lastElapsed;
    _lastElapsed = elapsed;
    if (prev != null) {
      final diffMs = (elapsed - prev).inMilliseconds;
      if (diffMs > 34) {
        _slowFrames += 1;
        if (_slowFrames > 10) {
          print("Disabling splash animation due to poor performance");
          _ticker.stop();
          return;
        }
      }
    }
    _time.value = elapsed.inMicroseconds / 1000000.0 * 0.3;
  }

  @override
  void dispose() {
    _ticker.dispose();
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
