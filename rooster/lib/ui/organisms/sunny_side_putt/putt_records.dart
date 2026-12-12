// Personal goals for the local device, independent of match rankings.
import 'dart:async';

import 'package:rooster/config/preferences/preference.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PuttRecords {
  PuttRecords() : _storage = Preference.preferences;
  PuttRecords.inMemory() : _storage = null;

  final SharedPreferences? _storage;
  final Map<String, int> _best = {};
  final Set<String> _feathers = {};

  int? best(String hole) => _best[hole] ?? _storage?.getInt('putt_best_$hole');

  bool feather(String hole) =>
      _feathers.contains(hole) ||
      _storage?.getBool('putt_feather_$hole') == true;

  int count(Iterable<String> holes) => holes.where(feather).length;

  /// A collected feather only reaches the album once the egg is home.
  /// A detour for one never replaces a better score from an earlier run.
  void finish(String hole, int strokes, {required bool feather}) {
    final previous = best(hole);
    if (previous == null || strokes < previous) {
      _best[hole] = strokes;
      unawaited(_storage?.setInt('putt_best_$hole', strokes));
    }
    if (feather && !this.feather(hole)) {
      _feathers.add(hole);
      unawaited(_storage?.setBool('putt_feather_$hole', true));
    }
  }
}
