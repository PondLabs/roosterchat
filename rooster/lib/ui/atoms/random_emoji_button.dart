import 'dart:math';

import 'package:rooster/config/layout_config.dart';
import 'package:rooster/ui/atoms/emoji_widget.dart';
import 'package:rooster/utils/emoji/unicode_emoji.dart';
import 'package:flutter/material.dart';
import 'dart:ui' as ui;

class RandomEmojiButton extends StatefulWidget {
  const RandomEmojiButton(
      {this.size = 20, this.toggled = false, this.onTap, super.key});
  final double size;
  final Function()? onTap;
  final bool toggled;

  @override
  State<RandomEmojiButton> createState() => _RandomEmojiButtonState();
}

class _RandomEmojiButtonState extends State<RandomEmojiButton> {
  String emoji = "🙂";
  bool hovered = false;

  @override
  Widget build(BuildContext context) {
    var color = Theme.of(context).colorScheme.secondary;

    var hsl = HSLColor.fromColor(color);
    double lightness = hsl.lightness;
    if (Theme.of(context).brightness == Brightness.light) {
      lightness = ui.clampDouble(hsl.lightness, 0.7, 1);
    }

    color =
        HSLColor.fromAHSL(1.0, hsl.hue, hsl.saturation, lightness).toColor();

    bool showColor = hovered || widget.toggled;

    Widget emojiChild = EmojiWidget(
      UnicodeEmoticon(emoji),
      padding: EdgeInsetsGeometry.all(1),
    );
    // Avoid 3 nested GPU saveLayer ColorFiltered passes when showing full color;
    // fold desaturation + contrast + tint modulation into one 4x5 matrix otherwise.
    if (!showColor) {
      emojiChild = ColorFiltered(
        colorFilter: _monochromeTintFilter(color, 0.3),
        child: emojiChild,
      );
    }

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onHover: (isHovered) {
            setState(() {
              hovered = isHovered;
              if (!hovered) {
                newRandomEmoji();
              }
            });
          },
          onTap: () {
            if (MediaQuery.sizeOf(context).mobile) {
              setState(() {
                newRandomEmoji();
              });
            }

            widget.onTap?.call();
          },
          child: Center(
            child: AnimatedScale(
              scale: showColor ? 1.2 : 1,
              curve: Curves.easeOutCubic,
              duration: Duration(milliseconds: 100),
              child: emojiChild,
            ),
          ),
        ),
      ),
    );
  }

  static final List<String> _emojiOptions =
      "😍🥺🥰😊😵‍💫😵🤩😎😘😅🤓😁😆🤣😂🙂😉😊😚😙😋😛😜🤪😝🤑🤠🥳🥸🥶😈"
          .characters
          .toList(growable: false);
  static final Random _random = Random();

  void newRandomEmoji() {
    emoji = _emojiOptions[_random.nextInt(_emojiOptions.length)];
  }

  /// Combines desaturation (0), contrast adjustment [contrastValue], and
  /// BlendMode.modulate by [tint] into a single 4x5 ColorFilter.matrix.
  static ColorFilter _monochromeTintFilter(Color tint, double contrastValue) {
    const double r = 0.2126;
    const double g = 0.7152;
    const double b = 0.0722;
    final double adj = contrastValue * 255;
    final double factor = (259 * (adj + 255)) / (255 * (259 - adj));
    final double offset = 128 * (1 - factor);
    final double tr = tint.r;
    final double tg = tint.g;
    final double tb = tint.b;
    return ColorFilter.matrix(<double>[
      tr * factor * r,
      tr * factor * g,
      tr * factor * b,
      0,
      tr * offset,
      tg * factor * r,
      tg * factor * g,
      tg * factor * b,
      0,
      tg * offset,
      tb * factor * r,
      tb * factor * g,
      tb * factor * b,
      0,
      tb * offset,
      0,
      0,
      0,
      1,
      0,
    ]);
  }

  ColorFilter saturationColorFilter(double saturation) {
    const double r = 0.2126;
    const double g = 0.7152;
    const double b = 0.0722;

    final double invSat = 1 - saturation;

    return ColorFilter.matrix(<double>[
      ...[invSat * r + saturation, invSat * g, invSat * b, 0, 0],
      ...[invSat * r, invSat * g + saturation, invSat * b, 0, 0],
      ...[invSat * r, invSat * g, invSat * b + saturation, 0, 0],
      ...[0, 0, 0, 1, 0],
    ]);
  }

  ColorFilter invertColors() {
    return ColorFilter.matrix([
      ...[-1, 0, 0, 0, 255],
      ...[0, -1, 0, 0, 255],
      ...[0, 0, -1, 0, 255],
      ...[0, 0, 0, 1, 0],
    ]);
  }

  ColorFilter invertAlpha() {
    return ColorFilter.matrix([
      ...[1, 0, 0, 0, 0],
      ...[0, 1, 0, 0, 0],
      ...[0, 0, 1, 0, 0],
      ...[0, 0, 0, -1, 255],
    ]);
  }

  contrast(double value) {
    double adj = value * 255;
    double factor = (259 * (adj + 255)) / (255 * (259 - adj));
    return ColorFilter.matrix([
      ...[factor, 0, 0, 0, 128 * (1 - factor)],
      ...[0, factor, 0, 0, 128 * (1 - factor)],
      ...[0, 0, factor, 0, 128 * (1 - factor)],
      ...[0, 0, 0, 1, 0],
    ]);
  }
}
