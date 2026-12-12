import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Rect;
import 'package:flutter_test/flutter_test.dart';
import 'package:rooster/client/components/sunny_side_putt/core/hole.dart';
import 'package:rooster/client/components/sunny_side_putt/core/physics.dart';
import 'package:rooster/client/components/sunny_side_putt/core/powerups.dart';
import 'package:rooster/client/components/sunny_side_putt/core/rules.dart';
import 'package:rooster/client/components/sunny_side_putt/core/vec.dart';
import 'package:rooster/client/components/sunny_side_putt/courses/sunny_side_putt_courses.dart';
import 'package:rooster/config/preferences/preference.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_guide.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_hud.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_match.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_records.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/fixtures.dart';

PuttConfig _config(List<HoleDef> holes) => PuttConfig(
    mode: GameMode.casual,
    courses: [CourseDef(id: 'course', holes: holes)],
    seed: 4242);

HoleDef _green(String id) => HoleDef(
      id: id,
      par: 2,
      tee: const Vec2(2, 5),
      nest: const Nest(Vec2(12, 5), 0.8),
      bounds: Rect(Vec2.zero, Vec2(16, 10)),
      feather: const Vec2(6, 5),
    );

PhysicsWorld _preview(HoleDef hole) =>
    PhysicsWorld(hole: hole, config: testPhysics, playerIds: ['a', 'b']);

