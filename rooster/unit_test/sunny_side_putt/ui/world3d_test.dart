// The 3D world's own checks, math-side like the painted projection's were:
// the scene graph built from a hole definition (counts, parents, material
// colours), the egg's roll direction following its velocity's sign, the
// camera holding the target centred under yaw changes, the hop lifting and
// settling, the aim's pixel ray landing back on the world it came from,
// and a clean disposal - every object, geometry, material and owned
// texture dead, no renderer leaks. All of this runs with no GPU: the
// world is pure Dart up to the surface widget.
library;

import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show clampDouble;
import 'package:flutter_test/flutter_test.dart';
import 'package:three_js_core/three_js_core.dart' as tjs;
import 'package:three_js_math/three_js_math.dart' as tjs;

import 'package:rooster/client/components/sunny_side_putt/core/hole.dart';
import 'package:rooster/client/components/sunny_side_putt/core/vec.dart';
import 'package:rooster/client/components/sunny_side_putt/courses/sunny_side_putt_courses.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_art.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_guide.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_world3d.dart';

/// A hole carrying every element kind the world builds, all inside a
/// modest green.
HoleDef fullDressingHole() {
  return HoleDef(
    id: 'dressing',
    par: 3,
    tee: const Vec2(3, 13),
    nest: Nest(const Vec2(37, 13), 0.9),
    bounds: Rect(Vec2.zero, Vec2(40, 26)),
    walls: [
      // The border, plus a straight hedge crossing the middle.
      WallSegment(Vec2.zero, Vec2(40, 0)),
      WallSegment(Vec2(40, 0), Vec2(40, 26)),
      WallSegment(Vec2(40, 26), Vec2(0, 26)),
      WallSegment(Vec2(0, 26), Vec2.zero),
      WallSegment(Vec2(16, 8), Vec2(24, 8)),
      // A bumper line on the south lane.
      WallSegment.bumper(Vec2(18, 20), Vec2(24, 20)),
    ],
    arcs: [
      // A hedged hook around the tee.
      WallArc.custom(
        const Vec2(10, 9),
        4,
        startAngle: 0,
        sweep: math.pi / 2,
      ),
      // A standing rock ring (full circle).
      WallArc.custom(
        const Vec2(30, 10),
        2.5,
        startAngle: 0,
        sweep: 2 * math.pi,
      ),
      // A bumper arc out east.
      WallArc.custom(
        const Vec2(30, 20),
        2,
        startAngle: math.pi * 0.9,
        sweep: math.pi * 0.6,
        bumper: true,
      ),
    ],
    obstacles: [
      // The hen: two stops, so she walks.
      MovingObstacle(
        id: 'hen-1',
        radius: 1.1,
        stops: [
          ObstacleStop(const Vec2(20, 14), dwellSeconds: 1),
          ObstacleStop(const Vec2(26, 14),
              dwellSeconds: 1, travelSecondsToNext: 2),
        ],
      ),
    ],
    water: [
      WaterCircle(const Vec2(12, 20), 1.8),
      WaterRect(Rect(Vec2(4, 2), Vec2(9, 5))),
      WaterPolygon([const Vec2(33, 3), const Vec2(38, 3), const Vec2(38, 7)]),
    ],
    boosts: [
      BoostStrip(const Vec2(34, 16), const Vec2(38, 16)),
    ],
    portals: [
      PortalPair('tunnel', const Vec2(14, 4), const Vec2(28, 23), radius: 0.9),
    ],
    wells: [
      const GravityWell(Vec2(35, 13), radius: 3.2, strength: 12),
    ],
    boxes: [
      QuestionBox('carton-1', const Vec2(9, 16)),
    ],
    decorations: const [
      Decoration('hay_bale', Vec2(6, 23), numbers: {'size': 1.0}),
      Decoration('fence', Vec2(2, 24), numbers: {'posts': 4, 'length': 2.0}),
      Decoration('tee_marker', Vec2(3, 13)),
    ],
  );
}

