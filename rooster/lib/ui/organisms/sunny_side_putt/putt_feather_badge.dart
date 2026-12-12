import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'putt_art.dart';

/// Shared between the course picker and the in-game score strip.
class PuttFeatherBadge extends StatelessWidget {
  const PuttFeatherBadge(
      {super.key,
      required this.count,
      required this.total,
      this.carrying = false});

  final int count;
  final int total;
  final bool carrying;

  @override
  Widget build(BuildContext context) {
    final lit = carrying || count == total;
    return Semantics(
      label: labelPuttFeatherCount(count, total),
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
            color: lit ? const Color(0xFFFFD461) : PuttPalette.ink,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0x55FFDF8E))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(3, 2, 7, 2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const CustomPaint(
                size: Size.square(18), painter: _FeatherPainter()),
            const SizedBox(width: 2),
            Text('$count/$total',
                style: TextStyle(
                    fontFamily: 'Sora',
                    fontSize: 11,
                    height: 1,
                    fontWeight: FontWeight.w800,
                    color: lit ? PuttPalette.ink : PuttPalette.cream)),
          ]),
        ),
      ),
    );
  }
}

class _FeatherPainter extends CustomPainter {
  const _FeatherPainter();
  @override
  void paint(Canvas canvas, Size size) =>
      paintPuttFeather(canvas, Offset.zero & size);

  @override
  bool shouldRepaint(_FeatherPainter oldDelegate) => false;
}

String labelPuttFeatherCount(int count, int total) =>
    Intl.message("$count of $total golden feathers",
        name: "labelPuttFeatherCount",
        args: [count, total],
        desc: "Number of golden feathers collected in a course");

String labelPuttFeatherGoal() =>
    Intl.message("Pick up a golden feather and finish the hole to keep it.",
        name: "labelPuttFeatherGoal", desc: "Optional challenge on each hole");
