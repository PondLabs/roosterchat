import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:rooster/debug/log.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as path;

class ThemeConfig {
  static Future<Directory>? _customThemesDir;

  /// The custom themes directory, found once: resolving the theme asks for
  /// it at startup and from every theme getter, and each call went to the
  /// platform for the support directory and probed the file system.
  static Future<Directory> getCustomThemesDir() =>
      _customThemesDir ??= _findCustomThemesDir();

  static Future<Directory> _findCustomThemesDir() async {
    var dir = await getApplicationSupportDirectory();
    var p = dir.path;

    var directory = Directory(path.join(p, "theme", "custom"));
    var exists = await directory.exists();
    if (!exists) {
      await directory.create(recursive: true);
    }

    return directory;
  }

  static Future<List<Directory>> getCustomThemes() async {
    var dir = await getCustomThemesDir();

    var directories = await dir.list().where((e) => e is Directory).toList();
    return List<Directory>.from(directories);
  }

  static Future<File?> getFileFromThemeDir(Directory dir) async {
    var file = File(path.join(dir.path, "theme.json"));
    if ((await file.exists()) == false) {
      return null;
    }

    return file;
  }

  static Future<File?> getThemeByName(String name) async {
    var dir = await getCustomThemesDir();
    var themeDir = Directory(path.join(dir.path, name));

    return getFileFromThemeDir(themeDir);
  }

  static Future<void> removeTheme(Directory directory) async {
    await directory.delete(recursive: true);
  }

  static Future<void> installThemeFromZip(File file) async {
    final inputStream = InputFileStream(file.path);

    var dir = await getCustomThemesDir();
    var destination =
        (path.join(dir.path, path.basenameWithoutExtension(file.path)));

    try {
      final archive = ZipDecoder()
          .decodeStream(inputStream, verify: true, throwOnError: true);

      if (!archive.files.any((file) => file.name == "theme.json")) {
        Log.w("Invalid theme archive: ${file.path}");
        return;
      }

      // Themes are passed around between people: a file named with ".." or
      // from the root would be written anywhere on the disk.
      if (archive.files.any((file) => !_staysInside(file.name))) {
        Log.w("Theme archive with a file outside its folder: ${file.path}");
        return;
      }

      for (var file in archive.files) {
        if (file.isFile) {
          final outputStream =
              OutputFileStream(path.join(destination, file.name));

          file.writeContent(outputStream);
          await outputStream.close();
        }
      }
    } finally {
      await inputStream.close();
    }
  }

  static bool _staysInside(String name) {
    final normal = name.replaceAll('\\', '/');
    return !normal.startsWith('/') &&
        !normal.split('/').contains('..') &&
        !RegExp(r'^[A-Za-z]:').hasMatch(normal);
  }
}