void main() {
  final dressing = fullDressingHole();
  PuttWorld3D builtWorld() {
    final world = PuttWorld3D(viewport: const ui.Size(800, 600));
    world.buildHole(dressing, eggRadius: 0.45);
    return world;
  }

  /// Depth-first walk of every object under [root].
  List<tjs.Object3D> walk(tjs.Object3D root) {
    final out = <tjs.Object3D>[];
    final queue = Queue<tjs.Object3D>()..add(root);
    while (queue.isNotEmpty) {
      final current = queue.removeFirst();
      out.add(current);
      queue.addAll(current.children);
    }
    return out;
  }

  PuttWorldEgg eggAt(
    Vec2 at, {
    Vec2 velocity = Vec2.zero,
    double height = 0,
    String playerId = 'me',
    double radius = 0.45,
    bool shielded = false,
    double ghostSeconds = 0,
    bool magnet = false,
    bool mine = false,
    bool waiting = false,
  }) {
    return PuttWorldEgg(
      playerId: playerId,
      position: at,
      velocity: velocity,
      tint: PuttPalette.tintForIndex(0),
      radius: radius,
      height: height,
      shielded: shielded,
      ghostSeconds: ghostSeconds,
      magnet: magnet,
      mine: mine,
      waiting: waiting,
    );
  }

  group('the hole builds a scene graph', () {
    test('one group per kind, with the right counts inside', () {
      final world = builtWorld();
      addTearDown(world.dispose);

      int countUnder(String kind) => world.holeGroup(kind)!.children.length;

      // The border (4) plus the crossing hedge.
      expect(countUnder('walls'), 5, reason: 'walls minus bumpers');
      // One rubber rail per bumper wall, one per bumper arc.
      expect(countUnder('bumpers'), 2,
          reason: 'the bumper wall and the bumper arc');
      // Hedge run + full-circle rock (in 'arcs' too).
      expect(countUnder('arcs'), greaterThan(0));
      expect(world.holeGroup('wells')!.children, isNotEmpty);
      expect(countUnder('water'), 3);
      expect(countUnder('boosts'), 1);
      expect(countUnder('portals'), 2);
      expect(countUnder('boxes'), 1);
      expect(countUnder('hens'), 1);
      // Two hay bales would be two; this hole carries one hay.
      expect(
        walk(world.holeGroup('decorations')!)
            .where((object) => object.name == 'hay-bale')
            .length,
        1,
      );
    });

    test('the green carries the lawn, lit and shadowed, under the ground group',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final ground = world.holeGroup('ground')!.children.single;
      expect(ground.name, 'lawn');
      expect(ground.receiveShadow, isTrue);
      final material = (ground as tjs.Mesh).material!;
      expect(material.map, isNotNull, reason: 'the lawn is textured');
      expect(material.map!.colorSpace, tjs.SRGBColorSpace);
    });

    test('the bumper drum wears the brand palette, the ring the yolk', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final post = world.holeGroup('bumpers')!.children.first;
      final body = (post.children.firstWhere((c) => c.name == 'bumper-body')
          as tjs.Mesh);
      final ring = (post.children.firstWhere((c) => c.name == 'bumper-ring')
          as tjs.Mesh);
      // In linear light: the renderer's working space.
      expectHexClose(
          body.material!.color.getHex(), _linearHexOf(PuttPalette.comb));
      expectHexClose(
          ring.material!.color.getHex(), _linearHexOf(PuttPalette.yolk));
      expect(body.castShadow, isTrue);
    });

    test('near and distant props reuse vertices within their own mesh', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final farm = walk(world.holeGroup('scenery')!).whereType<tjs.Mesh>();
      for (final name in ['farm-props', 'farm-props-far', 'farm-small']) {
        final mesh = farm.singleWhere((mesh) => mesh.name == name);
        final geometry = mesh.geometry!;
        final positions =
            geometry.attributes['position'] as tjs.BufferAttribute;
        final index = geometry.index!;
        expect(index.count, greaterThan(positions.count), reason: name);
        expect(index.count % 3, 0, reason: 'whole triangles in $name');
        var first = positions.count;
        var last = -1;
        for (var i = 0; i < index.count; i++) {
          final id = index.getX(i)!.toInt();
          first = math.min(first, id);
          last = math.max(last, id);
        }
        expect(first, greaterThanOrEqualTo(0), reason: name);
        expect(last, lessThan(positions.count), reason: name);
        expect(last, greaterThan(positions.count * 0.99),
            reason: 'later pieces in $name use their own vertices');
      }
    });

    test('the rail stands at its wall, turned along the run', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      // The straight hedge crossing the middle: run 8, no turn, standing
      // on the green. The border walls run 40 and 26 - find the short one.
      final walls = world
          .holeGroup('walls')!
          .children
          .where((child) => child.name == 'wall');
      double runOf(tjs.Object3D child) =>
          (child.children.first as tjs.Mesh).geometry!.parameters!['width']
              as double;
      final hedge = walls.firstWhere((child) => (runOf(child) - 8).abs() < 1);
      expect(hedge.rotation.y, closeTo(0, 1e-9),
          reason: 'the run is straight along +x');
      // The timber runs its wall's length plus its own thickness, so two
      // rails meeting at a corner close it.
      expect(runOf(hedge), closeTo(8.34, 1e-9));
      expect(hedge.position.x, closeTo(20, 1e-9));
      expect(hedge.position.z, closeTo(8, 1e-9),
          reason: 'an inner rail stands centred on its line');
      final body = hedge.children.first as tjs.Mesh;
      // Standing on the green: the box's centre off the ground.
      expect(body.position.y, greaterThan(0));
      // The border's rails stop at the green's corners (their colliders
      // overrun them), plus the fence's thickness.
      final lengths = walls.map(runOf).toList()..sort();
      expect(lengths, containsAllInOrder([8.34, 26.62, 40.62]));
      // The fence stands outside the green: its inner face on the line.
      final north = walls.firstWhere((child) =>
          (runOf(child) - 40.62).abs() < 1e-6 && child.position.z < 13);
      expect(north.position.z, closeTo(-0.31, 1e-6));
    });

    test("the hole's parent tree hangs under the world's hole group", () {
      final world = builtWorld();
      addTearDown(world.dispose);
      for (final kind in [
        'ground',
        'table',
        'walls',
        'bumpers',
        'arcs',
        'wells',
        'water',
        'boosts',
        'portals',
        'boxes',
        'nest',
        'tee',
        'decorations',
        'hens',
        'scenery',
      ]) {
        final group = world.holeGroup(kind);
        expect(group, isNotNull, reason: kind);
        expect(group!.parent!.name, 'hole', reason: kind);
      }
    });
  });

  group('the garden', () {
    test('a corner the walls close off is carved away from the table', () {
      // A box of walls in the north-east corner: the egg can never get in,
      // and it reaches the table's edge, so the table takes it off.
      final hole = HoleDef(
        id: 'garden-check',
        par: 2,
        tee: const Vec2(3, 13),
        nest: Nest(const Vec2(20, 18), 0.9),
        bounds: Rect(Vec2.zero, Vec2(40, 26)),
        walls: [
          WallSegment(Vec2.zero, Vec2(40, 0)),
          WallSegment(Vec2(40, 0), Vec2(40, 26)),
          WallSegment(Vec2(40, 26), Vec2(0, 26)),
          WallSegment(Vec2(0, 26), Vec2.zero),
          WallSegment(Vec2(28, -1), Vec2(28, 10.2)),
          WallSegment(Vec2(27.8, 10), Vec2(41, 10)),
        ],
      );
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(hole, eggRadius: 0.45);
      expect(world.holeGroup('garden'), isNull,
          reason: 'carved, not planted on the table');
      // No turf over the carved corner, but for the ledge under its rails.
      final lawn = world.holeGroup('ground')!.children.single as tjs.Mesh;
      final position = lawn.geometry!.attributes['position'] as dynamic;
      var inCorner = 0;
      for (var i = 0; i < position.count; i++) {
        final x = (position.getX(i) as num).toDouble();
        final z = (position.getZ(i) as num).toDouble();
        if (x > 29.5 && z < 8.5) inCorner++;
      }
      expect(inCorner, 0);
      // The fences split where they pass over the carved corner.
      final pieces = walk(world.holeGroup('walls')!)
          .where((object) => object.name == 'wall-piece');
      expect(pieces, isNotEmpty, reason: 'fences stop at the carved corner');
    });

    test('ground walled off in the middle of the green is a garden bed', () {
      final hole = HoleDef(
        id: 'island-check',
        par: 2,
        tee: const Vec2(3, 13),
        nest: Nest(const Vec2(37, 13), 0.9),
        bounds: Rect(Vec2.zero, Vec2(40, 26)),
        walls: [
          WallSegment(Vec2.zero, Vec2(40, 0)),
          WallSegment(Vec2(40, 0), Vec2(40, 26)),
          WallSegment(Vec2(40, 26), Vec2(0, 26)),
          WallSegment(Vec2(0, 26), Vec2.zero),
          // A closed box in the middle: the henhouse.
          WallSegment(Vec2(16, 9), Vec2(24, 9)),
          WallSegment(Vec2(24, 9), Vec2(24, 17)),
          WallSegment(Vec2(24, 17), Vec2(16, 17)),
          WallSegment(Vec2(16, 17), Vec2(16, 9)),
        ],
      );
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(hole, eggRadius: 0.45);
      final garden = world.holeGroup('garden');
      expect(garden, isNotNull, reason: 'the island gets beds');
      expect(walk(garden!).where((o) => o.name == 'garden-plants'), isNotEmpty);
    });

    test('an open green has no garden', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      expect(world.holeGroup('garden'), isNull,
          reason: 'every corner of the dressing hole is in play');
    });
  });

  group('the low tier', () {
    test('a smaller shadow map, and outlines only on the eggs', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(3, 13))],
      ));
      bool shown(tjs.Object3D o) {
        for (tjs.Object3D? at = o; at != null; at = at.parent) {
          if (!at.visible) return false;
        }
        return true;
      }

      List<tjs.Object3D> outlines() => [
            for (final o in walk(world.scene))
              if (o.name.endsWith('-outline')) o,
          ];
      expect(
          outlines().where((o) => !o.name.startsWith('egg')).any(shown), isTrue,
          reason: 'the walkers and the host wear outlines by default');

      world.lowerQuality();
      expect(world.lowTier, isTrue);
      final sun = walk(world.scene)
          .whereType<tjs.DirectionalLight>()
          .firstWhere((light) => light.castShadow);
      expect(sun.shadow!.mapSize.x, 1024);
      // The eggs, the aim's arrow and the casts' characters (a crow) keep
      // theirs: the hole's walkers, host and scenery lose them.
      bool kept(String name) =>
          name.startsWith('egg') ||
          name.startsWith('aim') ||
          name.startsWith('crow');
      for (final o in outlines()) {
        expect(o.visible, kept(o.name), reason: o.name);
      }
    });
  });

  group('eggs roll and lift', () {
    test("the roll's axis follows the velocity's sign", () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      tjs.Vector3 upPointsIn(PuttWorld3D world) {
        final egg = world.eggOf('me')!;
        return tjs.Vector3(0, 1, 0).applyQuaternion(egg.quaternion);
      }

      // Rolling east: the top tips east.
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(2, 2), velocity: const Vec2(3, 0))],
      ));
      world.applySnapshot(PuttWorldFrame(
        time: 0.016,
        eggs: [eggAt(const Vec2(2, 2), velocity: const Vec2(3, 0))],
      ));
      final east = upPointsIn(world);
      expect(east.x, greaterThan(0.05), reason: 'top tips toward +x');
      expect(east.z, closeTo(0.0, 0.06));

      // Rolling west on a fresh world: the top tips west.
      final westWorld = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(westWorld.dispose);
      westWorld.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(2, 2), velocity: const Vec2(-3, 0))],
      ));
      westWorld.applySnapshot(PuttWorldFrame(
        time: 0.016,
        eggs: [eggAt(const Vec2(2, 2), velocity: const Vec2(-3, 0))],
      ));
      expect(upPointsIn(westWorld).x, lessThan(-0.05),
          reason: 'top tips toward -x');

      // And a north roll (game +y = world +z) leans toward +z.
      final northWorld = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(northWorld.dispose);
      northWorld.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(2, 2), velocity: const Vec2(0, 3))],
      ));
      northWorld.applySnapshot(PuttWorldFrame(
        time: 0.016,
        eggs: [eggAt(const Vec2(2, 2), velocity: const Vec2(0, 3))],
      ));
      expect(upPointsIn(northWorld).z, greaterThan(0.05),
          reason: 'top tips toward +z (game south)');
    });

    test("the roll's angle carries omega = |v| / r over the frame", () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      const dt = 0.02;
      const velocity = Vec2(4, 0);
      // The drawn egg runs 1.2 times the physics' radius; it rolls on its
      // own shell.
      const radius = 0.45 * 1.2;
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(0, 0), velocity: velocity)],
      ));
      world.applySnapshot(PuttWorldFrame(
        time: dt,
        eggs: [eggAt(const Vec2(0, 0), velocity: velocity)],
      ));
      final up =
          tjs.Vector3(0, 1, 0).applyQuaternion(world.eggOf('me')!.quaternion);
      final turned = math.acos(clampDouble(up.y, -1, 1));
      expect(turned, closeTo(velocity.length * dt / radius, 1e-5),
          reason: 'distance rolled over radius, in radians');
    });

    test('the hop lifts the mesh and settles back to zero', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      // Standing on its tip: the drawn shell's half-height.
      const stand = 0.45 * 1.2 * 1.28;

      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(3, 3))],
      ));
      expect(world.eggOf('me')!.position.y, closeTo(stand, 1e-6));

      world.applySnapshot(PuttWorldFrame(
        time: 0.016,
        eggs: [eggAt(const Vec2(3, 3), height: 1.4)],
      ));
      expect(world.eggOf('me')!.position.y, closeTo(stand + 1.4, 1e-6));

      world.applySnapshot(PuttWorldFrame(
        time: 0.032,
        eggs: [eggAt(const Vec2(3, 3))],
      ));
      expect(world.eggOf('me')!.position.y, closeTo(stand, 1e-6),
          reason: "the hop's cosmetic arc comes back down");
    });

    test('an egg that drops into the nest hatches a chick', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final hatchlings =
          world.scene.children.firstWhere((c) => c.name == 'hatchlings');
      List<tjs.Object3D> out() =>
          hatchlings.children.where((c) => c.visible).toList();
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(dressing.nest.position)],
      ));
      expect(out(), isEmpty);
      // Gone at the nest: it sinks for a moment, then hatches.
      var time = 0.016;
      while (time < 0.9) {
        world.applySnapshot(PuttWorldFrame(time: time, holed: const {'me'}));
        time += 0.016;
      }
      expect(out(), hasLength(1));
      expect(out().single.position.x, closeTo(dressing.nest.position.x, 1e-9));
      // Up on the nest's lip for its hops, over the dark cup.
      while (time < 1.6) {
        world.applySnapshot(PuttWorldFrame(time: time, holed: const {'me'}));
        time += 0.016;
      }
      final rise =
          walk(out().single).firstWhere((o) => o.name == 'hatchling-rise');
      expect(rise.position.y, greaterThan(0.25));
      while (time < 3.8) {
        world.applySnapshot(PuttWorldFrame(time: time, holed: const {'me'}));
        time += 0.016;
      }
      expect(out(), isEmpty, reason: 'the chick drops back into the nest');
    });

    test('the nest is a cup sunk into the turf', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final nest = world.holeGroup('nest')!.children.single;
      tjs.Mesh part(String name) =>
          walk(nest).whereType<tjs.Mesh>().firstWhere((m) => m.name == name);
      final wall = part('nest-cup-wall');
      final floor = part('nest-cup');
      expect(floor.position.y, lessThan(-1.3));
      expect(wall.material!.side, tjs.BackSide);
      final cup = dressing.nest;
      final lawn = world.holeGroup('ground')!.children.single as tjs.Mesh;
      final turf = lawn.geometry!.attributes['position'] as tjs.BufferAttribute;
      final sides =
          wall.geometry!.attributes['position'] as tjs.BufferAttribute;
      final rim = <Vec2>[];
      for (var i = 0; i < sides.count; i++) {
        if (sides.getY(i)!.abs() < 1e-6) {
          rim.add(Vec2(sides.getX(i)!.toDouble(), sides.getZ(i)!.toDouble()));
        }
      }
      expect(rim.length, greaterThan(32));
      final edge = <Vec2>[];
      var nearest = double.infinity;
      for (var i = 0; i < turf.count; i++) {
        final at = Vec2(turf.getX(i)!.toDouble(), turf.getZ(i)!.toDouble()) -
            cup.position;
        nearest = math.min(nearest, at.length);
        if (at.length <= cup.radius + 1e-5) edge.add(at);
      }
      // The edge follows the chords of the wall's top ring. No patch of
      // green spans the opening and no daylight shows around the wall.
      expect(nearest, greaterThan(cup.radius - 0.003));
      for (final corner in rim) {
        expect(edge.any((p) => p.distanceTo(corner) < 1e-5), isTrue,
            reason: 'turf meets the rim at $corner');
      }

      final straw = part('nest-straw').geometry!.attributes['position']
          as tjs.BufferAttribute;
      var inner = double.infinity;
      var outer = 0.0;
      for (var i = 0; i < straw.count; i++) {
        final radius =
            Vec2(straw.getX(i)!.toDouble(), straw.getZ(i)!.toDouble()).length;
        inner = math.min(inner, radius);
        outer = math.max(outer, radius);
      }
      expect(inner, closeTo(cup.radius, 1e-5),
          reason: 'the straw sits flush against the opening');
      expect(outer, lessThanOrEqualTo(cup.radius * 1.1),
          reason: 'even the loose strands stay on the narrow lip');
    });

    test('a confirmed putt rolls over the rim and falls at full size', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final cup = dressing.nest;
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(cup.position + Vec2(cup.radius, 0), mine: true)],
      ));
      final egg = world.eggOf('me')!;
      final start = egg.position.y;
      void drop(double t) {
        world.applySnapshot(
            PuttWorldFrame(time: t * puttDropSeconds, holed: const {'me'}));
      }

      drop(0.02);
      drop(0.35);
      expect(egg.position.x,
          inExclusiveRange(cup.position.x, cup.position.x + cup.radius));
      expect(egg.position.y, inExclusiveRange(0, start));
      expect(egg.quaternion.z.abs(), greaterThan(0.1));
      drop(0.78);
      expect(egg.position.y, lessThan(0));
      drop(0.92);
      expect(egg.position.x, closeTo(cup.position.x, 1e-6));
      expect(egg.position.y + 0.45 * 1.2 * 1.28, lessThan(0));
      expect(egg.scale.x, 1);
      expect(egg.scale.y, 1);
      expect(egg.scale.z, 1);
      expect(
          walk(egg).firstWhere((o) => o.name == 'egg-xray').visible, isFalse);
    });

    test('leaving beside the nest does not hatch an egg', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(
          PuttWorldFrame(time: 0, eggs: [eggAt(dressing.nest.position)]));
      world.applySnapshot(const PuttWorldFrame(time: 0.016));
      world.applySnapshot(const PuttWorldFrame(time: puttDropSeconds + 0.2));
      expect(walk(world.scene).where((o) => o.name == 'hatchling' && o.visible),
          isEmpty);
    });

    test('the painted face looks back down the tee line and rolls with the egg',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final tee = dressing.tee;
      world.applySnapshot(PuttWorldFrame(time: 0, eggs: [eggAt(tee)]));
      final egg = world.eggOf('me')!;
      final shell = walk(egg).firstWhere((o) => o.name == 'egg-shell');
      // The face is painted across the seam of the lathed shell (+z).
      tjs.Vector3 facing() => tjs.Vector3(0, 0, 1)
          .applyQuaternion(shell.quaternion)
          .applyQuaternion(egg.quaternion);
      final back = (tee - dressing.nest.position).normalized();
      expect(facing().x, closeTo(back.x, 1e-6));
      expect(facing().z, closeTo(back.y, 1e-6));
      world.applySnapshot(PuttWorldFrame(time: 0.04, eggs: [
        eggAt(tee + const Vec2(0.16, 0), velocity: const Vec2(4, 0))
      ]));
      expect(facing().y, greaterThan(0.1));
    });

    test('rounded crates retain their size and a flat centre on every face',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final crate = walk(world.holeGroup('boxes')!)
          .whereType<tjs.Mesh>()
          .firstWhere((o) => o.name == 'crate-body');
      final p = crate.geometry!.attributes['position'] as tjs.BufferAttribute;
      final n = crate.geometry!.attributes['normal'] as tjs.BufferAttribute;
      final half = dressing.boxes.single.radius * 1.35 / 2;
      final faces = <int>{};
      var curved = false;
      for (var i = 0; i < p.count; i++) {
        final xyz = [p.getX(i)!, p.getY(i)!, p.getZ(i)!];
        final normal = [n.getX(i)!, n.getY(i)!, n.getZ(i)!];
        for (var axis = 0; axis < 3; axis++) {
          expect(xyz[axis].abs(), lessThanOrEqualTo(half + 1e-6));
          if (normal[axis].abs() == 1) {
            final sign = normal[axis].sign.toInt();
            expect(xyz[axis], closeTo(half * sign, 1e-6));
            faces.add((axis + 1) * sign);
          } else if (normal[axis].abs() > 0.1) {
            curved = true;
          }
        }
      }
      expect(faces, hasLength(6));
      expect(curved, isTrue);
    });

    test('the collected crates stand down and stay down', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final crate =
          world.holeGroup('boxes')!.children.firstWhere((c) => c.visible);
      expect(crate.visible, isTrue);
      world.applySnapshot(PuttWorldFrame(
        time: 1,
        collectedBoxes: {'carton-1'},
      ));
      // Taken: the carton pops (a swell over a quarter second), then goes.
      world.applySnapshot(PuttWorldFrame(
        time: 1.4,
        collectedBoxes: {'carton-1'},
      ));
      expect(crate.visible, isFalse);
      // The client's frames always carry the engine's collected set (the
      // crates stay hidden); the same hole WITHOUT the id - a fresh
      // engine world, mid-join into a new hole - finds cartons standing.
      world
          .applySnapshot(PuttWorldFrame(time: 2, collectedBoxes: {'carton-1'}));
      expect(crate.visible, isFalse, reason: 'the box is gone for the hole');
      world.applySnapshot(PuttWorldFrame(time: 3));
      expect(crate.visible, isTrue,
          reason: 'a frame without the id re-shows it (new hole, same id)');
    });
  });

  group('hills', () {
    HoleDef hilly() => HoleDef(
          id: 'hilly',
          par: 3,
          tee: const Vec2(3, 10),
          nest: Nest(const Vec2(26, 10), 0.9),
          bounds: Rect(Vec2.zero, Vec2(30, 20)),
          walls: [
            WallSegment(Vec2.zero, Vec2(30, 0)),
            WallSegment(Vec2(30, 0), Vec2(30, 20)),
            WallSegment(Vec2(30, 20), Vec2(0, 20)),
            WallSegment(Vec2(0, 20), Vec2.zero),
          ],
          hills: const [
            Hill.mound(Vec2(14, 10), height: 1.2, top: 0.6, skirt: 3),
            // The nest's plateau.
            Hill.mound(Vec2(26, 10), height: 0.8, top: 2, skirt: 1.5),
          ],
        );

    test('the turf rises over them, lit along its slopes', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(hilly(), eggRadius: 0.45);
      final lawn = world.holeGroup('ground')!.children.single as tjs.Mesh;
      final position = lawn.geometry!.attributes['position'];
      final normal = lawn.geometry!.attributes['normal'];
      var highest = 0.0;
      var tilted = 0;
      for (var i = 0; i < position.count; i++) {
        highest = math.max(highest, position.getY(i)!.toDouble());
        if (normal.getY(i)! < 0.98) tilted++;
      }
      expect(highest, closeTo(1.2, 1e-6));
      expect(tilted, greaterThan(100));
      // The nest stands on its plateau.
      final nest = world.holeGroup('nest')!.children.single;
      expect(nest.position.y, closeTo(0.8, 1e-6));
    });

    test('the drop camera follows the height of a raised cup', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      final hole = hilly();
      world.buildHole(hole, eggRadius: 0.45);
      for (var i = 0; i <= 30; ++i) {
        world.applySnapshot(PuttWorldFrame(
            time: i / 60, followPoint: hole.nest.position, closeUp: true));
      }
      final level = world.rig.cameraPositionOf(world.rig.target);
      expect(world.camera.position.y - level.y, closeTo(0.8, 0.02));
    });

    test('an egg stands on the ground under it', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(hilly(), eggRadius: 0.45);
      const stand = 0.45 * 1.2 * 1.28;
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(14, 10))],
      ));
      expect(world.eggOf('me')!.position.y, closeTo(1.2 + stand, 1e-6));
      world.applySnapshot(PuttWorldFrame(
        time: 0.016,
        eggs: [eggAt(const Vec2(5, 10))],
      ));
      expect(world.eggOf('me')!.position.y, closeTo(stand, 1e-6));
    });

    test('a pixel over a slope lands back on the slope', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      final hole = hilly();
      world.buildHole(hole, eggRadius: 0.45);
      world.applySnapshot(PuttWorldFrame(time: 0));
      for (final point in const [
        Vec2(14, 10),
        Vec2(12.2, 9.1),
        Vec2(15.5, 11.8),
        Vec2(26, 10),
      ]) {
        final pixel = world.projectToWorld(point);
        final back = world.screenToWorld(pixel);
        expect(back, isNotNull);
        expect(back!.distanceTo(point), lessThan(0.02), reason: '$point');
      }
    });
  });

  group('tiers', () {
    // A terrace down the west side (its east edge a ledge), the floor, and
    // a railed ramp up to a higher terrace in the east (ledged either side
    // of the ramp's top) with the nest on it.
    HoleDef tiered() => HoleDef(
          id: 'tiered',
          par: 3,
          tee: const Vec2(4, 10),
          nest: Nest(const Vec2(26, 10), 0.9),
          bounds: Rect(Vec2.zero, Vec2(30, 20)),
          walls: [
            WallSegment(Vec2.zero, Vec2(30, 0)),
            WallSegment(Vec2(30, 0), Vec2(30, 20)),
            WallSegment(Vec2(30, 20), Vec2(0, 20)),
            WallSegment(Vec2(0, 20), Vec2.zero),
            WallSegment.ledge(const Vec2(10, 20), const Vec2(10, 0)),
            WallSegment(Vec2(16, 8), Vec2(20, 8)),
            WallSegment(Vec2(16, 12), Vec2(20, 12)),
            WallSegment.ledge(const Vec2(20, 0), const Vec2(20, 8)),
            WallSegment.ledge(const Vec2(20, 12), const Vec2(20, 20)),
          ],
          terraces: const [
            Terrace([Vec2(0, 0), Vec2(0, 20), Vec2(10, 20), Vec2(10, 0)],
                height: 1),
            Terrace([Vec2(20, 0), Vec2(20, 20), Vec2(30, 20), Vec2(30, 0)],
                height: 1.2),
          ],
          ramps: const [
            Ramp(Vec2(16, 10), Vec2(20, 10), width: 4, height: 1.2),
          ],
        );
    const stand = 0.45 * 1.2 * 1.28;

    test('a corn hedge too short for a tassel still builds', () {
      // A maze hole (the corn hedge's style) where a hedge ends a third of
      // a unit past a terrace's edge: the sliver carries no tassels and the
      // hole builds rather than throwing.
      final base = tiered();
      final hole = HoleDef(
        id: 'maze_sliver',
        par: base.par,
        tee: base.tee,
        nest: base.nest,
        bounds: base.bounds,
        walls: [...base.walls, WallSegment(Vec2(5, 4), Vec2(5.3, 4))],
        terraces: base.terraces,
        ramps: base.ramps,
      );
      final world = PuttWorld3D();
      addTearDown(world.dispose);
      expect(() => world.buildHole(hole, eggRadius: 0.45), returnsNormally);
    });

    test('the turf stands on the terraces and steps off them crisply', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(tiered(), eggRadius: 0.45);
      final lawn = world.holeGroup('ground')!.children.single as tjs.Mesh;
      final position = lawn.geometry!.attributes['position'];
      var onTheLip = 0;
      var atTheFoot = 0;
      for (var i = 0; i < position.count; i++) {
        final x = position.getX(i)!.toDouble();
        final y = position.getY(i)!.toDouble();
        final z = position.getZ(i)!.toDouble();
        if (z < 1 || z > 19) continue;
        if (x < 9.9) expect(y, closeTo(1, 1e-6), reason: 'on the terrace');
        if (x > 10.1 && x < 15.9) expect(y, closeTo(0, 1e-6));
        if (x > 20.1) expect(y, closeTo(1.2, 1e-6));
        // On the ledge's line the turf parts: both levels, nothing between.
        if ((x - 10).abs() < 1e-4) {
          expect(y.abs() < 1e-6 || (y - 1).abs() < 1e-6, isTrue,
              reason: 'a step, not a slope, at $x, $z');
          if (y > 0.5) {
            onTheLip++;
          } else {
            atTheFoot++;
          }
        }
        // Up the ramp: its smooth step along its axis.
        if (x > 16 && x < 20 && (z - 10).abs() < 1.9) {
          final t = (x - 16) / 4;
          expect(y, closeTo(1.2 * t * t * (3 - 2 * t), 1e-4));
        }
      }
      expect(onTheLip, greaterThan(20));
      expect(atTheFoot, greaterThan(20));
      // The nest stands on its terrace.
      expect(world.holeGroup('nest')!.children.single.position.y,
          closeTo(1.2, 1e-6));
    });

    test('a drop wears a face; the ramp\'s rails stand on its slope', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(tiered(), eggRadius: 0.45);
      final faces = walk(world.holeGroup('cliffs')!)
          .whereType<tjs.Mesh>()
          .where((mesh) => mesh.name == 'cliff-face')
          .single;
      final position = faces.geometry!.attributes['position'];
      var top = 0.0;
      var west = 0;
      for (var i = 0; i < position.count; i++) {
        top = math.max(top, position.getY(i)!.toDouble());
        if ((position.getX(i)! - 10).abs() < 1e-6) west++;
      }
      expect(top, closeTo(1.2, 1e-6));
      expect(west, greaterThan(0), reason: 'the west terrace\'s drop');
      // The ramp's rails climb with it, a step's face under them; the
      // fence round the terraces stands on them.
      final walls = walk(world.holeGroup('walls')!);
      expect(walls.where((o) => o.name == 'wall-step'), isNotEmpty);
      // A ledge is no rail.
      expect(world.holeGroup('walls')!.children, hasLength(6));
    });

    test('an egg rolled off a ledge falls through the air and lands', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(tiered(), eggRadius: 0.45);
      var time = 0.0;
      void frame(Vec2 at) {
        world.applySnapshot(PuttWorldFrame(time: time, eggs: [eggAt(at)]));
        time += 1 / 60;
      }

      tjs.Object3D shadowGroup() =>
          walk(world.scene).firstWhere((object) => object.name == 'egg-ground');
      int puffs() => walk(world.scene)
          .where((object) => object.name == 'burst-puff' && object.visible)
          .length;

      frame(const Vec2(9.4, 10));
      frame(const Vec2(9.7, 10));
      expect(world.eggOf('me')!.position.y, closeTo(1 + stand, 1e-6));
      // Past the lip: the shadow is on the floor at once, the egg still up
      // in the air, falling.
      var x = 10.05;
      frame(Vec2(x, 10));
      final first = world.eggOf('me')!.position.y;
      expect(first, lessThan(1 + stand));
      expect(first, greaterThan(stand + 0.9));
      expect(shadowGroup().position.y, closeTo(0, 1e-9));
      var landedAfter = -1;
      var previous = first;
      for (var i = 1; i < 40; i++) {
        x += 0.05;
        frame(Vec2(x, 10));
        final y = world.eggOf('me')!.position.y;
        expect(y, lessThanOrEqualTo(previous + 1e-9), reason: 'it only falls');
        previous = y;
        if (landedAfter < 0 && (y - stand).abs() < 1e-6) landedAfter = i;
      }
      // A fall from one unit at 18 units/s^2: a third of a second.
      expect(landedAfter, inInclusiveRange(17, 23));
      expect(puffs(), greaterThan(0), reason: 'the dust flies where it lands');
    });

    test("the viewer's confetti leaves the camera's side clear", () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final nest = dressing.nest.position;
      var time = 0.0;
      // My egg at the nest's mouth, then gone into it.
      world.applySnapshot(PuttWorldFrame(
          time: time, eggs: [eggAt(nest + const Vec2(0.3, 0), mine: true)]));
      List<tjs.Object3D> paper() => walk(world.scene)
          .where((o) => o.name == 'burst-paper' && o.visible)
          .toList();
      while (time < puttDropSeconds * 0.75) {
        time += 0.016;
        world.applySnapshot(PuttWorldFrame(time: time, holed: const {'me'}));
      }
      expect(paper(), isEmpty, reason: 'not while the egg is dropping in');
      while (time < puttDropSeconds + 0.12) {
        time += 0.016;
        world.applySnapshot(PuttWorldFrame(time: time, holed: const {'me'}));
      }
      final eye = world.camera.position;
      final toCamera = math.atan2(eye.z - nest.y, eye.x - nest.x);
      final pieces = paper();
      expect(pieces, isNotEmpty, reason: 'the confetti flies');
      for (final piece in pieces) {
        final angle =
            math.atan2(piece.position.z - nest.y, piece.position.x - nest.x);
        var off = (angle - toCamera).abs() % (2 * math.pi);
        off = math.min(off, 2 * math.pi - off);
        expect(off, greaterThan(0.7),
            reason: 'none between the lens and the chick');
      }
    });

    test('an egg rides a ramp down and up, never in the air', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(tiered(), eggRadius: 0.45);
      final ramp = tiered().ramps.single;
      var time = 0.0;
      for (final step in [
        for (var i = 0; i <= 40; i++) 19.9 - i * 0.1,
        for (var i = 0; i <= 40; i++) 15.9 + i * 0.1,
      ]) {
        final at = Vec2(step, 10);
        world.applySnapshot(PuttWorldFrame(time: time, eggs: [eggAt(at)]));
        time += 1 / 60;
        expect(world.eggOf('me')!.position.y,
            closeTo(ramp.heightAt(at) + stand, 0.02),
            reason: 'at $at');
      }
      expect(
          walk(world.scene)
              .where((object) => object.name == 'burst-puff' && object.visible),
          isEmpty);
    });
  });

  group('the camera rig', () {
    test('the target sits dead-centre under any yaw', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        followPoint: world.hole!.bounds.center,
      ));
      for (var i = 0; i < 12; i++) {
        final yaw = i / 12 * 2 * math.pi;
        world.rig
          ..aimAt(yaw: yaw)
          ..snap();
        world.applySnapshot(PuttWorldFrame(
          time: 0.016 * (i + 1),
          followPoint: world.hole!.bounds.center,
        ));
        final target = world.rig.target;
        final ndc = tjs.Vector3(target.x, 0, target.y).project(world.camera);
        expect(ndc.x.abs(), lessThan(1e-4), reason: 'yaw $yaw');
        expect(ndc.y.abs(), lessThan(1e-4), reason: 'yaw $yaw');
      }
    });

    test('a ground grid unprojects back onto itself through pixels', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(PuttWorldFrame(time: 0));
      final viewport = const ui.Size(800, 600);
      ndcToPixels(tjs.Vector3 ndc) => ui.Offset(
            (ndc.x + 1) / 2 * viewport.width,
            (1 - ndc.y) / 2 * viewport.height,
          );
      for (final x in [-14.0, -3.0, 0.0, 5.5, 17.0]) {
        for (final y in [-9.0, 0.0, 8.0]) {
          final world3 = tjs.Vector3(x, 0, y).project(world.camera);
          if (world3.z < -1 || world3.z > 1) continue; // off-frustum point
          final back = world.screenToWorld(ndcToPixels(world3));
          expect(back, isNotNull, reason: 'at ($x, $y)');
          expect(back!.x, closeTo(x, 1e-3), reason: 'at ($x, $y)');
          expect(back.y, closeTo(y, 1e-3), reason: 'at ($x, $y)');

          // The e2e's seam: world -> pixels lands the same world back.
          final pixel = world.projectToWorld(Vec2(x, y));
          expect(pixel.dx, closeTo((world3.x + 1) / 2 * viewport.width, 1e-6));
          expect(pixel.dy, closeTo((1 - world3.y) / 2 * viewport.height, 1e-6));
        }
      }
    });

    test('zoom and orbit gestures land clamped', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final min = world.rig.distanceMin;
      world.rig
        ..zoomByWheel(-100000)
        ..snap();
      expect(world.rig.distance, closeTo(min, 1e-6));
      world.rig
        ..orbitBy(0, 100000)
        ..snap();
      expect(world.rig.pitchDeg, PuttCameraRig.pitchMax);
      // The player's orbit stops at its own floor; only scripted moves go
      // lower, to show the horizon.
      world.rig
        ..orbitBy(0, -100000)
        ..snap();
      expect(world.rig.pitchDeg, PuttCameraRig.orbitPitchMin);
    });

    test('the follow point glides the target toward it', () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      var t = 0.0;
      for (var i = 0; i < 12; i++) {
        t += 1 / 60;
        world.applySnapshot(PuttWorldFrame(
          time: t,
          followPoint: const Vec2(10, 10),
        ));
      }
      expect(world.rig.target.x, greaterThan(5));
      expect(world.rig.target.y, greaterThan(5));
      final x = world.rig.target.x;
      final y = world.rig.target.y;
      world.applySnapshot(PuttWorldFrame(time: t + 1 / 60, followPoint: null));
      expect(world.rig.target.x, closeTo(x, 1e-9),
          reason: 'no follow point holds the target');
      expect(world.rig.target.y, closeTo(y, 1e-9),
          reason: 'no follow point holds the target');
    });
  });

  group("the casts' scenes", () {
    /// A plain second hole, to move the world on to.
    final otherHole = HoleDef(
      id: 'other',
      par: 2,
      tee: const Vec2(3, 5),
      nest: Nest(const Vec2(17, 5), 0.9),
      bounds: Rect(Vec2.zero, Vec2(20, 10)),
      walls: [
        WallSegment(Vec2.zero, Vec2(20, 0)),
        WallSegment(Vec2(20, 0), Vec2(20, 10)),
        WallSegment(Vec2(20, 10), Vec2(0, 10)),
        WallSegment(Vec2(0, 10), Vec2.zero),
      ],
    );

    test('a crow flies its arc with its loot; a new hole grounds it', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final casts = world.scene.children.firstWhere((c) => c.name == 'casts');
      List<tjs.Object3D> crows() =>
          casts.children.where((c) => c.name == 'cast-crow').toList();
      final loot = walk(casts)
          .where((o) => o.name.startsWith('crow-loot/'))
          .toList(growable: false);
      expect(crows(), hasLength(2), reason: 'two pooled, built once');
      expect(loot, hasLength(24), reason: "every power-up's icon, per crow");
      expect(crows().every((c) => !c.visible), isTrue);

      const from = Vec2(6, 13);
      const to = Vec2(20, 13);
      void fly(double progress, double time) =>
          world.applySnapshot(PuttWorldFrame(time: time, crows: [
            PuttWorldCrow(
                from: from, to: to, progress: progress, effectId: 'gust'),
          ]));
      fly(0.5, 0);
      final crow = crows().firstWhere((c) => c.visible);
      expect(crow.position.x, inExclusiveRange(from.x, to.x));
      expect(crow.position.y, greaterThan(3), reason: 'high on its arc');
      // Facing its way: its forward (+z) turned onto the flight (+x).
      expect(crow.rotation.y, closeTo(math.pi / 2, 1e-6));
      final carried = loot.where((o) => o.visible).toList();
      expect(carried.map((o) => o.name), ['crow-loot/gust']);
      expect(carried.single.position.distanceTo(crow.position), lessThan(3));
      // Its outline: inked like the other characters.
      expect(walk(crow).where((o) => o.name.endsWith('-outline')), hasLength(3),
          reason: 'the body and both wings');

      final along = crow.position.x;
      fly(0.7, 0.016);
      expect(crow.position.x, greaterThan(along));
      world.applySnapshot(PuttWorldFrame(time: 0.032));
      expect(crows().every((c) => !c.visible), isTrue);
      expect(loot.every((o) => !o.visible), isTrue);

      fly(0.4, 0.048);
      expect(crows().where((c) => c.visible), hasLength(1));
      world.buildHole(otherHole, eggRadius: 0.45);
      expect(crows().every((c) => !c.visible), isTrue,
          reason: 'a new hole starts clear of the last one\'s casts');
      expect(loot.every((o) => !o.visible), isTrue);
    });

    test('a shielded egg wears a bubble until the shield is spent', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      var time = 0.0;
      void frame({required bool shielded}) {
        world.applySnapshot(PuttWorldFrame(
            time: time, eggs: [eggAt(const Vec2(5, 9), shielded: shielded)]));
        time += 0.016;
      }

      frame(shielded: false);
      final bubble =
          walk(world.scene).firstWhere((o) => o.name == 'egg-bubble');
      expect(bubble.visible, isFalse);
      for (var i = 0; i < 30; i++) {
        frame(shielded: true);
      }
      expect(bubble.visible, isTrue);
      expect(bubble.position.x, closeTo(5, 1e-9));
      expect(bubble.position.z, closeTo(9, 1e-9));
      expect(bubble.position.y, greaterThan(0.3),
          reason: "round the egg's middle");
      expect(bubble.scale.x, greaterThan(0.45 * 1.2 * 3),
          reason: 'blown up round the whole egg');
      expect(bubble.material!.map, isNotNull);
      frame(shielded: false);
      expect(bubble.visible, isFalse, reason: 'popped: the shield is spent');
    });

    test('a ghost egg fades by its opacity alone, then comes back solid', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      var time = 0.0;
      void frame(double ghostSeconds) {
        world.applySnapshot(PuttWorldFrame(
            time: time,
            eggs: [eggAt(const Vec2(5, 9), ghostSeconds: ghostSeconds)]));
        time += 0.016;
      }

      frame(0);
      final egg = world.eggOf('me')!;
      final shell = walk(egg).firstWhere((o) => o.name == 'egg-shell');
      final outline = walk(egg).firstWhere((o) => o.name == 'egg-outline');
      final shellMaterial = shell.material!;
      final outlineMaterial = outline.material!;
      // Transparent from the start: a fade moves a uniform, no program
      // recompiles.
      expect(shellMaterial.transparent, isTrue);
      expect(outlineMaterial.transparent, isTrue);
      expect(shellMaterial.opacity, closeTo(1, 1e-9));

      final seen = <double>{};
      for (var i = 0; i < 40; i++) {
        frame(2.5);
        seen.add(shellMaterial.opacity);
      }
      expect(identical(shell.material, shellMaterial), isTrue,
          reason: 'never a material swapped in play');
      expect(seen.every((opacity) => opacity < 0.6), isTrue,
          reason: 'see-through the whole time');
      expect(seen.length, greaterThan(10), reason: 'and flickering');
      expect(outlineMaterial.opacity, lessThan(0.6));

      frame(0);
      expect(shellMaterial.opacity, closeTo(1, 1e-9));
      expect(outlineMaterial.opacity, closeTo(1, 1e-9));
    });

    test('a hen pops out of the close-up quickly, and back after', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final hen = world.holeGroup('hens')!.children.first;
      const walking = PuttWorldHen(
          position: Vec2(20, 14), radius: 1.1, phase: 0, heading: Vec2(1, 0));
      var time = 0.0;
      void frame({required bool closeUp}) {
        world.applySnapshot(PuttWorldFrame(
            time: time, hens: const [walking], closeUp: closeUp));
        time += 0.016;
      }

      frame(closeUp: false);
      expect(hen.visible, isTrue);
      final opacities = <double>[];
      for (var i = 0; i < 12; i++) {
        frame(closeUp: true);
        opacities.add(
            walk(hen).firstWhere((o) => o.material != null).material!.opacity);
      }
      expect(hen.visible, isFalse, reason: 'gone within 0.2 s');
      expect(opacities.where((o) => o > 0.02 && o < 0.98).length,
          lessThanOrEqualTo(10),
          reason: 'never long half-seen');
      for (var i = 0; i < 12; i++) {
        frame(closeUp: false);
      }
      expect(hen.visible, isTrue);
      expect(
          walk(hen).firstWhere((o) => o.material != null).material!.opacity, 1);
    });

    test('the pull is a band back to the hand that never sways', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      tjs.Object3D named(String name) =>
          walk(world.scene).firstWhere((o) => o.name == name);
      PuttWorldFrame frame(double drag, {double sway = 0}) => PuttWorldFrame(
            time: 0,
            eggs: [eggAt(const Vec2(10, 10), mine: true)],
            aim: PuttWorldAim(
              origin: const Vec2(10, 10),
              angle: sway,
              pullAngle: 0,
              power: 0.5,
              dragLength: drag,
              eggRadius: 0.45,
              tint: PuttPalette.tintForIndex(2),
            ),
          );
      world.applySnapshot(frame(4));
      final band = named('aim-band');
      final handle = named('aim-handle');
      expect(band.visible, isTrue);
      expect(handle.visible, isTrue);
      // Behind the egg (the shot goes +x), the ring at the hand.
      world.scene.updateMatrixWorld(true);
      final hand = tjs.Vector3()..setFromMatrixPosition(handle.matrixWorld);
      expect(hand.x, closeTo(10 - 4, 1e-6));
      expect(hand.z, closeTo(10, 1e-6));
      // The row swings with the sway; the band stays along the pull.
      world.applySnapshot(frame(4, sway: 0.1));
      world.scene.updateMatrixWorld(true);
      final still = tjs.Vector3()..setFromMatrixPosition(handle.matrixWorld);
      expect(still.distanceTo(hand), lessThan(1e-6));
      // Hardly pulled, there is no band to draw.
      world.applySnapshot(frame(0.3));
      expect(band.visible, isFalse);
      expect(handle.visible, isFalse);
    });

    test("only the viewer's egg shows through what hides it", () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(PuttWorldFrame(time: 0, eggs: [
        eggAt(const Vec2(10, 10), mine: true),
        eggAt(const Vec2(14, 10), playerId: 'other'),
      ]));
      bool xray(String id) => walk(world.eggOf(id)!)
          .firstWhere((o) => o.name == 'egg-xray')
          .visible;
      expect(xray('me'), isTrue, reason: 'finding my own egg behind a silo');
      expect(xray('other'), isFalse,
          reason: "another's read as a stray translucent oval");
    });

    test('the aim draws over the other eggs, the pin over everything', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [
          eggAt(const Vec2(10, 10), mine: true),
          eggAt(const Vec2(13, 10), playerId: 'other'),
        ],
        aim: const PuttWorldAim(
            origin: Vec2(10, 10),
            angle: 0,
            power: 0.6,
            dragLength: 3,
            eggRadius: 0.45),
      ));
      int orderOf(String playerId) => walk(world.eggOf(playerId)!)
          .firstWhere((o) => o.name == 'egg-shell')
          .renderOrder;
      final aim =
          walk(world.scene).where((o) => o.name == 'aim-chevron-fill').toList();
      expect(aim, isNotEmpty);
      for (final piece in aim) {
        expect(piece.material!.depthTest, isFalse,
            reason: 'no egg in the way hides where the putt goes');
        expect(piece.material!.transparent, isTrue,
            reason: 'in the pass its ink outline is in, drawn after it');
        expect(piece.renderOrder, greaterThan(orderOf('other')));
        expect(piece.renderOrder, lessThan(orderOf('me')),
            reason: 'the row comes out from under my own egg');
      }
      final pin = walk(world.eggOf('me')!)
          .followedBy(walk(world.scene))
          .firstWhere((o) => o.name == 'egg-arrow');
      expect(pin.material!.depthTest, isFalse);
      expect(pin.material!.transparent, isTrue,
          reason: 'in the pass drawn last, by its order');
      expect(pin.renderOrder, greaterThan(orderOf('me')));
    });

    test('the row shows one chevron per level of the stroke, none at zero', () {
      expect(puttPowerLevel(0), 0);
      expect(puttPowerLevel(0.01), 1);
      expect(puttPowerLevel(1), puttPowerLevels);
      var previous = 0;
      for (var power = 0.01; power <= 1.0001; power += 0.01) {
        final level = puttPowerLevel(power);
        expect(level, greaterThanOrEqualTo(previous), reason: 'at $power');
        expect(level, inInclusiveRange(1, puttPowerLevels));
        previous = level;
      }
      // The row grows with the power, and never changes shape.
      expect(puttRowLength(0), 0);
      expect(puttRowLength(1), greaterThan(puttRowLength(0.2)));

      final world = builtWorld();
      addTearDown(world.dispose);
      int chevronsShown(double power) {
        world.applySnapshot(PuttWorldFrame(
          time: 0,
          eggs: [eggAt(const Vec2(10, 10), mine: true)],
          aim: PuttWorldAim(
              origin: const Vec2(10, 10),
              angle: 0,
              power: power,
              dragLength: 0.3,
              eggRadius: 0.45),
        ));
        return walk(world.scene)
            .where((o) => o.name == 'aim-chevron' && o.visible)
            .length;
      }

      expect(chevronsShown(0), 0, reason: 'a pull that moves nothing');
      expect(chevronsShown(0.1), 1);
      expect(chevronsShown(0.5), puttPowerLevel(0.5));
      expect(chevronsShown(1), puttPowerLevels);
    });

    test('the preview truncates the row at a rail and clears between pulls',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(10, 10), mine: true)],
        aim: const PuttWorldAim(
          origin: Vec2(10, 10),
          angle: 0,
          power: 0.6,
          dragLength: 3,
          eggRadius: 0.45,
        ),
      ));
      Iterable<tjs.Object3D> visible(String name) =>
          walk(world.scene).where((o) => o.name == name && o.visible);
      expect(visible('aim-chevron'), hasLength(5));
      expect(visible('guide-dot'), isEmpty);
      world.applySnapshot(const PuttWorldFrame(
        time: 1,
        aim: PuttWorldAim(
          origin: Vec2(10, 10),
          angle: 0,
          power: 0.6,
          dragLength: 3,
          eggRadius: 0.45,
          guide: PuttGuide([
            (at: Vec2(11, 10), air: null, mark: PuttGuideMark.dot),
            (at: Vec2(12, 10), air: null, mark: PuttGuideMark.bank),
            (at: Vec2(11, 10), air: null, mark: PuttGuideMark.dot),
          ], 2),
        ),
      ));
      expect(visible('aim-chevron'), hasLength(1));
      expect(visible('guide-dot'), hasLength(2),
          reason: 'the bank and the return leg');
      world.applySnapshot(const PuttWorldFrame(
          time: 2,
          aim: PuttWorldAim(
              origin: Vec2(10, 10),
              angle: 0,
              power: 0.1,
              dragLength: 0.8,
              eggRadius: 0.45,
              guide: PuttGuide([], 0.45))));
      expect(visible('guide-dot'), isEmpty);
      expect(visible('aim-chevron'), hasLength(1));
    });

    test("an egg in front of the viewer's resting egg fades aside", () {
      final world = builtWorld();
      addTearDown(world.dispose);
      const mineAt = Vec2(10, 10);
      world.applySnapshot(
          PuttWorldFrame(time: 0, eggs: [eggAt(mineAt, mine: true)]));
      // On the ground line from mine toward the camera, close in front.
      final eye = world.camera.position;
      final toward = Vec2(eye.x - mineAt.x, eye.z - mineAt.y);
      final front = mineAt + toward * (1.3 / toward.length);
      const aside = Vec2(16, 4);
      var time = 0.016;
      void frame({Vec2 velocity = Vec2.zero}) {
        world.applySnapshot(PuttWorldFrame(time: time, eggs: [
          eggAt(mineAt, mine: true, velocity: velocity),
          eggAt(front, playerId: 'front'),
          eggAt(aside, playerId: 'aside'),
        ]));
        time += 0.016;
      }

      double opacityOf(String playerId) => walk(world.eggOf(playerId)!)
          .firstWhere((o) => o.name == 'egg-shell')
          .material!
          .opacity;
      for (var i = 0; i < 30; i++) {
        frame();
      }
      expect(opacityOf('front'), lessThan(0.5),
          reason: 'mine, its pin and the aim read through it');
      expect(opacityOf('front'), greaterThan(0.2), reason: 'still there');
      expect(opacityOf('aside'), closeTo(1, 1e-9),
          reason: 'an egg elsewhere stays solid');
      expect(opacityOf('me'), closeTo(1, 1e-9));

      // Mine on the move: nothing to read through any more.
      for (var i = 0; i < 30; i++) {
        frame(velocity: const Vec2(3, 0));
      }
      expect(opacityOf('front'), closeTo(1, 1e-9));
    });

    test('in the air the spot under the egg is its shadow, the sun\'s is out',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      var time = 0.0;
      void frame(double height) {
        for (var i = 0; i < 3; i++) {
          world.applySnapshot(PuttWorldFrame(
              time: time, eggs: [eggAt(const Vec2(10, 10), height: height)]));
          time += 0.016;
        }
      }

      frame(0);
      final egg = world.eggOf('me')!;
      final shell = walk(egg).firstWhere((o) => o.name == 'egg-shell');
      final spot = walk(world.scene).firstWhere((o) => o.name == 'egg-shadow');
      expect(shell.castShadow, isTrue, reason: 'on the ground, the sun casts');
      frame(2.5);
      expect(shell.castShadow, isFalse,
          reason: 'aloft, its sun shadow lands far off: out');
      expect(spot.material!.opacity, greaterThan(0.4),
          reason: 'the spot below reads where it will come down');
      frame(0);
      expect(shell.castShadow, isTrue);
    });

    test('a waiting egg is drawn as the ghost it is, a dashed ring at its foot',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      var time = 0.0;
      void frame({required bool waiting}) {
        for (var i = 0; i < 3; i++) {
          world.applySnapshot(PuttWorldFrame(time: time, eggs: [
            eggAt(const Vec2(10, 10), playerId: 'maya', waiting: waiting),
          ]));
          time += 0.016;
        }
      }

      frame(waiting: true);
      final egg = world.eggOf('maya')!;
      final shell = walk(egg).firstWhere((o) => o.name == 'egg-shell');
      final ring =
          walk(world.scene).firstWhere((o) => o.name == 'egg-wait-ring');
      expect(shell.material!.opacity, lessThanOrEqualTo(0.55));
      expect(shell.material!.opacity, greaterThan(0.3), reason: 'still there');
      expect(ring.visible, isTrue);
      // Putted: solid again, no ring.
      frame(waiting: false);
      expect(shell.material!.opacity, closeTo(1, 1e-9));
      expect(ring.visible, isFalse);
    });

    test('a flying egg leaves a wisp of air behind it, at its height', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      var time = 0.0;
      // Across the green in the air: up a unit and a half, moving fast.
      for (var i = 0; i < 12; i++) {
        world.applySnapshot(PuttWorldFrame(time: time, eggs: [
          PuttWorldEgg(
            playerId: 'me',
            position: Vec2(14 + i * 0.12, 12),
            velocity: const Vec2(7, 0),
            tint: PuttPalette.tintForIndex(0),
            radius: 0.45,
            air: 1.5,
          ),
        ]));
        time += 1 / 60;
      }
      world.scene.updateMatrixWorld(true);
      final puffs = walk(world.scene)
          .where((o) => o.name == 'egg-trail-puff' && o.visible)
          .toList();
      expect(puffs, isNotEmpty, reason: 'the flight reads as one');
      for (final puff in puffs) {
        expect(puff.localToWorld(tjs.Vector3(0, 0, 0)).y, greaterThan(1),
            reason: 'up in the air with the egg, not on the turf');
      }
    });

    test("an egg flying over a pond casts its shadow on the water's sheet", () {
      final world = builtWorld();
      addTearDown(world.dispose);
      // Over the round pond at (12, 20), a unit and a half up.
      world.applySnapshot(PuttWorldFrame(time: 0, eggs: [
        eggAt(const Vec2(12, 20), height: 1.5),
      ]));
      world.scene.updateMatrixWorld(true);
      double worldY(tjs.Object3D object) =>
          object.localToWorld(tjs.Vector3(0, 0, 0)).y;
      final shadow =
          walk(world.scene).firstWhere((o) => o.name == 'egg-shadow');
      final sheets =
          walk(world.scene).where((o) => o.name == 'water-sheet').toList();
      expect(sheets, isNotEmpty);
      final highest = sheets.map(worldY).reduce(math.max);
      expect(worldY(shadow), greaterThan(highest),
          reason: 'over the sheet, not under it on the bed');
    });

    test("an egg passing through the viewer's fades aside at once", () {
      final world = builtWorld();
      addTearDown(world.dispose);
      const mineAt = Vec2(10, 10);
      world.applySnapshot(
          PuttWorldFrame(time: 0, eggs: [eggAt(mineAt, mine: true)]));
      // Half an egg beyond mine, away from the camera: not in front of it
      // on the screen, but inside it on the ground (a ghost going through).
      final eye = world.camera.position;
      final away = Vec2(mineAt.x - eye.x, mineAt.y - eye.z);
      final through = mineAt + away * (0.4 / away.length);
      var time = 0.016;
      // The frame that sees it inside mine, and the next.
      for (var i = 0; i < 2; i++) {
        world.applySnapshot(PuttWorldFrame(time: time, eggs: [
          eggAt(mineAt, mine: true),
          eggAt(through, playerId: 'through', velocity: const Vec2(4, 0)),
        ]));
        time += 0.016;
      }
      final shell = walk(world.eggOf('through')!)
          .firstWhere((o) => o.name == 'egg-shell')
          .material!;
      expect(shell.opacity, lessThan(0.45),
          reason: 'within a tenth of a second');
    });

    test('the nest shimmers while an egg carries a magnet', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final shimmer =
          walk(world.scene).firstWhere((o) => o.name == 'cast-magnet');
      var time = 0.0;
      void frame({required bool magnet}) {
        world.applySnapshot(PuttWorldFrame(
            time: time, eggs: [eggAt(const Vec2(5, 9), magnet: magnet)]));
        time += 0.016;
      }

      frame(magnet: false);
      expect(shimmer.visible, isFalse);
      for (var i = 0; i < 20; i++) {
        frame(magnet: true);
      }
      expect(shimmer.visible, isTrue);
      expect(shimmer.position.x, closeTo(dressing.nest.position.x, 1e-9));
      expect(shimmer.position.z, closeTo(dressing.nest.position.y, 1e-9));
      final ring = shimmer.children.firstWhere((c) => c.name == 'magnet-ring');
      expect(ring.material!.opacity, greaterThan(0.3));
      for (var i = 0; i < 80; i++) {
        frame(magnet: false);
      }
      expect(shimmer.visible, isFalse,
          reason: 'it fades once the pull is over');
    });

    test('a ring with a reach spreads no further, near or far', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final root = world.scene.children.firstWhere((c) => c.name == 'fx');
      world.applySnapshot(const PuttWorldFrame(time: 0, fxs: [
        PuttWorldFx(
            kind: PuttWorldFxKind.ring,
            at: Vec2(10, 10),
            progress: 0.95,
            size: 2.4,
            reach: 0.8),
        PuttWorldFx(
            kind: PuttWorldFxKind.ring,
            at: Vec2(14, 10),
            progress: 0.95,
            size: 2.4),
      ]));
      final shown =
          root.children.where((c) => c.name == 'fx-ring' && c.visible).toList();
      expect(shown, hasLength(2));
      final radii = shown.map((ring) => ring.scale.x).toList()..sort();
      expect(radii.first, closeTo(0.8, 1e-6), reason: 'held to its reach');
      expect(radii.last, greaterThan(3), reason: 'the other spreads');
    });

    test("the casts' particles draw from their own pools", () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final root = world.scene.children.firstWhere((c) => c.name == 'fx');
      int shown(String name) =>
          root.children.where((c) => c.name == name && c.visible).length;
      const at = Vec2(10, 10);
      world.applySnapshot(const PuttWorldFrame(time: 0, fxs: [
        PuttWorldFx(
            kind: PuttWorldFxKind.kernel,
            at: at,
            progress: 0.3,
            size: 0.5,
            height: 2),
        PuttWorldFx(
            kind: PuttWorldFxKind.streak,
            at: at,
            toward: Vec2(10, 12),
            progress: 0.5,
            size: 0.6),
        PuttWorldFx(
            kind: PuttWorldFxKind.steam, at: at, progress: 0.4, size: 0.4),
        PuttWorldFx(
            kind: PuttWorldFxKind.swirl, at: at, progress: 0.2, size: 0.3),
        PuttWorldFx(
            kind: PuttWorldFxKind.glint, at: at, progress: 0.5, size: 0.4),
        PuttWorldFx(
            kind: PuttWorldFxKind.shard,
            at: at,
            progress: 0.2,
            size: 0.25,
            height: 0.8),
        PuttWorldFx(
            kind: PuttWorldFxKind.feather,
            at: at,
            progress: 0.3,
            size: 0.45,
            height: 1.2),
      ]));
      expect(shown('fx-kernel'), 1, reason: 'kernels: their own drawing');
      expect(shown('fx-paper'), 2, reason: 'shards and feathers: paper');
      expect(shown('fx-streak'), 1, reason: 'the wind: its own line');
      expect(shown('fx'), 3, reason: 'steam, swirl, glint: soft');
      final kernel =
          root.children.firstWhere((c) => c.name == 'fx-kernel' && c.visible);
      expect(kernel.position.y, closeTo(2, 1e-9), reason: 'up in the air');
      final soft = root.children.firstWhere((c) => c.name == 'fx');
      expect(kernel.material!.map, isNotNull);
      expect(kernel.material!.map, isNot(same(soft.material!.map)),
          reason: 'no sprite ever changes its map: each pool keeps its own');
      final streak =
          root.children.firstWhere((c) => c.name == 'fx-streak' && c.visible);
      expect(streak.scale.x, greaterThan(streak.scale.y * 6),
          reason: 'the wind: long and thin');
      // The pools skip the matrix work while hidden: a shown sprite is
      // still drawn where it stands.
      world.scene.updateMatrixWorld();
      for (final sprite in [kernel, streak]) {
        final drawn = tjs.Vector3().setFromMatrixPosition(sprite.matrixWorld);
        expect(drawn.x, closeTo(sprite.position.x, 1e-6));
        expect(drawn.y, closeTo(sprite.position.y, 1e-6));
        expect(drawn.z, closeTo(sprite.position.z, 1e-6));
      }

      world.applySnapshot(const PuttWorldFrame(time: 0.016));
      expect(
          shown('fx-kernel') +
              shown('fx-paper') +
              shown('fx-streak') +
              shown('fx'),
          0);
    });
  });

  test("a traced pond's foam is one ribbon along its shore", () {
    final world = builtWorld();
    addTearDown(world.dispose);
    final foam =
        walk(world.scene).where((o) => o.name == 'water-foam').toList();
    expect(foam, hasLength(1),
        reason: 'the triangle pond; circles and rects paint their own');
    const corners = [Vec2(33, 3), Vec2(38, 3), Vec2(38, 7)];
    final centre = Vec2((33 + 38 + 38) / 3, (3 + 3 + 7) / 3);
    double toShore(Vec2 p) {
      var best = double.infinity;
      for (var i = 0; i < corners.length; i++) {
        final a = corners[i];
        final b = corners[(i + 1) % corners.length];
        final ab = b - a;
        final t = ((p - a).dot(ab) / ab.dot(ab)).clamp(0.0, 1.0);
        best = math.min(best, (a + ab * t - p).length);
      }
      return best;
    }

    final pond = dressing.water.whereType<WaterPolygon>().single;
    final geometry = foam.single.geometry!;
    final position = geometry.attributes['position'] as tjs.BufferAttribute;
    final uv = geometry.attributes['uv'] as tjs.BufferAttribute;
    expect(position.count, greaterThan(20));
    var deep = 0;
    var inner = 0;
    for (var i = 0; i < position.count; i++) {
      final p = Vec2(centre.x + position.getX(i)!.toDouble(),
          centre.y - position.getY(i)!.toDouble());
      if (uv.getY(i)! < 0.5) {
        expect(toShore(p), lessThan(0.03), reason: 'its edge on the shore');
      } else {
        inner++;
        expect(pond.contains(p) || toShore(p) < 0.01, isTrue,
            reason: 'its inner side on the water');
        if (toShore(p) > 0.15) deep++;
      }
    }
    // A band's width in, but where a sharp corner narrows it.
    expect(deep / inner, greaterThan(0.85));
  });

  group("the hens' paths", () {
    /// A green with [obstacles] walking it, flat unless [hills], with
    /// [water] in it.
    HoleDef yard(
            {required List<MovingObstacle> obstacles,
            List<WaterShape> water = const [],
            List<Hill> hills = const []}) =>
        HoleDef(
          id: 'yard',
          par: 3,
          tee: const Vec2(2, 2),
          nest: Nest(const Vec2(28, 18), 0.9),
          bounds: Rect(Vec2.zero, Vec2(30, 20)),
          walls: [
            WallSegment(Vec2.zero, Vec2(30, 0)),
            WallSegment(Vec2(30, 0), Vec2(30, 20)),
            WallSegment(Vec2(30, 20), Vec2(0, 20)),
            WallSegment(Vec2(0, 20), Vec2.zero),
          ],
          obstacles: obstacles,
          water: water,
          hills: hills,
        );

    /// The world's hen path mesh for [hole], or null when it has none.
    tjs.Mesh? pathsOf(HoleDef hole) {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(hole, eggRadius: 0.45);
      final group = world.holeGroup('hen-paths');
      if (group == null) return null;
      return group.children.single as tjs.Mesh;
    }

    List<tjs.Vector3> pointsOf(tjs.Mesh mesh) {
      final position =
          mesh.geometry!.attributes['position'] as tjs.BufferAttribute;
      return [
        for (var i = 0; i < position.count; i++)
          tjs.Vector3(position.getX(i)!.toDouble(),
              position.getY(i)!.toDouble(), position.getZ(i)!.toDouble()),
      ];
    }

    // The flat green's two heights: the band, and the prints over it.
    bool isPrint(tjs.Vector3 p) => (p.y - 0.016).abs() < 1e-6;
    bool isBand(tjs.Vector3 p) => (p.y - 0.012).abs() < 1e-6;

    test('a pacing hen wears a band along her leg, prints where she waits', () {
      final mesh = pathsOf(dressing)!;
      expect(mesh.name, 'hen-paths');
      final points = pointsOf(mesh);
      final band = points.where(isBand).toList();
      final prints = points.where(isPrint).toList();
      expect(band.length + prints.length, points.length);
      // From a little before her first stop to a little past her second,
      // about a hen wide (radius 1.1) round her line.
      final xs = band.map((p) => p.x);
      expect(xs.reduce(math.min), closeTo(20 - 0.55, 0.01));
      expect(xs.reduce(math.max), closeTo(26 + 0.55, 0.01));
      for (final p in band) {
        expect((p.z - 14).abs(),
            inInclusiveRange(1.1 * 0.75 * 0.7, 1.1 * 0.75 * 1.3),
            reason: 'the edges lie a hen wide of the line');
      }
      // She waits at both stops: a few three-toed prints at each.
      bool near(tjs.Vector3 p, Vec2 stop) =>
          Vec2(p.x, p.z).distanceTo(stop) < 1.1;
      final atFirst = prints.where((p) => near(p, const Vec2(20, 14)));
      final atSecond = prints.where((p) => near(p, const Vec2(26, 14)));
      expect(atFirst.length, greaterThanOrEqualTo(4 * 3 * 3));
      expect(atSecond.length, greaterThanOrEqualTo(4 * 3 * 3));
      expect(prints.length % 9, 0, reason: 'three toes, a triangle each');
    });

    test('lies under the eggs and the aim, one mesh for the hole', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      world.applySnapshot(PuttWorldFrame(
        time: 0,
        eggs: [eggAt(const Vec2(10, 10), mine: true)],
        aim: const PuttWorldAim(
            origin: Vec2(10, 10),
            angle: 0,
            power: 0.6,
            dragLength: 3,
            eggRadius: 0.45),
      ));
      final paths = world.holeGroup('hen-paths')!.children;
      expect(paths, hasLength(1), reason: 'one draw for every hen');
      final mesh = paths.single as tjs.Mesh;
      final material = mesh.material!;
      expect(material.depthWrite, isFalse);
      expect(material.transparent, isTrue);
      expect(material.opacity, lessThanOrEqualTo(0.5),
          reason: 'worn grass, not a road');
      final aim = walk(world.scene)
          .where((o) => o.name.startsWith('aim-') && o is tjs.Mesh)
          .toList();
      expect(aim, isNotEmpty);
      for (final piece in aim) {
        expect(mesh.renderOrder, lessThan(piece.renderOrder),
            reason: '${piece.name} draws over the path');
      }
      final shadow =
          walk(world.scene).firstWhere((o) => o.name == 'egg-shadow');
      expect(mesh.renderOrder, lessThan(shadow.renderOrder));
    });

    test('a walk round three stops or more closes its loop, no prints', () {
      const stops = [Vec2(6, 5), Vec2(24, 5), Vec2(24, 15), Vec2(6, 15)];
      final mesh = pathsOf(yard(obstacles: const [
        MovingObstacle(id: 'loop', radius: 1, stops: [
          ObstacleStop(Vec2(6, 5)),
          ObstacleStop(Vec2(24, 5)),
          ObstacleStop(Vec2(24, 15)),
          ObstacleStop(Vec2(6, 15)),
        ]),
      ]))!;
      final points = pointsOf(mesh);
      expect(points.where(isPrint), isEmpty, reason: 'she never stops');
      // Every leg is worn, the closing one (back to the first) too.
      for (var i = 0; i < stops.length; i++) {
        final middle = stops[i].lerp(stops[(i + 1) % stops.length], 0.5);
        expect(
            points.any((p) => Vec2(p.x, p.z).distanceTo(middle) < 1.3), isTrue,
            reason: 'leg $i');
      }
      // A loop has no ends to fade: every vertex at the band's middle u.
      final uv = mesh.geometry!.attributes['uv'] as tjs.BufferAttribute;
      for (var i = 0; i < uv.count; i++) {
        expect(uv.getX(i), closeTo(0.5, 1e-6));
      }
    });

    test('hens sharing a beat wear it once', () {
      MovingObstacle hen(String id, int shift) {
        const walk = [Vec2(6, 5), Vec2(24, 5), Vec2(24, 15), Vec2(6, 15)];
        return MovingObstacle(id: id, radius: 1, stops: [
          for (var i = 0; i < walk.length; i++)
            ObstacleStop(walk[(i + shift) % walk.length]),
        ]);
      }

      final one = pointsOf(pathsOf(yard(obstacles: [hen('a', 0)]))!).length;
      final three = pointsOf(pathsOf(
              yard(obstacles: [hen('a', 0), hen('b', 1), hen('c', 2)]))!)
          .length;
      expect(three, one);
    });

    test('no path on water: the band breaks at the pond, a swimmer has none',
        () {
      final pond = WaterRect(Rect(Vec2(12, 6), Vec2(16, 14)));
      final mesh = pathsOf(yard(water: [
        pond
      ], obstacles: const [
        MovingObstacle(id: 'hen', radius: 1, stops: [
          ObstacleStop(Vec2(4, 10), dwellSeconds: 1),
          ObstacleStop(Vec2(26, 10), dwellSeconds: 1),
        ]),
      ]))!;
      final points = pointsOf(mesh);
      expect(points.where((p) => p.x > 4 && p.x < 12), isNotEmpty);
      expect(points.where((p) => p.x > 16 && p.x < 26), isNotEmpty);
      expect(points.where((p) => p.x > 12 && p.x < 16), isEmpty,
          reason: 'nothing worn over the water');
      // Both stretches fade where they meet the pond (and at the far ends).
      final uv = mesh.geometry!.attributes['uv'] as tjs.BufferAttribute;
      final ends = [
        for (var i = 0; i < uv.count; i++)
          if (uv.getX(i)! < 0.01 || uv.getX(i)! > 0.99) points[i].x,
      ];
      expect(ends.where((x) => (x - 12).abs() < 0.5), isNotEmpty);
      expect(ends.where((x) => (x - 16).abs() < 0.5), isNotEmpty);

      // The Pond's ducks swim: no path, no prints.
      expect(
          pathsOf(yard(water: [
            pond
          ], obstacles: const [
            MovingObstacle(id: 'pond_duck', radius: 1.3, stops: [
              ObstacleStop(Vec2(13, 7), dwellSeconds: 1.5),
              ObstacleStop(Vec2(15, 13), dwellSeconds: 1.5),
            ]),
          ])),
          isNull);
      // Nor does a hole without hens.
      expect(pathsOf(yard(obstacles: const [])), isNull);
    });

    test('lies on the hills it crosses', () {
      final hole = yard(hills: const [
        Hill.mound(Vec2(15, 10), height: 1.2, top: 0.6, skirt: 3),
      ], obstacles: const [
        MovingObstacle(id: 'hen', radius: 1, stops: [
          ObstacleStop(Vec2(6, 10), dwellSeconds: 1),
          ObstacleStop(Vec2(24, 10)),
        ]),
      ]);
      final points = pointsOf(pathsOf(hole)!);
      var climbed = 0.0;
      for (final p in points) {
        final ground = hole.groundHeightAt(Vec2(p.x, p.z));
        final lift = p.y - ground;
        expect(lift, anyOf(closeTo(0.012, 1e-5), closeTo(0.016, 1e-5)),
            reason: 'on the turf at (${p.x}, ${p.z})');
        climbed = math.max(climbed, p.y);
      }
      expect(climbed, greaterThan(1.0), reason: 'up and over the mound');
    });
  });

  group('the birds', () {
    /// The vertices of [mesh] in its own frame.
    List<tjs.Vector3> pointsOf(tjs.Object3D mesh) {
      final position =
          mesh.geometry!.attributes['position'] as tjs.BufferAttribute;
      return [
        for (var i = 0; i < position.count; i++)
          tjs.Vector3(position.getX(i)!.toDouble(),
              position.getY(i)!.toDouble(), position.getZ(i)!.toDouble()),
      ];
    }

    /// A foot's vertices as (ahead, side) about its ankle: three toes reach
    /// out past [reach] (straight on and splayed either way) and a fourth
    /// past [back] behind.
    void expectToes(List<(double, double)> foot,
        {required double reach, required double back}) {
      final ahead = [
        for (final (a, s) in foot)
          if (math.sqrt(a * a + s * s) > reach) math.atan2(s, a),
      ];
      expect(ahead.any((angle) => angle.abs() < 0.2), isTrue,
          reason: 'the middle toe');
      expect(ahead.any((angle) => angle > 0.4 && angle < 0.8), isTrue,
          reason: 'a toe splayed one way');
      expect(ahead.any((angle) => angle < -0.4 && angle > -0.8), isTrue,
          reason: 'and one the other');
      expect(
          foot.any((p) =>
              math.sqrt(p.$1 * p.$1 + p.$2 * p.$2) > back &&
              math.atan2(p.$2, p.$1).abs() > 2.6),
          isTrue,
          reason: 'the short toe behind');
    }

    tjs.Object3D hostOf(PuttWorld3D world) =>
        walk(world.holeGroup('scenery')!).firstWhere((o) => o.name == 'host');

    test('the host stands on two scaly legs, three toes ahead and one behind',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final body = walk(hostOf(world)).firstWhere((o) => o.name == 'host-body');
      // His own units: the ground at y = 0, forward +x, his sides along z.
      final points = pointsOf(body);
      final shanks = [
        for (final p in points)
          if (p.y > 0.8 && p.y < 1.2) p,
      ];
      expect(shanks, isNotEmpty);
      expect(shanks.where((p) => p.z.abs() < 0.5), isEmpty,
          reason: 'two legs, not one post');
      for (final side in [-1.0, 1.0]) {
        // The ankle: the shank's middle just over the foot.
        final low = [
          for (final p in points)
            if (p.y > 0.42 && p.y < 0.6 && p.z * side > 0) p,
        ];
        expect(low, isNotEmpty, reason: 'a leg on each side');
        final ankleX = low.map((p) => p.x).reduce((a, b) => a + b) / low.length;
        final ankleZ = low.map((p) => p.z).reduce((a, b) => a + b) / low.length;
        expectToes([
          for (final p in points)
            if (p.y < 0.32 && p.z * side > 0) (p.x - ankleX, p.z - ankleZ),
        ], reach: 0.65, back: 0.4);
      }
      // The scales: bands of two yellow-oranges down each shank (between
      // the spur and the drumstick nothing else stands there).
      final colors = body.geometry!.attributes['color'] as tjs.BufferAttribute;
      final ratios = <double>{};
      for (var i = 0; i < colors.count; i++) {
        if (points[i].y < 1.05 || points[i].y > 1.6) continue;
        final r = colors.getX(i)!.toDouble();
        final g = colors.getY(i)!.toDouble();
        final b = colors.getZ(i)!.toDouble();
        expect(g / r, lessThan(0.5), reason: 'yellow-orange');
        expect(b / r, lessThan(0.1), reason: 'yellow-orange');
        ratios.add((g / r * 100).roundToDouble());
      }
      expect(ratios.reduce(math.max) - ratios.reduce(math.min), greaterThan(5),
          reason: 'banded: two tones, not one');
    });

    test('the host breathes, and turns to the camera while the hole opens', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final host = hostOf(world);
      final head = walk(host).firstWhere((o) => o.name == 'host-head');
      final breath = walk(host).firstWhere((o) => o.name == 'host-breath');
      // The camera where the sweep sets off: low over the nest, turned off
      // to the side, well round from where he faces.
      world.rig.aimAt(
          yaw: math.pi + 0.55,
          pitchDeg: 15,
          distance: world.rig.overviewDistance * 0.92,
          target: dressing.nest.position);
      // My egg at rest out on the green, which he watches otherwise.
      final egg = eggAt(const Vec2(30, 13), mine: true);
      var time = 0.0;
      final swells = <double>[];
      void run(double seconds, {required bool opening}) {
        for (var t = 0.0; t < seconds; t += 1 / 60) {
          world.applySnapshot(
              PuttWorldFrame(time: time, eggs: [egg], opening: opening));
          swells.add(breath.scale.x);
          time += 1 / 60;
        }
        world.scene.updateMatrixWorld(true);
      }

      /// Where his beak points, from his head.
      (tjs.Vector3, tjs.Vector3) look() {
        final at = head.localToWorld(tjs.Vector3(0, 0, 0));
        final ahead = head.localToWorld(tjs.Vector3(1, 0, 0))..sub(at);
        return (at, ahead);
      }

      /// How far, on the ground, he looks off [target] (radians).
      double offFrom(tjs.Vector3 target) {
        final (at, ahead) = look();
        final to = target.clone()..sub(at);
        final turn =
            (math.atan2(ahead.z, ahead.x) - math.atan2(to.z, to.x)).abs() %
                (2 * math.pi);
        return math.min(turn, 2 * math.pi - turn);
      }

      run(2.5, opening: true);
      expect(offFrom(world.camera.position), lessThan(0.25),
          reason: 'he looks round at the camera, his body coming too');
      expect(look().$2.y, greaterThan(0), reason: 'up at it');
      run(2.5, opening: false);
      expect(offFrom(tjs.Vector3(30, 0, 13)), lessThan(0.5),
          reason: 'then back to the egg in play');
      expect(offFrom(world.camera.position), greaterThan(0.6));
      expect(look().$2.y, lessThan(0), reason: 'down at the green');
      // His breath: his body swells about two per cent, and back.
      final swell = swells.reduce(math.max) - swells.reduce(math.min);
      expect(swell, inInclusiveRange(0.015, 0.025));
    });

    test('the host is inked all over, wings too', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final host = hostOf(world);
      final meshes = walk(host).where((o) => o.material != null).toList();
      expect(
          meshes
              .where((o) => o.name.endsWith('-outline'))
              .map((o) => o.name)
              .toSet(),
          {
            'host-body-outline',
            'host-wing-feathers-outline',
            'host-face-outline',
            // His light build for when he stands small, inked the same.
            'host-body-light-outline',
            'host-wing-feathers-light-outline',
            'host-face-light-outline',
          },
          reason: 'inked all over, wings too');
    });

    test('the host never leaves the farm, however the camera moves', () {
      // He used to pop out of the way whenever his head landed under the
      // HUD's top band or the camera came "near" him, and every glide
      // crossed those lines again: he flickered in and out all through a
      // hole. He is scenery now, and the HUD's panels are opaque.
      final world = builtWorld();
      addTearDown(world.dispose);
      final host = hostOf(world);
      final spot = Vec2(host.position.x, host.position.z);
      final nest = dressing.nest.position;
      final tee = dressing.tee;
      var time = 0.0;
      var flips = 0;
      var was = host.visible;
      // The framings a hole goes through: the opening's sweep, the tee,
      // the nest, the whole hole, and back in close.
      for (final (target, pitch, distance) in [
        (nest, 15.0, 30.0),
        (nest, 22.0, 24.0),
        (tee, 34.0, 26.0),
        (spot, 72.0, 12.0),
        (nest, 34.0, 14.0),
        (nest, 28.0, 12.5),
        (Vec2(20, 13), 34.0, 40.0),
        (tee, 34.0, 20.0),
      ]) {
        world.rig.aimAt(target: target, pitchDeg: pitch, distance: distance);
        for (var i = 0; i < 30; i++) {
          world.applySnapshot(PuttWorldFrame(time: time));
          time += 1 / 60;
          if (host.visible != was) {
            flips++;
            was = host.visible;
          }
        }
      }
      expect(flips, 0, reason: 'no pop in or out, whatever the camera does');
      expect(host.visible, isTrue);
    });

    test('the host stands light while small on the screen, in full up close',
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final host = hostOf(world);
      final spot = Vec2(host.position.x, host.position.z);
      List<tjs.Object3D> named(String name) =>
          walk(host).where((o) => o.name == name).toList();
      bool shown(String name) =>
          named(name).isNotEmpty && named(name).every((o) => o.visible);
      var time = 0.0;
      void hold(double distance) {
        world.rig.aimAt(target: spot, pitchDeg: 30, distance: distance);
        for (var i = 0; i < 10; i++) {
          world.applySnapshot(PuttWorldFrame(time: time));
          time += 1 / 60;
        }
      }

      // Every part has its light build, with its own ink.
      for (final part in ['host-body', 'host-face', 'host-wing-feathers']) {
        expect(named('$part-light'), isNotEmpty, reason: part);
      }
      int vertices(bool light) => walk(host)
              .where((o) =>
                  o.geometry != null &&
                  o.name.startsWith('host-') &&
                  o.name.contains('-light') == light)
              .fold(0, (sum, o) {
            final g = o.geometry!;
            return sum +
                (g.index?.count ?? g.attributes['position'].count as int);
          });
      expect(vertices(true), lessThan(vertices(false) * 0.45),
          reason: 'under half the vertices');

      hold(90);
      expect(shown('host-body-light'), isTrue, reason: 'small: light');
      expect(shown('host-face-light'), isTrue);
      expect(named('host-body').single.visible, isFalse);
      hold(10);
      expect(shown('host-body'), isTrue, reason: 'up close: in full');
      expect(shown('host-wing-feathers'), isTrue);
      expect(named('host-body-light').single.visible, isFalse);
    });

    test('the host stays put while the camera wavers at the HUD line', () {
      // The line his head used to cross: the HUD's top band. Wavering
      // across it left him popping in and out; now it moves nothing.
      final world = builtWorld();
      addTearDown(world.dispose);
      final host = hostOf(world);
      final spot = Vec2(host.position.x, host.position.z);
      var time = 0.0;
      void hold(double pitchDeg) {
        world.rig.aimAt(target: spot, pitchDeg: pitchDeg, distance: 30);
        for (var i = 0; i < 20; i++) {
          world.applySnapshot(PuttWorldFrame(time: time));
          time += 1 / 60;
        }
      }

      for (final pitch in [72.0, 54.5, 40.0, 60.0, 72.0]) {
        hold(pitch);
        expect(host.visible, isTrue, reason: 'pitch $pitch');
      }
    });

    test("the hen's legs step with her walk, the planted foot on the ground",
        () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final hen = world.holeGroup('hens')!.children.first;
      final legs = hen.children.where((o) => o.name == 'hen-leg').toList();
      expect(legs, hasLength(2));
      final feet = [
        for (final leg in legs)
          walk(leg).firstWhere((o) => o.name == 'hen-foot'),
      ];
      const r = 1.1;
      // Her own toes, like the host's: in her hip's frame forward is +z.
      for (final foot in feet) {
        final points = pointsOf(foot);
        final low = [
          for (final p in points)
            if (p.y < -r * 0.45 && p.y > -r * 0.55) p,
        ];
        final ankleZ = low.map((p) => p.z).reduce((a, b) => a + b) / low.length;
        final ankleX = low.map((p) => p.x).reduce((a, b) => a + b) / low.length;
        expectToes([
          for (final p in points)
            if (p.y < -r * 0.5) (p.z - ankleZ, p.x - ankleX),
        ], reach: r * 0.25, back: r * 0.14);
      }
      double lowest(tjs.Object3D foot) {
        var low = double.infinity;
        for (final p in pointsOf(foot)) {
          low = math.min(low, p.applyMatrix4(foot.matrixWorld).y);
        }
        return low;
      }

      var time = 0.0;
      var phase = 0.0;
      final lifted = [false, false];
      for (var i = 0; i < 90; i++) {
        // Walking east along her path, the waddle clock running as the
        // game's does (its ticks times 0.12, 120 a second).
        world.applySnapshot(PuttWorldFrame(time: time, hens: [
          PuttWorldHen(
              position: Vec2(20 + i * 0.03, 14),
              radius: r,
              phase: phase,
              heading: const Vec2(1, 0)),
        ]));
        world.scene.updateMatrixWorld(true);
        final lows = [for (final foot in feet) lowest(foot)];
        expect(math.min(lows[0], lows[1]), closeTo(0, r * 0.02),
            reason: 'a foot planted on the ground');
        if (i > 0) {
          expect(legs[0].rotation.x, closeTo(-legs[1].rotation.x, 1e-9),
              reason: 'the legs swing opposite');
          for (var k = 0; k < 2; k++) {
            if (lows[k] > r * 0.06) lifted[k] = true;
          }
        }
        time += 1 / 60;
        phase += 14.4 / 60;
      }
      expect(lifted, [true, true], reason: 'each foot lifts as it swings');
    });

    test('every part of the hen pops out of a close-up with her, legs too', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final hen = world.holeGroup('hens')!.children.first;
      final meshes = walk(hen).where((o) => o.material != null).toList();
      expect(meshes.where((o) => o.name == 'hen-foot'), hasLength(2));
      expect(meshes.where((o) => o.name == 'hen-foot-outline'), hasLength(2),
          reason: 'her legs are inked too');
      for (final mesh in meshes) {
        expect(mesh.material!.transparent, isTrue,
            reason: '${mesh.name}: a fade only moves a uniform');
      }
      const walking = PuttWorldHen(
          position: Vec2(20, 14), radius: 1.1, phase: 0, heading: Vec2(1, 0));
      var time = 0.0;
      void frames(int count, {required bool closeUp}) {
        for (var i = 0; i < count; i++) {
          world.applySnapshot(PuttWorldFrame(
              time: time, hens: const [walking], closeUp: closeUp));
          time += 0.016;
        }
      }

      frames(14, closeUp: true);
      expect(hen.visible, isFalse);
      for (final mesh in meshes) {
        expect(mesh.material!.opacity, lessThan(0.05), reason: mesh.name);
      }
      expect(walk(hen).where((o) => o.castShadow), isEmpty,
          reason: 'no shadow of a hen who is not there');
      frames(14, closeUp: false);
      expect(hen.visible, isTrue);
      for (final mesh in meshes) {
        expect(mesh.material!.opacity, 1, reason: mesh.name);
      }
      expect(
          meshes.where((o) => o.name == 'hen-foot').every((o) => o.castShadow),
          isTrue,
          reason: 'her feet cast their shadows again');
    });
  });

  group("the courses' props and the tees' signs", () {
    // Every hole of every course, built once with its number, read and let
    // go: the props its farm stood, and the sign beside its tee.
    final built = <_BuiltHole>[];
    setUpAll(() {
      for (final course in sunnySidePuttCourses) {
        for (var i = 0; i < course.holes.length; i++) {
          final hole = course.holes[i].hole;
          final world = PuttWorld3D(viewport: const ui.Size(800, 600));
          world.buildHole(hole, eggRadius: 0.45, label: '${i + 1}');
          final farm = walk(world.holeGroup('scenery')!)
              .firstWhere((object) => object.name == 'farm');
          final signs = walk(world.holeGroup('tee')!)
              .where((object) => object.name == 'tee-sign')
              .toList();
          final sign = signs.isEmpty ? null : signs.single;
          final face = sign?.children
              .where((object) => object.name == 'tee-sign-face')
              .firstOrNull;
          final nest = world.holeGroup('nest')!.children.single;
          final floor = walk(nest).firstWhere((o) => o.name == 'nest-cup');
          final meadow = walk(farm).firstWhere((o) => o.name == 'meadow');
          built.add(_BuiltHole(
            cupClearance:
                nest.position.y + floor.position.y - meadow.position.y,
            course: course.id,
            hole: hole,
            number: '${i + 1}',
            props: (farm.userData['props'] as List)
                .cast<(String, Vec2, double)>()
                .toList(),
            plants: (farm.userData['plants'] as List)
                .cast<(String, Vec2, double)>()
                .toList(),
            bedPlants: (farm.userData['bed plants'] as List)
                .cast<(String, Vec2, double)>()
                .toList(),
            plantVertices: farm.userData['plant vertices'] as int,
            meshes: [
              for (final object in walk(farm))
                if (object is tjs.Mesh && object.name.startsWith('farm-'))
                  object.name,
            ],
            signAt:
                sign == null ? null : Vec2(sign.position.x, sign.position.z),
            signNumber: sign?.userData['number'],
            signPainted: face?.material?.map != null,
            henPaths: world.holeGroup('hen-paths') != null,
          ));
          world.dispose();
        }
      }
    });

    const expected = {
      'the_coop': {'sunflower': 10, 'trough': 1, 'feed sacks': 1},
      'the_corn_maze': {'pumpkin': 8, 'corn crib': 1},
      'the_pond': {'rowboat': 1, 'lily pad': 6},
      'the_farm_road': {
        'egg crossing sign': 1,
        'chevron sign': 1,
        'milk stand': 1,
      },
      'the_barn': {'lantern post': 2, 'hay wagon': 1},
    };

    test('the meadow stays below all 30 cup floors, including hollows', () {
      expect(built, hasLength(30));
      for (final entry in built) {
        expect(entry.cupClearance, greaterThan(0.05), reason: entry.hole.id);
      }
    });

    test("every hole a hen walks wears her path; the Pond's ducks none", () {
      expect(built, hasLength(30));
      var worn = 0;
      for (final entry in built) {
        final walks = entry.hole.obstacles.any((o) => !o.id.contains('duck'));
        expect(entry.henPaths, walks, reason: entry.hole.id);
        if (entry.henPaths) worn++;
      }
      expect(worn, greaterThanOrEqualTo(6));
    });

    test('every course stands its own props, and none of another course', () {
      expect(built, hasLength(30));
      for (final entry in built) {
        final wanted = expected[entry.course]!;
        for (final MapEntry(key: name, value: least) in wanted.entries) {
          expect(entry.props.where((prop) => prop.$1 == name).length,
              greaterThanOrEqualTo(least),
              reason: '${entry.hole.id}: $name');
        }
        final others = {
          for (final other in expected.entries)
            if (other.key != entry.course) ...other.value.keys,
        };
        expect(entry.props.where((prop) => others.contains(prop.$1)), isEmpty,
            reason: entry.hole.id);
      }
    });

    test('the props stand off the table, never on the camera side', () {
      for (final entry in built) {
        final bounds = entry.hole.bounds;
        for (final (name, at, radius) in entry.props) {
          expect(at.y + radius, lessThanOrEqualTo(bounds.max.y + 1e-9),
              reason: '${entry.hole.id}: the $name on the camera side');
          final dx =
              math.max(math.max(bounds.min.x - at.x, at.x - bounds.max.x), 0.0);
          final dz =
              math.max(math.max(bounds.min.y - at.y, at.y - bounds.max.y), 0.0);
          expect(math.sqrt(dx * dx + dz * dz), greaterThan(radius + 1),
              reason: '${entry.hole.id}: the $name on the table');
        }
      }
    });

    // The plants each course grows: on every hole, and somewhere on the
    // course.
    const everyHole = {
      'the_coop': {'boxwood', 'hydrangea'},
      'the_corn_maze': {'cabbage'},
      'the_pond': {'reeds', 'cattails'},
      'the_farm_road': {'hawthorn hedge'},
      'the_barn': {'autumn shrub', 'fountain grass'},
    };
    const onTheCourse = {
      'the_coop': {'boxwood', 'hydrangea', 'topiary'},
      'the_corn_maze': {'cabbage'},
      'the_pond': {'reeds', 'cattails'},
      'the_farm_road': {'hawthorn hedge', 'hawthorn'},
      'the_barn': {'autumn shrub', 'fountain grass'},
    };

    test('every course grows plants of its own, and none of another', () {
      for (final entry in built) {
        final kinds = {
          for (final (kind, _, _) in [...entry.plants, ...entry.bedPlants])
            kind,
        };
        expect(kinds, containsAll(everyHole[entry.course]!),
            reason: entry.hole.id);
        expect(kinds.difference(onTheCourse[entry.course]!), isEmpty,
            reason: '${entry.hole.id}: $kinds');
        // The old round bushes are gone.
        expect(kinds, isNot(contains('bush')), reason: entry.hole.id);
      }
      for (final MapEntry(key: course, value: wanted) in onTheCourse.entries) {
        final grown = {
          for (final entry in built.where((entry) => entry.course == course))
            for (final (kind, _, _) in entry.plants) kind,
        };
        expect(grown, containsAll(wanted), reason: course);
      }
      // A hedgerow is a row, not a bush or two.
      for (final entry in built.where((e) => e.course == 'the_farm_road')) {
        expect(entry.plants.where((plant) => plant.$1 == 'hawthorn hedge'),
            hasLength(greaterThan(15)),
            reason: entry.hole.id);
      }
    });

    test('no plant stands on the table, the fence line or a prop', () {
      // The picket fence stands on a rectangle 3.6 out from the table's
      // edge and a rail's thickness (0.62) beyond.
      const fenceOut = 3.6 + 0.62;
      for (final entry in built) {
        final bounds = entry.hole.bounds;
        for (final (kind, at, radius) in entry.plants) {
          final dx =
              math.max(math.max(bounds.min.x - at.x, at.x - bounds.max.x), 0.0);
          final dz =
              math.max(math.max(bounds.min.y - at.y, at.y - bounds.max.y), 0.0);
          expect(math.sqrt(dx * dx + dz * dz), greaterThan(radius + 1),
              reason: '${entry.hole.id}: the $kind at $at on the table');
          final minX = bounds.min.x - fenceOut;
          final maxX = bounds.max.x + fenceOut;
          final minZ = bounds.min.y - fenceOut;
          final maxZ = bounds.max.y + fenceOut;
          final inside =
              at.x > minX && at.x < maxX && at.y > minZ && at.y < maxZ;
          final fx = math.max(math.max(minX - at.x, at.x - maxX), 0.0);
          final fz = math.max(math.max(minZ - at.y, at.y - maxZ), 0.0);
          final fromFence = inside
              ? math.min(math.min(at.x - minX, maxX - at.x),
                  math.min(at.y - minZ, maxZ - at.y))
              : math.sqrt(fx * fx + fz * fz);
          expect(fromFence, greaterThan(radius),
              reason: '${entry.hole.id}: the $kind at $at on the fence');
          for (final (prop, spot, footprint) in entry.props) {
            expect(at.distanceTo(spot), greaterThanOrEqualTo(footprint),
                reason: '${entry.hole.id}: the $kind at $at in the $prop');
          }
        }
        // The beds' plants grow on the carved ground inside the table's
        // bounds, never out on the meadow.
        for (final (kind, at, _) in entry.bedPlants) {
          expect(bounds.contains(at), isTrue,
              reason: '${entry.hole.id}: the bed $kind at $at');
        }
      }
    });

    test('the plants cost no more vertices than the round bushes did', () {
      // What the round bushes cost (the meadow's and the garden beds'),
      // counted on the same holes before the plants took their place: the
      // dearest hole, and each course's six together.
      const dearestHole = 37260;
      const perCourse = {
        'the_coop': 149520,
        'the_corn_maze': 107880,
        'the_pond': 117840,
        'the_farm_road': 160380,
        'the_barn': 115140,
      };
      for (final entry in built) {
        expect(entry.plantVertices, lessThanOrEqualTo(dearestHole),
            reason: entry.hole.id);
      }
      for (final MapEntry(key: course, value: budget) in perCourse.entries) {
        final spent = built
            .where((entry) => entry.course == course)
            .fold(0, (sum, entry) => sum + entry.plantVertices);
        expect(spent, lessThanOrEqualTo(budget), reason: course);
      }
    });

    test(
        'the plants and stones draw smooth-shaded, the far ones out of the '
        'shadow pass', () {
      for (final entry in built) {
        expect(entry.meshes.where((name) => name == 'farm-soft'), hasLength(1),
            reason: entry.hole.id);
        expect(entry.meshes.where((name) => name.startsWith('farm-soft')),
            hasLength(lessThanOrEqualTo(2)),
            reason: entry.hole.id);
      }
      final world = builtWorld();
      addTearDown(world.dispose);
      final farm = walk(world.holeGroup('scenery')!);
      final soft =
          farm.firstWhere((object) => object.name == 'farm-soft') as tjs.Mesh;
      expect((soft.material as tjs.MeshStandardMaterial).flatShading, isFalse);
      expect(soft.castShadow, isTrue);
      final far = farm.firstWhere((object) => object.name == 'farm-soft-far')
          as tjs.Mesh;
      expect((far.material as tjs.MeshStandardMaterial).flatShading, isFalse);
      expect(far.castShadow, isFalse);
    });

    test('a boulder is a rounded stone of many faces, smooth-shaded', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      final rock = walk(world.holeGroup('arcs')!)
          .firstWhere((object) => object.name == 'rock') as tjs.Mesh;
      expect((rock.material as tjs.MeshStandardMaterial).flatShading, isFalse);
      final position =
          rock.geometry!.attributes['position'] as tjs.BufferAttribute;
      // An icosahedron split twice or more: 180 faces at least.
      expect(position.count, greaterThanOrEqualTo(540));
      // Irregular: its corners stand at different distances from its
      // middle.
      final normal = rock.geometry!.attributes['normal'] as tjs.BufferAttribute;
      var near = double.infinity;
      var far = 0.0;
      for (var i = 0; i < position.count; i++) {
        final x = position.getX(i)!.toDouble() / 1.02;
        final y = position.getY(i)!.toDouble() / 0.72;
        final z = position.getZ(i)!.toDouble() / 1.02;
        final d = math.sqrt(x * x + y * y + z * z);
        near = math.min(near, d);
        far = math.max(far, d);
        final length = math.sqrt(math.pow(normal.getX(i)!, 2) +
            math.pow(normal.getY(i)!, 2) +
            math.pow(normal.getZ(i)!, 2));
        expect(length, closeTo(1, 1e-3));
      }
      expect(far - near, greaterThan(0.05 * 2.5));
    });

    test("every hole's tee sign shows that hole's number", () {
      // A tee with no spot off the table within a stroll has none (a sign
      // across the table reads as nobody's): a hole or two at most.
      expect(built.where((entry) => entry.signAt == null).length,
          lessThanOrEqualTo(2));
      for (final entry in built) {
        if (entry.signAt == null) continue;
        expect(entry.signNumber, entry.number, reason: entry.hole.id);
        expect(entry.signPainted, isTrue,
            reason: '${entry.hole.id}: the number is painted');
      }
    });

    test("the sign stands beside the tee, off the egg's path", () {
      for (final entry in built) {
        final hole = entry.hole;
        final at = entry.signAt;
        if (at == null) continue;
        expect(at.distanceTo(hole.tee), lessThan(15),
            reason: '${hole.id}: beside the tee');
        expect(at.y, lessThan(hole.bounds.max.y),
            reason: '${hole.id}: on the camera side');
        // Not where the camera at the tee looks from.
        final yaw = PuttCameraRig.yawToward(hole.tee, hole.nest.position);
        final toCamera = Vec2(-math.sin(yaw), -math.cos(yaw));
        expect((at - hole.tee).normalized().dot(toCamera), lessThan(0.82),
            reason: '${hole.id}: between the camera and the egg');
        // Off the table: out past the border, or past a rail.
        expect(!hole.bounds.contains(at) || crossesRail(hole, hole.tee, at),
            isTrue,
            reason: '${hole.id}: on the green at $at');
      }
    });

    test("the Barn's bulbs glow by their own light, no lamp added", () {
      final hole = sunnySidePuttCourses
          .firstWhere((course) => course.id == 'the_barn')
          .holes
          .first
          .hole;
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      addTearDown(world.dispose);
      world.buildHole(hole, eggRadius: 0.45);
      final scenery = world.holeGroup('scenery')!;
      final bulbs = walk(scenery)
          .firstWhere((object) => object.name == 'festoon-bulbs') as tjs.Mesh;
      final material = bulbs.material as tjs.MeshStandardMaterial;
      expect(material.emissiveIntensity, greaterThan(1));
      expect(bulbs.castShadow, isFalse);
      expect(walk(scenery).where((object) => object.name == 'festoon-glow'),
          hasLength(1));
      // The corners' four lanterns light the yard, as before.
      expect(walk(scenery).whereType<tjs.PointLight>(), hasLength(4));
    });

    test('no number, no sign', () {
      final world = builtWorld();
      addTearDown(world.dispose);
      expect(
          walk(world.holeGroup('tee')!)
              .where((object) => object.name == 'tee-sign'),
          isEmpty);
    });

    test("the sign's paint goes with the hole", () {
      final world = PuttWorld3D(viewport: const ui.Size(800, 600));
      world.buildHole(dressing, eggRadius: 0.45, label: '7');
      final face = walk(world.holeGroup('tee')!)
          .firstWhere((object) => object.name == 'tee-sign-face');
      var disposed = false;
      face.material!.map!.addEventListener('dispose', (tjs.Event event) {
        disposed = true;
      });
      world.dispose();
      expect(disposed, isTrue);
    });
  });

  group('the world disposes cleanly', () {
    test('every object and geometry is dead; the gpu resources fire dispose',
        () {
      final world = builtWorld();
      final objects = walk(world.scene);
      final geometries = <tjs.BufferGeometry>[];
      // Materials and textures carry no disposed flag, only the event:
      // listen, then count who said goodbye.
      final deadMaterials = <int>{};
      final deadTextures = <int>{};
      final materials = <tjs.Material>[];
      final textures = <tjs.Texture>[];
      for (final object in objects) {
        final geometry = object.geometry;
        if (geometry != null) geometries.add(geometry);
        final material = object.material;
        if (material != null) {
          material.addEventListener('dispose', (tjs.Event event) {
            final target = event.target;
            if (target is tjs.Material) deadMaterials.add(target.id);
          });
          materials.add(material);
          final map = material.map;
          if (map is tjs.Texture && !textures.contains(map)) {
            map.addEventListener('dispose', (tjs.Event event) {
              final target = event.target;
              if (target is tjs.Texture) deadTextures.add(target.id);
            });
            textures.add(map);
          }
        }
      }

      world.dispose();
      expect(world.scene.disposed, isTrue);
      expect(world.camera.disposed, isTrue);
      for (final object in objects) {
        expect(object.disposed, isTrue, reason: '${object.name} alive');
      }
      for (final geometry in geometries) {
        expect(geometry.disposed, isTrue);
      }
      for (final material in materials) {
        expect(deadMaterials.contains(material.id), isTrue,
            reason: 'material ${material.name} never disposed');
      }
      for (final texture in textures) {
        expect(deadTextures.contains(texture.id), isTrue,
            reason: 'a lawn/crate texture leaked');
      }
      expect(textures, isNotEmpty,
          reason: 'the hole under test carries textures');
    });

    test('dispose is idempotent, and a disposed world ignores frames', () {
      final world = builtWorld();
      world.dispose();
      world.dispose();
      world.applySnapshot(PuttWorldFrame(time: 1, eggs: [eggAt(Vec2.zero)]));
      expect(world.eggOf('me'), isNull);
    });
  });
}

