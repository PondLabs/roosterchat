import 'package:flutter/material.dart';

class NotificationBadge extends StatelessWidget {
  const NotificationBadge(this.count,
      {super.key, this.size = 16, this.maxCount = 9});
  final double size;
  final int count;
  final int maxCount;

  @override
  Widget build(BuildContext context) {
    final label = count > maxCount ? "$maxCount+" : count.toString();
    return SizedBox(
        width: label.length > 2 ? size * 1.5 : size,
        height: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size / 2),
              color: Colors.red.shade600),
          child: Center(
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(
                  fontWeight: FontWeight.bold,
                  fontSize: 10,
                  color: Colors.white,
                  shadows: [const BoxShadow(blurRadius: 2)]),
            ),
          ),
        ));
  }
}
