import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/utils/image/lod_image.dart';

/// A 1x1 GIF that loops for ever: a red frame, then a blue one, 50 ms each.
final _gif = base64Decode(
    'R0lGODlhAQABAIAAAP8AAAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQEBQAAACwAAAAAAQABAAACAkQBACH5BAQFAAAALAAAAAABAAEAAAICTAEAOw==');

void main() {
  testWidgets('an animated picture plays, loops, and resumes when shown again',
      (tester) async {
    final provider = LODImageProvider(id: 'gif', loadFullRes: () async => _gif);
    final colors = <int>[];

    final listener = ImageStreamListener((info, _) async {
      final data = await info.image
          .toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      colors.add(data!.getUint32(0));
      info.dispose();
    });

    // Decoding ends outside of a frame, as it does in the app.
    Future<void> play() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    final stream = provider.resolve(ImageConfiguration.empty);
    stream.addListener(listener);
    await play();
    expect(colors.length, greaterThan(4));
    expect(colors.take(4), [0xff0000ff, 0x0000ffff, 0xff0000ff, 0x0000ffff]);

    stream.removeListener(listener);
    await play();
    colors.clear();
    stream.addListener(listener);
    await play();
    expect(colors.toSet(), {0xff0000ff, 0x0000ffff});
    expect(colors.length, greaterThan(4));

    stream.removeListener(listener);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a full picture that fails behind its thumbnail is logged',
      (tester) async {
    final provider = LODImageProvider(
        id: 'broken',
        loadThumbnail: () async => _gif,
        loadFullRes: () async => throw StateError('no such picture'),
        autoLoadFullRes: false);
    final completer = provider.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) => info.dispose());
    completer.addListener(listener);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 60));
    }

    Log.log.clear();
    await (completer.completer as LODImageCompleter).fetchFullRes();
    expect(Log.log.map((e) => e.rawContent).join(),
        contains('Could not load the fullres of a picture'));

    completer.removeListener(listener);
    await tester.pump(const Duration(seconds: 1));
  });
}
