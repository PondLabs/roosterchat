import 'dart:async';

import 'package:rooster/utils/notifying_list.dart';
import 'package:flutter/widgets.dart';
import 'package:implicitly_animated_list/implicitly_animated_list.dart';

class NotifyingListBuilder<T> extends StatefulWidget {
  const NotifyingListBuilder(
      {required this.list,
      this.builder,
      required this.itemBuilder,
      this.shrinkWrap = false,
      this.implicitlyAnimated = true,
      this.sortFunction,
      this.physics,
      super.key});

  final INotifyingList<T> list;
  final Widget Function(BuildContext context,
      {required List<T> list, required Widget child})? builder;
  final Widget Function(BuildContext context, T value) itemBuilder;
  final bool shrinkWrap;
  final bool implicitlyAnimated;
  final ScrollPhysics? physics;
  final int Function(T, T)? sortFunction;

  @override
  State<NotifyingListBuilder<T>> createState() =>
      _NotifyingListBuilderState<T>();
}

class _NotifyingListBuilderState<T> extends State<NotifyingListBuilder<T>> {
  static const int _maxAnimatedDiffLength = 30;
  late List<StreamSubscription> subs;
  late List<T> items;
  bool _updateScheduled = false;

  @override
  void initState() {
    subs = [
      widget.list.onListUpdated.listen(onListUpdated),
    ];

    items = _snapshotList();

    super.initState();
  }

  List<T> _snapshotList() {
    if (widget.sortFunction != null) {
      final copy = widget.list.toList();
      copy.sort(widget.sortFunction);
      return copy;
    }
    return widget.list;
  }

  @override
  void dispose() {
    for (var sub in subs) sub.cancel();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // ImplicitlyAnimatedList runs O(N*M) Wagner-Fischer DP synchronously on
    // the UI thread, which stalls large room/DM lists. Fall back to plain
    // ListView.builder past _maxAnimatedDiffLength.
    final useAnimated =
        widget.implicitlyAnimated && items.length <= _maxAnimatedDiffLength;
    var result = useAnimated
        ? ImplicitlyAnimatedList(
            shrinkWrap: widget.shrinkWrap,
            itemData: items,
            physics: widget.physics,
            padding: EdgeInsets.zero,
            initialAnimation: false,
            itemBuilder: widget.itemBuilder)
        : ListView.builder(
            shrinkWrap: widget.shrinkWrap,
            itemCount: items.length,
            physics: widget.physics,
            padding: EdgeInsets.zero,
            itemBuilder: (context, index) {
              var item = items[index];

              return widget.itemBuilder(context, item);
            },
          );

    if (widget.builder != null) {
      return widget.builder!(context, list: items, child: result);
    }

    return result;
  }

  void onListUpdated(event) {
    if (_updateScheduled) return;
    _updateScheduled = true;
    scheduleMicrotask(() {
      _updateScheduled = false;
      if (!mounted) return;
      setState(() {
        items = _snapshotList();
      });
    });
  }
}