/// One catalog hole as the world built it: the props its farm stood and
/// the sign beside its tee.
class _BuiltHole {
  const _BuiltHole({
    required this.cupClearance,
    required this.course,
    required this.hole,
    required this.number,
    required this.props,
    required this.plants,
    required this.bedPlants,
    required this.plantVertices,
    required this.meshes,
    required this.signAt,
    required this.signNumber,
    required this.signPainted,
    required this.henPaths,
  });

  final double cupClearance;
  final String course;
  final HoleDef hole;

  /// The number the hole was built with (its place in the course).
  final String number;
  final List<(String, Vec2, double)> props;

  /// The plants grown round the table (and on the lake's shore), and in
  /// its garden beds: kind, spot, footprint.
  final List<(String, Vec2, double)> plants;
  final List<(String, Vec2, double)> bedPlants;
  final int plantVertices;

  /// The names of the farm's merged meshes.
  final List<String> meshes;
  final Vec2? signAt;
  final Object? signNumber;
  final bool signPainted;

  /// Whether the hole wore its hens' paths.
  final bool henPaths;
}

/// Whether the straight run from [from] to [to] crosses one of [hole]'s
/// rails (straight or arced).
bool crossesRail(HoleDef hole, Vec2 from, Vec2 to) {
  double side(Vec2 a, Vec2 b, Vec2 p) => (b - a).cross(p - a);
  bool crosses(Vec2 a, Vec2 b) =>
      (side(a, b, from) > 0) != (side(a, b, to) > 0) &&
      (side(from, to, a) > 0) != (side(from, to, b) > 0);
  for (final wall in hole.walls) {
    if (crosses(wall.a, wall.b)) return true;
  }
  for (final arc in hole.arcs) {
    Vec2 at(double t) {
      final angle = arc.startAngle + arc.sweep * t;
      return arc.center + Vec2(math.cos(angle), math.sin(angle)) * arc.radius;
    }

    for (var k = 0; k < 24; k++) {
      if (crosses(at(k / 24), at((k + 1) / 24))) return true;
    }
  }
  return false;
}

/// Two packed colours alike channel by channel, give or take the one step
/// the engine's float-to-byte read may floor away.
void expectHexClose(int actual, int expected) {
  for (final shift in const [16, 8, 0]) {
    expect(((actual >> shift) & 0xFF) - ((expected >> shift) & 0xFF),
        inInclusiveRange(-1, 1),
        reason: 'channel at bit $shift of ${actual.toRadixString(16)} vs '
            '${expected.toRadixString(16)}');
  }
}

/// A palette colour as the world hands it to three_js: each channel taken
/// from sRGB into linear light, then packed as hex.
int _linearHexOf(ui.Color color) {
  final hex = color.toARGB32() & 0xFFFFFF;
  int channel(int shift) {
    final c = ((hex >> shift) & 0xFF) / 255;
    final linear = c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    return (linear * 255).round();
  }

  return (channel(16) << 16) | (channel(8) << 8) | channel(0);
}
