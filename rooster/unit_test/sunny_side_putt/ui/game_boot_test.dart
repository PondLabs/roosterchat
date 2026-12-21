// The game view boots on the stub hole without network, plays a stroke
// through the real pipeline, interpolates, quiets when a menu stands over
// it, and tells the world while the camera sweeps in.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rooster/client/components/sunny_side_putt/core/rules.dart';
import 'package:flame/game.dart';
import 'package:rooster/client/components/sunny_side_putt/core/vec.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_match.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/sunny_side_putt_game.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_world3d.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/stub_courses.dart';

void main() {
  testWidgets('the view boots a solo stub match and the egg is on the tee',
      (tester) async {
    final match = PuttMatch.solo(localPlayerName: 'Tester');
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 120));

    expect(match.phase, PuttPhase.holePlay);
    expect(match.myBall, isNotNull);
    expect(match.myBall!.asleep, isTrue);
    // The engine laid the egg on the stub hole's tee.
    expect(match.myBall!.position.distanceTo(match.hole!.tee), lessThan(0.001));
  });

  testWidgets('a stroke rolls the egg through the fixed-step harness',
      (tester) async {
    final match = PuttMatch.solo(localPlayerName: 'Tester');
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 120));
    final before = Vec2(match.myBall!.position.x, match.myBall!.position.y);

    // The seam the aim layer calls on release.
    expect(match.submitShot(0, 0.7), isTrue);
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 1000 ~/ 60));
    }
    final after = match.myBall!.position;
    expect(after.distanceTo(before), greaterThan(0.5));
    // And the stroke landed in the HUD's numbers.
    expect(match.myStrokesThisHole, 1);
  });

  testWidgets('a resize onto a new hole fits the camera without throwing',
      (tester) async {
    // The GL surface is what puts the loading card up (the headless runner
    // builds the hole in one go), so the surface is asked for here and
    // fails over to the headless ticker, as on a machine without GL.
    PuttThreeSurface.debugGpuSupported = true;
    addTearDown(() => PuttThreeSurface.debugGpuSupported = null);
    final course = stubCourse(id: 'stub-course', holeCount: 3);
    final match = PuttMatch(
      config: PuttConfig(
        mode: GameMode.casual,
        courses: [course],
        catalog: {'stub-course': course},
        seed: 31337,
      ),
    );
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 50));
    // The hole arrives and the surface resizes in the same frame: the game
    // fits the camera from its own layout, and the card's notifier is set
    // after that build, never during it (its builder would be marked dirty
    // mid-build and the frame would throw).
    match.boot();
    await tester.binding.setSurfaceSize(const Size(900, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(match.hole, isNotNull);
  });

  testWidgets('a resize with the scoreboard up tells the HUD after the layout',
      (tester) async {
    final course = stubCourse(id: 'stub-course', holeCount: 3);
    final match = PuttMatch(
      config: PuttConfig(
        mode: GameMode.casual,
        courses: [course],
        catalog: {'stub-course': course},
        scoreboardSeconds: 10,
        seed: 31337,
      ),
    )..boot();
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 50));
    // The hole's clock runs out.
    for (var i = 0; i < 100000 && match.phase == PuttPhase.holePlay; i++) {
      match.engine.tickForward();
    }
    await tester.pump(const Duration(milliseconds: 50));
    expect(match.phase, PuttPhase.holeScoreboard);
    expect(tester.takeException(), isNull);
    // Flame updates the game by 0 from inside the resize's layout, where
    // no widget may be marked dirty.
    await tester.binding.setSurfaceSize(const Size(900, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(match.phase, PuttPhase.holeScoreboard);
  });

  testWidgets('a paused match does not tick', (tester) async {
    final match = PuttMatch.solo();
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 50));
    match.paused = true;
    final before = match.secondsRemaining;
    await tester.pump(const Duration(seconds: 1));
    expect(match.secondsRemaining, before,
        reason: 'the settings menu freezes the hole clock');
  });

  testWidgets('a drag on the green closes scores and aims in one gesture',
      (tester) async {
    final match = PuttMatch.solo();
    late SunnySidePuttGame game;
    await tester.pumpWidget(MaterialApp(
        home:
            SunnySidePuttView(match: match, onGame: (value) => game = value)));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('putt-react')), findsNothing);
    await tester.tap(find.byKey(const Key('putt-score-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('putt-scorecard')), findsOneWidget);
    expect(game.aim.isActive, isFalse);
    final drag = await tester.startGesture(const Offset(485, 310));
    await drag.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(game.aim.isActive, isTrue);
    expect(find.byKey(const Key('putt-scorecard')), findsNothing);
    expect(find.byKey(const Key('putt-settings')), findsNothing);
    await drag.up();
    await tester.pump();
    expect(match.myStrokesThisHole, 1);
    expect(find.byKey(const Key('putt-settings')), findsOneWidget);
  });

  testWidgets('the gear opens the settings menu and Done closes it',
      (tester) async {
    final match = PuttMatch.solo();
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byKey(const Key('putt-settings')));
    await tester.pump();
    expect(match.paused, isTrue);
    expect(find.text('Game settings'), findsOneWidget);
    expect(find.byKey(const Key('putt-music-volume')), findsOneWidget);
    expect(find.byKey(const Key('putt-menu-leave')), findsOneWidget);

    await tester.tap(find.byKey(const Key('putt-menu-close')));
    await tester.pump();
    expect(match.paused, isFalse);
    expect(find.text('Game settings'), findsNothing);
  });

  testWidgets('with others on the green the menu does not pause the hole',
      (tester) async {
    final course = CourseDef(id: 'two', holes: [stubHole(id: 't0')]);
    final match = PuttMatch(
      config: PuttConfig(mode: GameMode.casual, courses: [course], seed: 5),
      seatedPlayerIds: const ['p2'],
    )..boot();
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byKey(const Key('putt-settings')));
    await tester.pump();
    expect(find.text('Game settings'), findsOneWidget);
    expect(match.paused, isFalse);
    final before = match.secondsRemaining;
    await tester.pump(const Duration(seconds: 1));
    expect(match.secondsRemaining, lessThan(before),
        reason: 'the hole clock runs on under the menu');
  });

  testWidgets('Esc opens the settings', (tester) async {
    final match = PuttMatch.solo();
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(match.paused, isTrue);
  });

  testWidgets('nine on the tee: the ninth watches from the fence',
      (tester) async {
    final course = CourseDef(id: 'full', holes: [stubHole(id: 'f0')]);
    final match = PuttMatch(
      config: PuttConfig(mode: GameMode.casual, courses: [course], seed: 21),
      localPlayerId: 'me',
      seatedPlayerIds: [for (var i = 0; i < 8; i++) 'p$i'],
    )..boot();
    await tester.pumpWidget(MaterialApp(home: SunnySidePuttView(match: match)));
    await tester.pump(const Duration(milliseconds: 80));
    expect(match.isSpectator, isTrue);
    expect(find.text("You're watching from the fence"), findsOneWidget);
  });

  testWidgets('the aim: a press away from the egg anchors the pull there',
      (tester) async {
    final match = PuttMatch.solo();
    final game = SunnySidePuttGame(match: match, onSfx: (_, __) {});
    await tester.pumpWidget(MaterialApp(home: GameWidget(game: game)));
    await tester.pump(const Duration(milliseconds: 50));

    // Pressed far from the egg: the aim begins at the egg, with no pull
    // yet - the drag is measured from where the press landed.
    final far = match.hole!.nest.position;
    game.beginAim(far);
    expect(game.aim.isActive, isTrue);
    expect(game.aim.origin, match.myBall!.position);
    expect(game.aim.dragLength, closeTo(0, 1e-9));
    // Released where it pressed: a tap, no stroke.
    game.endAim(far);
    expect(match.myStrokesThisHole, 0);

    // Pressed far again and dragged 3 units west: the shot fires east.
    game.beginAim(far);
    game.moveAim(far - const Vec2(3, 0));
    expect(game.aim.state!.angle, closeTo(0, 1e-9));
    expect(game.aim.dragLength, closeTo(3, 1e-9));
    game.endAim(far - const Vec2(3, 0));
    expect(match.myStrokesThisHole, 1);
  });

  testWidgets('the aim: starts near my settled egg, submits on release',
      (tester) async {
    final match = PuttMatch.solo();
    final game = SunnySidePuttGame(match: match, onSfx: (_, __) {});
    await tester.pumpWidget(MaterialApp(home: GameWidget(game: game)));
    await tester.pump(const Duration(milliseconds: 50));

    expect(game.aim.isActive, isFalse);

    // Near it, pulled 3 units west of the egg: the shot fires east on
    // release.
    final egg = match.myBall!.position;
    game.beginAim(egg);
    game.moveAim(egg - const Vec2(3, 0));
    expect(game.aim.isActive, isTrue);
    game.update(1 / 60); // one frame; the arrow's clock runs
    expect(game.aimLayer.holdSeconds, greaterThan(0));

    game.endAim(egg - const Vec2(3, 0));
    expect(game.aim.isActive, isFalse);
    expect(match.myStrokesThisHole, 1);
    expect(match.myBall!.asleep, isFalse, reason: 'the egg is rolling');
  });

  testWidgets('the aim is the band and the row, on every putt alike',
      (tester) async {
    final match = PuttMatch.solo();
    final game = SunnySidePuttGame(match: match, onSfx: (_, __) {});
    await tester.pumpWidget(MaterialApp(home: GameWidget(game: game)));
    await tester.pump(const Duration(milliseconds: 50));

    PuttWorldAim pull() {
      final egg = match.myBall!.position;
      game.beginAim(egg);
      game.moveAim(egg - const Vec2(3, 0));
      final aim = game.buildWorldFrame().aim!;
      game.cancelAim();
      return aim;
    }

    final first = pull();
    expect(first.tint, isNotNull, reason: 'the band in my colour');
    expect(first.dragLength, closeTo(3, 1e-6));
    expect(first.pullAngle, closeTo(0, 1e-9), reason: 'pulled west, aims east');

    // After a putt the next aim is drawn from the same things: nothing of
    // the roll just played comes along.
    final away = (match.myBall!.position - match.hole!.nest.position).angle;
    expect(match.submitShot(away, 0.25), isTrue);
    for (var i = 0; i < 900 && !match.myBall!.asleep; i++) {
      match.update(1 / 60);
      game.buildWorldFrame();
    }
    final second = pull();
    expect(second.power, first.power);
    expect(second.dragLength, first.dragLength);
    expect(second.tint, first.tint);
  });

  testWidgets('the frame tells the world while the camera sweeps in',
      (tester) async {
    final match = PuttMatch.solo();
    final game = SunnySidePuttGame(match: match, onSfx: (_, __) {});
    await tester.pumpWidget(MaterialApp(home: GameWidget(game: game)));
    await tester.pump(const Duration(milliseconds: 50));

    // The hole has just opened: the host looks round at the camera.
    expect(game.director.opening, isTrue);
    expect(game.buildWorldFrame().opening, isTrue);
    for (var i = 0; i < 160; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(game.director.opening, isFalse);
    expect(game.buildWorldFrame().opening, isFalse,
        reason: 'the sweep is over: back to the egg in play');
  });

  testWidgets('a tap on the egg cancels, no stroke spent', (tester) async {
    final match = PuttMatch.solo();
    final game = SunnySidePuttGame(match: match, onSfx: (_, __) {});
    await tester.pumpWidget(MaterialApp(home: GameWidget(game: game)));
    await tester.pump(const Duration(milliseconds: 50));

    final egg = match.myBall!.position;
    game.beginAim(egg);
    game.moveAim(egg); // no pull at all
    game.endAim(egg);
    expect(match.myStrokesThisHole, 0);
  });
}
