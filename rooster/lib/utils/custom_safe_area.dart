import 'dart:async';

import 'package:rooster/main.dart';
import 'package:rooster/utils/event_bus.dart';
import 'package:flutter/material.dart';

class CustomSafeArea extends StatefulWidget {
  const CustomSafeArea({required this.child, super.key});
  final Widget child;

  @override
  State<CustomSafeArea> createState() => _CustomSafeAreaState();
}

class _CustomSafeAreaState extends State<CustomSafeArea> {
  bool isTextFieldFocused = false;
  StreamSubscription<bool>? _focusSubscription;

  @override
  void initState() {
    super.initState();
    _focusSubscription =
        EventBus.onTextFieldFocused.stream.listen(onTextFieldFocused);
  }

  @override
  void dispose() {
    _focusSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (preferences.customOnscreenKeyboardViewOffset.value == 0) {
      return widget.child;
    }

    var query = MediaQuery.of(context);

    return MediaQuery(
        data: query.copyWith(
            viewPadding: EdgeInsets.fromLTRB(
                0,
                0,
                0,
                isTextFieldFocused
                    ? preferences.customOnscreenKeyboardViewOffset.value
                    : 0)),
        child: widget.child);
  }

  void onTextFieldFocused(bool event) {
    // Focus events arrive over a stream and can land after this widget is
    // gone (page torn down while a field still had focus).
    if (!mounted) return;
    if (preferences.customOnscreenKeyboardViewOffset.value == 0) {
      isTextFieldFocused = event;
      return;
    }
    if (event != isTextFieldFocused) {
      setState(() {
        isTextFieldFocused = event;
      });
    }
  }
}
