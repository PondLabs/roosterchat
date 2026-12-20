import 'dart:ui';

import 'package:rooster/debug/log.dart';
import 'package:rooster/ui/atoms/scaled_safe_area.dart';
import 'package:rooster/ui/molecules/show_on_hover.dart';
import 'package:rooster/ui/organisms/overlay_windows/overlay_window_manager.dart';
import 'package:rooster/utils/scaled_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:tiamat/tiamat.dart' as tiamat;

class OverlayWindowWidget extends StatefulWidget {
  const OverlayWindowWidget({required this.window, this.onClose, super.key});
  final OverlayWindow window;
  final Function()? onClose;

  @override
  State<OverlayWindowWidget> createState() => _OverlayWindowState();
}

class _OverlayWindowState extends State<OverlayWindowWidget>
    with SingleTickerProviderStateMixin {
  double borderSize = 10.0;

  Rect rect = Rect.fromLTWH(50, 50, 300, 200);

  Offset _positionedOffset = Offset(0, 0);

  Offset offset = Offset(0, 0);

  Offset get targetOffset {
    if (fullScreen) {
      return Offset(0, 0);
    }

    final padding = MediaQuery.of(context).padding;
    var size = MediaQuery.of(context).scale().size;

    var margin = 50.0;
    var max = Offset(size.width - padding.right - margin,
        size.height - padding.bottom - margin);

    _positionedOffset = Offset(
        _positionedOffset.dx.clamp(-targetSize.width + margin, max.dx),
        _positionedOffset.dy.clamp(-targetSize.height + margin, max.dy));

    return _positionedOffset;
  }

  Size get targetSize {
    if (fullScreen) {
      final padding = MediaQuery.of(context).padding;
      var size = MediaQuery.of(context).scale().size;

      return Size(size.width - padding.left - padding.right,
          size.height - padding.top - padding.bottom);
    }

    return Size(300, 200);
  }

  late Size _currentSize;
  bool fullScreen = true;
  late final Ticker _ticker;

  @override
  void initState() {
    _ticker = createTicker(onTick);
    _ticker.start();

    FlutterView view = WidgetsBinding.instance.platformDispatcher.views.first;
    Size size = view.physicalSize;
    _currentSize = size;

    super.initState();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _ensureTicking() {
    if (!_ticker.isActive) {
      _ticker.start();
    }
  }

  void onTick(Duration elapsed) {
    final targetOff = targetOffset;
    final targetSz = targetSize;
    if (_currentSize == targetSz && offset == targetOff) {
      _ticker.stop();
      return;
    }

    double delta = (elapsed.inMilliseconds.toDouble() / 1000.0).clamp(0, 1);

    var moveSpeed = delta * 0.5;
    var sizeSpeed = delta * 0.5;
    var x = lerpDouble(offset.dx, targetOff.dx, moveSpeed)!;
    var y = lerpDouble(offset.dy, targetOff.dy, moveSpeed)!;

    var sizeX = lerpDouble(_currentSize.width, targetSz.width, sizeSpeed);
    var sizeY = lerpDouble(_currentSize.height, targetSz.height, sizeSpeed);

    var newOffset = Offset(x, y);
    var newSize = Size(sizeX!, sizeY!);

    var offsetDiff = (newOffset - targetOff).distance;
    if (offsetDiff < 1) {
      newOffset = targetOff;
    }

    var sizeDiff = (newSize.width - targetSz.width).abs() +
        (newSize.height - targetSz.height).abs();
    if (sizeDiff < 1) {
      newSize = targetSz;
    }

    if (newSize != _currentSize || newOffset != offset) {
      setState(() {
        offset = newOffset;
        _currentSize = newSize;
      });
    }

    if (newSize == targetSz && newOffset == targetOff) {
      _ticker.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureTicking();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: fullScreen == false,
      onPopInvokedWithResult: (didPop, result) {
        Log.i("Pop invoked from overlay window!");
        setState(() {
          fullScreen = false;
        });
        _ensureTicking();
      },
      child: Positioned(
        left: offset.dx,
        top: offset.dy,
        child: Stack(
          children: [
            Container(
              decoration: BoxDecoration(
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withAlpha(120),
                      offset: Offset(3, 3),
                      blurRadius: 10)
                ],
                borderRadius: BorderRadius.circular(8),
                color: ColorScheme.of(context).surfaceContainer,
              ),
              child: buildWithWindowSize(
                Column(
                  children: [
                    Padding(
                      padding: EdgeInsetsGeometry.fromLTRB(3, 3, 3, 3),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: tiamat.Text.labelLow(
                              widget.window.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Row(
                            children: [
                              if (fullScreen ||
                                  ShowOnHover.useTouchControls == false)
                                SizedBox(
                                    height: 30,
                                    width: 30,
                                    child: tiamat.IconButton(
                                      icon: fullScreen
                                          ? Icons.minimize
                                          : Icons.fullscreen,
                                      onPressed: () {
                                        setState(() {
                                          fullScreen = !fullScreen;
                                        });
                                      },
                                    )),
                              SizedBox(
                                  height: 30,
                                  width: 30,
                                  child: tiamat.IconButton(
                                    icon: Icons.close,
                                    onPressed: widget.onClose,
                                  )),
                            ],
                          )
                        ],
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsetsGeometry.fromLTRB(8, 0, 8, 8),
                        child: ClipRRect(
                          borderRadius: BorderRadiusGeometry.circular(8),
                          child: Stack(
                            children: [
                              Container(
                                  color: ColorScheme.of(context)
                                      .surfaceContainerLowest,
                                  child: widget.window.widget),
                              if (!fullScreen)
                                ShowOnHover(
                                    background: Container(
                                      color: Colors.transparent,
                                      child: SizedBox(
                                        width: double.infinity,
                                        height: double.infinity,
                                      ),
                                    ),
                                    child: Container(
                                      color: ColorScheme.of(context)
                                          .surfaceContainerLow
                                          .withAlpha(150),
                                      child: Stack(
                                        children: [
                                          Center(
                                              child: SizedBox(
                                                  width: 50,
                                                  height: 50,
                                                  child: tiamat.IconButton(
                                                    icon: Icons.fullscreen,
                                                    size: 25,
                                                    onPressed: () {
                                                      setState(() {
                                                        fullScreen = true;
                                                      });
                                                    },
                                                    iconColor:
                                                        ColorScheme.of(context)
                                                            .onSurface,
                                                  ))),
                                        ],
                                      ),
                                    )),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!fullScreen)
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanUpdate: (details) {
                  if (fullScreen) return;

                  Log.i("Pan update: $details");

                  setState(() {
                    _positionedOffset = _positionedOffset + details.delta;
                  });
                },
                child: buildWithWindowSize(
                    Opacity(opacity: 0, child: Placeholder())),
              )
          ],
        ),
      ),
    );
  }

  Widget buildWithWindowSize(Widget child) {
    return ScaledSafeArea(
        top: fullScreen,
        bottom: fullScreen,
        left: fullScreen,
        right: fullScreen,
        child: SizedBox(
            width: _currentSize.width,
            height: _currentSize.height,
            child: child));
  }
}