void main() {
  test('personal records persist across matches and demo play stays separate',
      () async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    Preference.preferences = await SharedPreferences.getInstance();
    addTearDown(() => Preference.preferences = null);
    PuttRecords()
      ..finish('coop_1', 3, feather: true)
      ..finish('coop_1', 2, feather: false);
    PuttRecords.inMemory()
      ..finish('coop_1', 1, feather: false)
      ..finish('coop_2', 1, feather: true);
    final next = PuttRecords();
    expect(next.best('coop_1'), 2);
    expect(next.feather('coop_1'), isTrue);
    expect(next.best('coop_2'), isNull);
    expect(next.count(['coop_1', 'coop_2']), 1);
  });

  testWidgets('the meter clears the inventory on portrait and landscape phones',
      (tester) async {
    final course = sunnySidePuttCourses.first;
    final match = PuttMatch(
        config: _config([for (final entry in course.holes) entry.hole]))
      ..boot();
    addTearDown(match.dispose);
    match.localPlayer!.inventory.add('hawk_eye');
    final power = ValueNotifier<double?>(0.72);
    addTearDown(power.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    for (final size in const [
      Size(320, 650),
      Size(390, 780),
      Size(640, 320),
      Size(844, 390)
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: PuttHud(
                  match: match,
                  power: power,
                  onOpenMenu: () {},
                  onToggleCamera: () {}))));
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull, reason: '$size');
      expect(find.text('72%'), findsOneWidget);
      final gauge = tester.getRect(find.byType(PuttPowerMeter));
      expect(gauge.height, lessThanOrEqualTo(34), reason: '$size');
      expect(gauge.bottom, greaterThan(size.height - 12));
      expect(find.byType(PuttInventory), findsNothing);
      expect(find.byType(PuttHoleBar), findsNothing);
      expect(find.byType(PuttRoundButton), findsNothing);
      power.value = null;
      await tester.pump();
      expect(find.byType(PuttInventory), findsOneWidget);
      expect(find.byType(PuttPowerMeter), findsNothing);
      expect(find.byType(PuttHoleBar), findsOneWidget);
      expect(
          tester
              .getRect(find.byKey(const Key('putt-score-toggle')))
              .overlaps(tester.getRect(find.byKey(const Key('putt-camera')))),
          isFalse);
      power.value = 0.72;
    }
  });

  test('every golden feather is reachable from the tee and has a unique record',
      () {
    final ids = <String>{};
    for (final course in sunnySidePuttCourses) {
      for (final entry in course.holes) {
        final hole = entry.hole;
        expect(ids.add(hole.id), isTrue, reason: hole.id);
        final engine = PuttEngine(_config([hole]))
          ..join('a')
          ..start();
        expect(engine.submitShot('a', (hole.feather! - hole.tee).angle, 0.7),
            isTrue);
        engine.advanceSeconds(1.5);
        expect(engine.hasFeather('a'), isTrue, reason: hole.id);
        expect(engine.drainEvents().whereType<FeatherPicked>(), hasLength(1),
            reason: hole.id);
      }
    }
    expect(ids, hasLength(30));
  });

  test('pickup is personal, survives host handoff and resets on the next hole',
      () {
    final config = _config([_green('one'), _green('two')]);
    final engine = PuttEngine(config)
      ..join('a')
      ..join('b')
      ..start();
    engine.submitShot('a', 0, 0.6);
    engine.advanceSeconds(0.6);
    final restored = PuttEngine(config)
      ..restoreFrom(
          jsonDecode(jsonEncode(engine.toJson())) as Map<String, dynamic>);
    expect(restored.hasFeather('a'), isTrue);
    expect(restored.hasFeather('b'), isFalse);
    restored.submitShot('b', 0, 0.5);
    restored.advanceSeconds(1);
    expect(restored.hasFeather('b'), isTrue);
    expect(
        restored.drainEvents().whereType<FeatherPicked>().single.playerId, 'b');
    restored.advanceSeconds(120);
    expect(restored.advance(), isTrue);
    expect(restored.currentHole!.id, 'two');
    expect(restored.hasFeather('a') || restored.hasFeather('b'), isFalse);
  });

  test(
      'only a confirmed finish saves a feather and a later detour keeps the best',
      () {
    final hole = _green('home');
    for (final guest in [false, true]) {
      final match = PuttMatch(
          config: _config([hole]),
          records: PuttRecords.inMemory(),
          remoteMove: guest ? (_) {} : null)
        ..boot();
      final (angle, power) = puttFor(hole, hole.tee);
      match.submitShot(angle, power);
      for (var i = 0; i < 100 && !match.hasFeather; i++) {
        match.update(1 / 60);
      }
      expect(match.hasFeather, isTrue);
      expect(match.records.feather(hole.id), isFalse);
      for (var i = 0; i < 300 && !match.myBall!.holed; i++) {
        match.update(1 / 60);
      }
      expect(match.myBall!.holed, isTrue);
      expect(match.records.feather(hole.id), !guest);
      if (guest) match.recordFinish();
      expect(match.records.feather(hole.id), isTrue);
      match.records.finish(hole.id, 3, feather: false);
      expect(match.records.best(hole.id), 1);
      expect(match.records.count([hole.id, 'other']), 1);
      match.dispose();
    }
  });

  test('shot preview follows a rebound without advancing the live world', () {
    final live = _preview(boxHole());
    final before = jsonEncode(live.toJson());
    final trace = PuttGuide.trace(live, 'a', -math.pi / 2, 0.75, null)!;
    final bank = trace.points.singleWhere((p) => p.mark == PuttGuideMark.bank);
    expect(bank.at.y, closeTo(testPhysics.ballRadius, 0.02));
    expect(trace.points.last.at.y, greaterThan(bank.at.y));
    expect(trace.reach, closeTo(5 - testPhysics.ballRadius, 0.02));
    expect(trace.points.length, lessThanOrEqualTo(PuttGuide.maxPoints));
    expect(jsonEncode(live.toJson()), before);
    expect(live.pendingEventCount, 0);
    expect(PuttGuide.trace(live, 'a', 0, 0, null), isNull);
  });

  test('water ends the preview, Chicken Hop flies over it', () {
    final live = _preview(boxHole(water: const [WaterCircle(Vec2(5, 5), 1)]));
    final wet = PuttGuide.trace(live, 'a', 0, 0.6, null)!;
    expect(wet.points.last.mark, PuttGuideMark.hazard);
    expect(wet.points.last.at.x, closeTo(4, 0.2));
    final hop = NextShotModifiers(hop: true);
    final dry = PuttGuide.trace(live, 'a', 0, 0.6, hop)!;
    expect(dry.points.any((p) => (p.air ?? 0) > 0), isTrue);
    expect(dry.points.last.at.x, greaterThan(6));
    expect(hop.hop, isTrue);
  });

  test('a portal never draws a false path across the gap', () {
    final live = _preview(
        boxHole(portals: const [PortalPair('p', Vec2(5, 5), Vec2(13, 5))]));
    final guide = PuttGuide.trace(live, 'a', 0, 0.75, null)!;
    expect(guide.points, isNotEmpty);
    expect(guide.points.every((p) => p.at.x < 5), isTrue);
    expect(guide.reach, lessThan(3));
  });
}
