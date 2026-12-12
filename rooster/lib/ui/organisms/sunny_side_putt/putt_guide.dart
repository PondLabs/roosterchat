// A short, personal rehearsal of a putt. Runs on a disposable world so
// previewing a shot can never take a box or advance the match.
import 'package:rooster/client/components/sunny_side_putt/core/physics.dart';
import 'package:rooster/client/components/sunny_side_putt/core/powerups.dart';
import 'package:rooster/client/components/sunny_side_putt/core/vec.dart';

enum PuttGuideMark { dot, bank, hazard }

typedef PuttGuidePoint = ({Vec2 at, double? air, PuttGuideMark mark});

class PuttGuide {
  static const maxPoints = 21;
  final List<PuttGuidePoint> points;
  // End the straight row before a bank, jump, drop or short roll.
  final double reach;

  const PuttGuide(this.points, this.reach);

  /// Follow up to three quarters of a second and at most one rebound.
  /// Other players can still move or cast before release, so rehearse the
  /// course and its moving obstacles with just the shooter's egg.
  static PuttGuide? trace(PhysicsWorld live, String id, double angle,
      double power, NextShotModifiers? mods) {
    final egg = live.ball(id);
    if (power == 0 || egg == null || egg.holed || !egg.asleep) return null;
    final state = live.toJson()..['balls'] = [egg.toJson()];
    final copy = PhysicsWorld.restore(
        hole: live.hole, config: live.config, state: state);
    if (mods?.ghost == true) copy.setBallFlagUntilRest(id, PowerUpFlag.ghost);
    if (mods?.magnet == true) copy.setBallFlagUntilRest(id, PowerUpFlag.magnet);
    copy.applyShot(id, angle, power,
        boost: mods?.powerMultiplier ?? 1, hop: mods?.hop ?? false);
    final ball = copy.ball(id)!;
    final points = <PuttGuidePoint>[];
    var last = egg.position;
    var banked = false;
    double? reach = ball.airborne ? 0 : null;
    final ticks = (0.75 / live.config.dt).round().clamp(1, 90);
    for (var i = 0; i < ticks && points.length < maxPoints; i++) {
      copy.stepTick();
      final at = ball.position;
      if (copy.pendingEventCount > 0) {
        for (final event in copy.drainEvents()) {
          switch (event) {
            case BallSplashed(:final at) ||
                  BallSwallowed(:final at) ||
                  BallOutOfBounds(:final at):
              points.add((at: at, air: null, mark: PuttGuideMark.hazard));
              return PuttGuide(points, reach ?? egg.position.distanceTo(at));
            case BallTeleported() || BallSurfaced():
              return PuttGuide(points, reach ?? egg.position.distanceTo(last));
            case BallBounced(:final at):
              reach ??= egg.position.distanceTo(at);
              if (banked || points.length == maxPoints - 1) {
                return PuttGuide(points, reach);
              }
              banked = true;
              points.add((at: at, air: ball.air, mark: PuttGuideMark.bank));
              last = at;
            default:
              break;
          }
        }
      }
      if (ball.airborne) reach ??= egg.position.distanceTo(at);
      if (ball.holed || ball.asleep) break;
      if (at.distanceTo(last) >= 0.78) {
        points.add((at: at, air: ball.air, mark: PuttGuideMark.dot));
        last = at;
      }
    }
    return PuttGuide(points, reach ?? egg.position.distanceTo(ball.position));
  }
}
