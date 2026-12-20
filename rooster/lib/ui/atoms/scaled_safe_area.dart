import 'package:rooster/utils/scaled_app.dart';
import 'package:flutter/material.dart';
import 'dart:math' as math;

class ScaledSafeArea extends SafeArea {
  const ScaledSafeArea({
    super.key,
    required super.child,
    super.bottom,
    super.top,
    super.left,
    super.right,
  });

  @override
  Widget build(BuildContext context) {
    assert(debugCheckHasMediaQuery(context));
    // Read only viewPaddingOf so keyboard viewInsets animations do not rebuild
    // every pane wrapped in ScaledSafeArea on every frame.
    final scale = ScaledWidgetsFlutterBinding.currentScale;
    final EdgeInsets padding = MediaQuery.viewPaddingOf(context) / scale;

    final resolved = EdgeInsets.only(
      left: math.max(left ? padding.left : 0.0, minimum.left),
      top: math.max(top ? padding.top : 0.0, minimum.top),
      right: math.max(right ? padding.right : 0.0, minimum.right),
      bottom: math.max(bottom ? padding.bottom : 0.0, minimum.bottom),
    );

    final hasRemovedPadding = (left && padding.left != 0) ||
        (top && padding.top != 0) ||
        (right && padding.right != 0) ||
        (bottom && padding.bottom != 0);

    return Padding(
      padding: resolved,
      child: hasRemovedPadding
          ? MediaQuery.removePadding(
              context: context,
              removeLeft: left,
              removeTop: top,
              removeRight: right,
              removeBottom: bottom,
              child: child,
            )
          : child,
    );
  }
}
