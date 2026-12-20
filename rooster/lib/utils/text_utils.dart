import 'dart:typed_data';

import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/main.dart';
import 'package:rooster/ui/atoms/rich_text/spans/link.dart';
import 'package:flutter/material.dart';
import 'emoji/emoji_matcher.dart';
import 'package:intl/intl.dart' as intl;
import 'package:flutter/material.dart' as material;

final _urlRegex = RegExp(
  r'(?:(?:https?):\/\/|www\.)(?:\([-A-Z0-9+&@#/%=~_|$?!:,.]*\)|[-A-Z0-9+&@#/%=~_|$?!:,.])*(?:\([-A-Z0-9+&@#/%=~_|$?!:,.]*\)|[A-Z0-9+&@#/%=~_|$])',
  caseSensitive: false,
  dotAll: true,
);

enum NewPasswordResult { valid, tooShort, noNumbers, noSymbols, noMixedCase }

class TextUtils {
  static bool isEmoji(String text) {
    if (text.isEmpty) return false;
    // Fast-reject single ASCII characters (keycap emojis are >= 2 code units).
    if (text.length == 1 && text.codeUnitAt(0) < 0x80) return false;
    final match = regex.matchAsPrefix(text);
    return match != null && match.end == text.length;
  }

  /// Whether [text] contains only Unicode emojis and whitespace (matching
  /// `shouldDoBigEmoji` on plain text without running an HTML5 DOM parser).
  /// When [allowEmpty] is false (default), requires at least one emoji.
  static bool isEmojiOnly(String text, {bool allowEmpty = false}) {
    var hasEmoji = false;
    for (final char in text.characters) {
      if (char.length == 1) {
        final code = char.codeUnitAt(0);
        if (code <= 0x20 && char.trim().isEmpty) continue;
        if (code < 0x80) return false;
      } else if (char.trim().isEmpty) {
        continue;
      }
      if (!isEmoji(char)) return false;
      hasEmoji = true;
    }
    return hasEmoji || allowEmpty;
  }

  static String linkifyStringHtml(String text) {
    final seen = <String>{};
    final urlsToReplace = <String>[];

    for (final match in _urlRegex.allMatches(text)) {
      final link = text.substring(match.start, match.end);
      if (seen.add(link)) {
        urlsToReplace.add(link);
      }
    }

    for (var link in urlsToReplace) {
      text = text.replaceAll(link, '<a href="$link">$link</a>');
    }

    return text;
  }

  static bool containsUrl(String text) {
    return _urlRegex.hasMatch(text);
  }

  static List<InlineSpan> linkifyString(String text,
      {TextStyle? style,
      required BuildContext context,
      required String clientId}) {
    var matches = _urlRegex.allMatches(text);
    return formatMatches(
      matches,
      text,
      style: style,
      builder: (matchedText, theme) {
        return LinkSpan.create(matchedText,
            clientId: clientId,
            context: context,
            destination: Uri.parse(matchedText),
            style: style);
      },
    );
  }

  static List<Uri>? findUrls(String text) {
    var matches = _urlRegex.allMatches(text);
    if (matches.isEmpty) return null;

    return matches
        .map((e) {
          try {
            return Uri.parse(text.substring(e.start, e.end));
          } catch (_) {
            return null;
          }
        })
        .nonNulls
        .toList();
  }

