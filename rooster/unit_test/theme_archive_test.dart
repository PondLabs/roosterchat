// ignore_for_file: invalid_use_of_visible_for_testing_member

// Themes are zips people pass around: installing one writes its files into
// the theme's own folder, and one that aims outside it installs nothing.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:rooster/config/theme_config.dart';

class _Paths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => p.join(root, 'support');
}

void main() {
  late Directory root;

  // One folder for the file: ThemeConfig looks its own up once.
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    root = await Directory.systemTemp.createTemp('rooster_theme');
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDownAll(() => root.delete(recursive: true));

  Future<File> zip(String name, Map<String, String> files) async {
    final archive = Archive();
    files.forEach((path, text) {
      final bytes = utf8.encode(text);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    });
    final file = File(p.join(root.path, '$name.zip'));
    await file.writeAsBytes(ZipEncoder().encode(archive));
    return file;
  }

  test('a theme is installed with every file it holds', () async {
    await ThemeConfig.installThemeFromZip(await zip('dusk', {
      'theme.json': '{"name": "Dusk"}',
      'images/back.txt': 'picture',
    }));

    final theme = await ThemeConfig.getThemeByName('dusk');
    expect(await theme!.readAsString(), '{"name": "Dusk"}');
    expect(
        await File(p.join(theme.parent.path, 'images', 'back.txt'))
            .readAsString(),
        'picture');
  });

  for (final name in ['../../../escaped.txt', r'..\..\..\escaped.txt']) {
    test('a theme with a file named $name installs nothing', () async {
      await ThemeConfig.installThemeFromZip(await zip('evil', {
        'theme.json': '{}',
        name: 'escaped',
      }));

      expect(await ThemeConfig.getThemeByName('evil'), isNull);
      final written = await root
          .list(recursive: true)
          .where((e) => e.path.contains('escaped'))
          .toList();
      expect(written, isEmpty);
    });
  }

  test('a zip that is not a theme installs nothing', () async {
    await ThemeConfig.installThemeFromZip(await zip('other', {'a.txt': 'a'}));
    expect(await ThemeConfig.getThemeByName('other'), isNull);
  });
}
