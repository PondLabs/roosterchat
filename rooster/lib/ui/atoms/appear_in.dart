import 'package:flutter/material.dart';

/// Something that just arrived comes into place: it fades in from [offset]
/// and [scale], with a slight overshoot, as in the demo video. A new chat
/// message rises, someone joining a call pops into the grid and slides into
/// the voice channel's list. With [play] false it is simply there; nothing
/// moves with the system's reduced motion on.
///
/// Give it a key of what it shows (the event, the person), so that something
/// new taking another's place in a list gets a state of its own.
class AppearIn extends StatefulWidget {
  const AppearIn({
    required this.play,
    required this.child,
    this.offset = Offset.zero,
    this.scale = 1,
    super.key,
  });

  final bool play;
  final Widget child;

  /// Where it comes from, in pixels, and how small.
  final Offset offset;
  final double scale;

  @override
  State<AppearIn> createState() => _AppearInState();
}

class _AppearInState extends State<AppearIn>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _opacity;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    if (widget.play) {
      final controller = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 450),
      );
      _controller = controller;
      _opacity = CurvedAnimation(
        parent: controller,
        curve: const Interval(0.0, 0.625, curve: Curves.easeOut),
      );
      controller.addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _completed = true);
        }
      });
      controller.forward();
    } else {
      _completed = true;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (_completed ||
        controller == null ||
        controller.isCompleted ||
        MediaQuery.disableAnimationsOf(context)) {
      return widget.child;
    }
    return FadeTransition(
      opacity: _opacity!,
      child: AnimatedBuilder(
        animation: controller,
        child: widget.child,
        builder: (context, child) {
          final k = Curves.easeOutBack.transform(controller.value);
          Widget result = child!;
          if (widget.scale != 1) {
            result = Transform.scale(
              scale: widget.scale + (1 - widget.scale) * k,
              child: result,
            );
          }
          if (widget.offset != Offset.zero) {
            result = Transform.translate(
              offset: widget.offset * (1 - k),
              child: result,
            );
          }
          return result;
        },
      ),
    );
  }
}

/// Tells which of the things a view lists are new since its last build, so
/// only those play an [AppearIn]. The first build plays nothing: what was
/// already there when the view opened does not arrive. Something that goes
/// and comes back arrives again.
class Arrivals {
  Set<String>? _seen;

  /// Call once per build with everything listed; then [isNew] says which.
  void update(Iterable<String> ids) {
    final now = ids.toSet();
    _arrived = _seen == null ? const {} : now.difference(_seen!);
    _seen = now;
  }

  Set<String> _arrived = const {};

  bool isNew(String id) => _arrived.contains(id);
}
