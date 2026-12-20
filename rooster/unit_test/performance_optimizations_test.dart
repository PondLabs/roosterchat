import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:rooster/cache/drift_file_cache.dart';
import 'package:rooster/client/matrix/matrix_mxc_image_provider.dart';
import 'package:rooster/ui/atoms/shader/star_trails.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_name_tags.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_nest_marker.dart';
import 'package:rooster/utils/emoji/unicode_emoji.dart';
import 'package:rooster/utils/emoji/unicode_emoji_data_groups.g.dart';
import 'package:rooster/utils/text_utils.dart';
import 'package:three_js_angle_renderer/angle/index.dart' as tjr;
import 'package:three_js_core/three_js_core.dart' as tjs;

class _StubDatabase implements matrix.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TextUtils fast-paths and formatters', () {
    test('isEmoji and isEmojiOnly match emoji and reject ASCII text', () {
      expect(TextUtils.isEmoji('😀'), isTrue);
      expect(TextUtils.isEmoji('❤️'), isTrue);
      expect(TextUtils.isEmoji('a'), isFalse);
      expect(TextUtils.isEmoji('hello'), isFalse);
      expect(TextUtils.isEmoji(''), isFalse);

      expect(TextUtils.isEmojiOnly('😀'), isTrue);
      expect(TextUtils.isEmojiOnly('😀 ❤️ 🚀'), isTrue);
      expect(TextUtils.isEmojiOnly('hello 😀'), isFalse);
      expect(TextUtils.isEmojiOnly('   '), isFalse);
      expect(TextUtils.isEmojiOnly(''), isFalse);
    });

    test('linkifyStringHtml preserves order and skips plain text cleanly', () {
      expect(TextUtils.linkifyStringHtml('plain text only'), 'plain text only');
      expect(
        TextUtils.linkifyStringHtml('Visit https://example.com/a now'),
        'Visit <a href="https://example.com/a">https://example.com/a</a> now',
      );
      expect(
        TextUtils.linkifyStringHtml(
            'Two links: https://a.example and https://b.example!'),
        'Two links: <a href="https://a.example">https://a.example</a> and '
        '<a href="https://b.example">https://b.example</a>!',
      );
    });

    test('readableFileSize formats sizes without requiring DateFormat init',
        () {
      expect(TextUtils.readableFileSize(512), '512 B');
      expect(TextUtils.readableFileSize(1024), '1 KB');
      expect(TextUtils.readableFileSize(1536), '1.50 KB');
    });
  });

  group('UnicodeEmoticonPack O(1) shortcode map', () {
    test('retains all loaded emoji shortcodes instead of only the last entry',
        () async {
      final pack = UnicodeEmoticonPack(
        dataPacks: [UnicodeEmojiGroups.GROUP_0],
        getLocalisedName: () => 'Smileys',
        identifier: 'test.smileys',
        icon: Icons.emoji_emotions,
      );
      await pack.load();

      expect(pack.emoji.length, greaterThan(50));
      final first = pack.emoji.firstWhere((e) => e.shortcode != null);
      final mid = pack.emoji[pack.emoji.length ~/ 2];
      final last = pack.emoji.lastWhere((e) => e.shortcode != null);

      expect(pack.getByShortcode(first.shortcode!), same(first));
      if (mid.shortcode != null) {
        expect(pack.getByShortcode(mid.shortcode!), same(mid));
      }
      expect(pack.getByShortcode(last.shortcode!), same(last));
    });
  });

  group('MatrixMxcImage equality matches cache key', () {
    test('distinguishes thumbnail/fullres/animated/height variants', () {
      final client = matrix.Client('equality_test', database: _StubDatabase());
      final uri = Uri.parse('mxc://example.org/media1');

      final thumb = MatrixMxcImage(uri, client,
          doThumbnail: true, doFullres: false, thumbnailHeight: 90);
      final thumbSame = MatrixMxcImage(uri, client,
          doThumbnail: true, doFullres: false, thumbnailHeight: 90);
      final full = MatrixMxcImage(uri, client,
          doThumbnail: false, doFullres: true, fullResHeight: 512);
      final animated = MatrixMxcImage(uri, client,
          doThumbnail: true,
          doFullres: false,
          thumbnailHeight: 90,
          animated: true);

      expect(thumb, equals(thumbSame));
      expect(thumb.hashCode, equals(thumbSame.hashCode));
      expect(thumb, isNot(equals(full)));
      expect(thumb, isNot(equals(animated)));
    });
  });

  group('Sunny Side Putt HUD diffing and AngleRenderList pool', () {
    test('PuttNestPointer implements value equality', () {
      const a = PuttNestPointer(at: Offset(10, 20), angle: 0.5, number: '3');
      const b = PuttNestPointer(at: Offset(10, 20), angle: 0.5, number: '3');
      const c = PuttNestPointer(at: Offset(15, 20), angle: 0.5, number: '3');

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });

    test('PuttTagBoard suppresses notifications when tags are unchanged', () {
      final board = PuttTagBoard();
      var notifications = 0;
      board.addListener(() => notifications++);

      const tag = PuttTag(
        playerId: 'p1',
        name: 'Alice',
        color: Colors.amber,
        at: Offset(120, 240),
      );
      board.update(const [tag]);
      expect(notifications, 1);

      // Same coordinates and state should not notify listeners again.
      board.update(const [tag]);
      expect(notifications, 1);

      // Moving the tag notifies listeners.
      board.update(const [
        PuttTag(
          playerId: 'p1',
          name: 'Alice',
          color: Colors.amber,
          at: Offset(130, 240),
        ),
      ]);
      expect(notifications, 2);
    });

    test('AngleRenderList reuses pooled RenderItem across frames', () {
      final list = tjr.AngleRenderList();
      final meshA = tjs.Object3D();
      final meshB = tjs.Object3D();

      list.init();
      final first = list.getNextRenderItem(meshA, null, null, 0, 1.0, null);

      list.init();
      final second = list.getNextRenderItem(meshB, null, null, 1, 2.0, null);

      expect(identical(first, second), isTrue);
      expect(second.object, same(meshB));
      expect(second.groupOrder, 1);
      expect(second.z, 2.0);
    });
  });

  group('StarTrailsBackground and DriftFileCache regressions', () {
    testWidgets(
        'StarTrailsBackground settles under pumpAndSettle without rebuilding child',
        (tester) async {
      var childBuilds = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: StarTrailsBackground(
            child: Builder(
              builder: (_) {
                childBuilds++;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      // Must settle rather than hanging forever on a synchronous Ticker.
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      final buildsAfterSettle = childBuilds;

      // Advancing time across multiple 16ms ticks must not rebuild child.
      await tester.pump(const Duration(milliseconds: 200));
      expect(childBuilds, buildsAfterSettle);
    });

    test('DriftFileCache.clean is a no-op after close', () async {
      final cache = DriftFileCache();
      await cache.close();
      await expectLater(cache.clean(), completes);
    });
  });
}