  static List<InlineSpan> formatMatches(
      Iterable<RegExpMatch> matches, String text,
      {required InlineSpan Function(String matchedText, TextStyle? theme)
          builder,
      TextStyle? style}) {
    final iterator = matches.iterator;
    if (!iterator.moveNext()) return [TextSpan(text: text, style: style)];

    final spans = <InlineSpan>[];
    var cursor = 0;
    do {
      final match = iterator.current;
      if (match.start > cursor) {
        spans.add(
            TextSpan(text: text.substring(cursor, match.start), style: style));
      }
      spans.add(builder(text.substring(match.start, match.end), style));
      cursor = match.end;
    } while (iterator.moveNext());

    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor), style: style));
    }

    return spans;
  }

  static NewPasswordResult isValidPassword(
    String password, {
    bool forceDigits = false,
    int? forceLength,
    bool forceSpecialCharacter = false,
  }) {
    if (forceLength != null) {
      if (password.length < forceLength) return NewPasswordResult.tooShort;
    }

    if (forceDigits) {
      if (!password.characters.any((char) => int.tryParse(char) != null)) {
        return NewPasswordResult.noNumbers;
      }
    }

    if (forceSpecialCharacter) {
      if (!password.characters.any(
          (char) => ("!@#\$%^&*()_+`{}|:\"<>?/.,';][=-\\").contains(char))) {
        return NewPasswordResult.noSymbols;
      }
    }

    return NewPasswordResult.valid;
  }

  static String? _cachedDateLocale;
  static intl.DateFormat? _monthWeekdayDayFormat;
  static intl.DateFormat? _yearMonthWeekdayDayFormat;
  static intl.DateFormat? _specificDateFormat;

  static String? _cachedNumberLocale;
  static intl.NumberFormat? _wholeFileSizeFormat;
  static intl.NumberFormat? _fractionalFileSizeFormat;

  static void _ensureDateFormats() {
    final locale = intl.Intl.getCurrentLocale();
    if (_cachedDateLocale == locale) return;
    _cachedDateLocale = locale;
    _monthWeekdayDayFormat =
        intl.DateFormat(intl.DateFormat.MONTH_WEEKDAY_DAY, locale);
    _yearMonthWeekdayDayFormat =
        intl.DateFormat(intl.DateFormat.YEAR_MONTH_WEEKDAY_DAY, locale);
    _specificDateFormat = intl.DateFormat(null, locale);
  }

  static void _ensureNumberFormats() {
    final locale = intl.Intl.getCurrentLocale();
    if (_cachedNumberLocale == locale) return;
    _cachedNumberLocale = locale;
    _wholeFileSizeFormat = intl.NumberFormat('0', locale);
    _fractionalFileSizeFormat = intl.NumberFormat('0.00', locale);
  }

  static String timestampToLocalizedTime(DateTime time, BuildContext context) {
    var difference = DateTime.now().difference(time);

    if (difference.inDays == 0) {
      return MaterialLocalizations.of(context)
          .formatTimeOfDay(TimeOfDay.fromDateTime(time));
    }

    _ensureDateFormats();
    if (difference.inDays < 365) {
      return _monthWeekdayDayFormat!.format(time.toLocal());
    }

    return _yearMonthWeekdayDayFormat!.format(time.toLocal());
  }

  static String timestampToLocalizedTimeSpecific(DateTime time, context) {
    _ensureDateFormats();
    return _specificDateFormat!.format(time.toLocal());
  }

  static String labelAppDurationSeconds(int seconds) =>
      intl.Intl.message("${seconds}s",
          name: "labelAppDurationSeconds",
          args: [seconds],
          desc: "A duration under a minute, in seconds, as a short badge on a "
              "video in a photo album (s is the unit symbol, as in 45s)");

  static String formatDuration(Duration duration) {
    if (duration.inSeconds < 60) {
      return labelAppDurationSeconds(duration.inSeconds);
    }

    if (duration.inMinutes < 60) {
      return "${duration.inMinutes.remainder(60)}:${(duration.inSeconds.remainder(60))}";
    }
    return "${duration.inHours}:${duration.inMinutes.remainder(60)}:${(duration.inSeconds.remainder(60))}";
  }

  static String readableFileSize(num number, {bool base1024 = true}) {
    const List<String> affixes = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
    const useBase1024 = true;

    // ignore: dead_code
    num divider = useBase1024 ? 1024 : 1000;

    num size = number;
    num runningDivider = divider;
    num runningPreviousDivider = 0;
    int affix = 0;

    while (size >= runningDivider && affix < affixes.length - 1) {
      runningPreviousDivider = runningDivider;
      runningDivider *= divider;
      affix++;
    }

    final value =
        runningPreviousDivider == 0 ? size : size / runningPreviousDivider;

    // Two decimals, none when both are zero, with the language's decimal
    // separator ("1,5 MB" in Portuguese).
    _ensureNumberFormats();
    final whole = (value * 100).round() % 100 == 0;
    final result = (whole ? _wholeFileSizeFormat! : _fractionalFileSizeFormat!)
        .format(value);

    return "$result ${affixes[affix]}";
  }

  static String redactSensitiveInfo(String text) {
    if (clientManager != null) {
      for (final client in clientManager!.clients) {
        if (client is MatrixClient) {
          var token = client.getMatrixClient().accessToken;

          if (token != null) {
            text = text.replaceAll(token, "[REDACTED ACCESS TOKEN]");
          }
        }
      }
    }

    return text;
  }

  static String toHexString(Uint8List bytes) {
    return bytes.fold<String>(
        '', (str, byte) => str + byte.toRadixString(16).padLeft(2, '0'));
  }

  static Uint8List parseHexString(String hexString) => Uint8List.fromList(
          (RegExp(r'.{1,2}').allMatches(hexString).toList()).map<int>((byte) {
        return int.parse(byte.group(0)!, radix: 16);
      }).toList());
}
