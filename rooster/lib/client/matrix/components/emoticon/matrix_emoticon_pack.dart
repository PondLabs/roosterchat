import 'dart:typed_data';

import 'package:rooster/client/components/emoticon/emoji_pack.dart';
import 'package:rooster/client/components/emoticon/emoticon.dart';
import 'package:rooster/client/matrix/components/emoticon/matrix_emoticon.dart';
import 'package:rooster/client/matrix/components/emoticon/matrix_emoticon_component.dart';
import 'package:rooster/client/matrix/components/emoticon/matrix_image_pack_types.dart';
import 'package:rooster/client/matrix/components/emoticon/matrix_room_emoticon_component.dart';
import 'package:rooster/client/matrix/components/emoticon/matrix_space_emoticon_component.dart';
import 'package:rooster/client/matrix/matrix_mxc_image_provider.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import 'package:matrix/matrix.dart';

class MatrixEmoticonPack implements EmoticonPack {
  late final MatrixEmoticonComponent component;
  String stateKey;

  Map<String, dynamic>? _cachedState;
  List<MatrixEmoticon>? _cachedEmotes;
  List<Emoticon>? _cachedEmoji;
  List<Emoticon>? _cachedStickers;
  Map<String, MatrixEmoticon>? _cachedByShortcode;
  ImageProvider? _cachedImage;
  bool _imageCached = false;

  void _ensureParsed() {
    if (identical(_cachedState, state) && _cachedEmotes != null) return;
    _cachedState = state;
    _imageCached = false;
    _cachedImage = null;

    final images = state.tryGetMap<String, Map<String, dynamic>>("images");
    if (images == null || images.isEmpty) {
      _cachedEmotes = const [];
      _cachedEmoji = const [];
      _cachedStickers = const [];
      _cachedByShortcode = const {};
      return;
    }

    final packUsage = usage;
    final matrixClient = component.client.getMatrixClient();
    final emotesList = <MatrixEmoticon>[];
    final emojiList = <Emoticon>[];
    final stickerList = <Emoticon>[];
    final byShortcode = <String, MatrixEmoticon>{};

    for (final e in images.entries) {
      final url = Uri.tryParse(e.value.tryGet<String>("url") ?? "");
      if (url == null || !url.hasScheme) continue;
      final shortCode = e.key;
      final usages = e.value.tryGetList<String>("usage");
      final emoteUsage = usagesArrayToUsage(usages);
      final emote = MatrixEmoticon(url, matrixClient,
          packUsage: packUsage, shortcode: shortCode, usage: emoteUsage);
      emotesList.add(emote);
      if (emote.isEmoji) emojiList.add(emote);
      if (emote.isSticker) stickerList.add(emote);
      byShortcode.putIfAbsent(shortCode, () => emote);
    }

    _cachedEmotes = emotesList;
    _cachedEmoji = emojiList;
    _cachedStickers = stickerList;
    _cachedByShortcode = byShortcode;
  }

  @override
  List<MatrixEmoticon> get emotes {
    _ensureParsed();
    return _cachedEmotes!;
  }

  late Map<String, dynamic> state;

  static String get labelChatEmojiPackUnnamed => Intl.message("Unnamed Pack",
      name: "labelChatEmojiPackUnnamed",
      desc: "Stands in for the name of an emoji or sticker pack that has "
          "none, in the emoji picker and the pack settings");

  @override
  String get displayName {
    return state
            .tryGetMap<String, dynamic>("pack")
            ?.tryGet<String>("display_name") ??
        labelChatEmojiPackUnnamed;
  }

  @override
  ImageProvider? get image {
    _ensureParsed();
    if (_imageCached) return _cachedImage;
    _imageCached = true;
    final pack = state.tryGetMap<String, dynamic>("pack");

    final url = Uri.tryParse(pack?.tryGet<String>("avatar_url") ?? "");

    if (url != null && url.hasScheme) {
      _cachedImage = MatrixMxcImage(url, component.client.getMatrixClient(),
          doFullres: true, fullResHeight: 64);
    }

    return _cachedImage;
  }

  @override
  IconData? get icon {
    return component.getDefaultIcon();
  }

  MatrixEmoticonPack(this.component, this.stateKey, this.state);

  EmoticonUsage usagesArrayToUsage(List<String>? usages) {
    if ((usages?.contains("emoticon") == true) &&
        (usages?.contains("sticker") == false)) {
      return EmoticonUsage.emoji;
    }

    if ((usages?.contains("sticker") == true) &&
        (usages?.contains("emoticon") == false)) {
      return EmoticonUsage.sticker;
    }

    if ((usages?.contains("sticker") == true) &&
        (usages?.contains("emoticon") == true)) {
      return EmoticonUsage.all;
    }

    return EmoticonUsage.inherit;
  }

  @override
  Future<void> addEmoticon({
    required String slug,
    String? shortcode,
    required Uint8List data,
    String? mimeType,
    EmoticonUsage? usage,
  }) async {
    await component.createEmoticon(identifier, shortcode!, data);
  }

  @override
  Future<void> updateEmoticon(
      {String? slug,
      String? shortcode,
      Uint8List? data,
      String? mimeType,
      EmoticonUsage? usage,
      required Emoticon previous}) async {
    await component.updateEmoticon(identifier, shortcode!,
        data: data, usage: usage, previous: previous);
  }

  @override
  String get attribution => "";

  @override
  Future<void> deleteEmoticon(Emoticon emoticon) async {
    await component.deleteEmoticon(identifier, emoticon.shortcode!);
  }

  @override
  List<Emoticon> get emoji {
    _ensureParsed();
    return _cachedEmoji!;
  }

  @override
  List<Emoticon> get stickers {
    _ensureParsed();
    return _cachedStickers!;
  }

  @override
  String get identifier => stateKey;

  @override
  Future<void> markAsGlobal(bool isGlobal) async {
    late Room room;
    if (component is MatrixRoomEmoticonComponent) {
      room = (component as MatrixRoomEmoticonComponent).room.matrixRoom;
    } else if (component is MatrixSpaceEmoticonComponent) {
      room = (component as MatrixSpaceEmoticonComponent).space.matrixRoom;
    } else {
      return;
    }

    return room.client
        .setImagePackEnabledEverywhere(room.id, identifier, isGlobal);
  }

  List<String>? _emoticonUsageToArray(EmoticonUsage usage) {
    final usages = switch (usage) {
      EmoticonUsage.sticker => ["sticker"],
      EmoticonUsage.emoji => ["emoticon"],
      EmoticonUsage.all => ["sticker", "emoticon"],
      EmoticonUsage.inherit => null,
    };

    return usages;
  }

  @override
  Future<void> setPackUsage(EmoticonUsage usage) {
    final usages = _emoticonUsageToArray(usage);
    return component.setPackUsages(identifier, usages);
  }

  @override
  Future<void> updatePack(
      {EmoticonUsage? usage, String? name, Uint8List? imageData}) {
    return component.updatePack(identifier,
        usage: usage, name: name, imageData: imageData);
  }

  @override
  List<String> getShortcodes() {
    return emoji.map((e) => e.shortcode!).toList();
  }

  @override
  Emoticon? getByShortcode(String shortcode) {
    _ensureParsed();
    return _cachedByShortcode![shortcode];
  }

  @override
  String get ownerId => component.ownerId;

  @override
  String get ownerDisplayName => component.ownerDisplayName;

  @override
  bool operator ==(Object other) {
    if (other is! MatrixEmoticonPack) return false;
    if (other.component != component) return false;

    return (other.stateKey == stateKey &&
        other.component.state.id == component.state.id);
  }

  @override
  int get hashCode => stateKey.hashCode;

  @override
  EmoticonUsage get usage {
    final pack = state.tryGetMap<String, dynamic>("pack");
    var usages = pack?.tryGetList<String>("usage");
    var usage = usagesArrayToUsage(usages);
    if (usage == EmoticonUsage.inherit) {
      return EmoticonUsage.all;
    } else {
      return usage;
    }
  }

  @override
  bool get isEmojiPack =>
      [EmoticonUsage.emoji, EmoticonUsage.all].contains(usage);

  @override
  bool get isStickerPack =>
      [EmoticonUsage.sticker, EmoticonUsage.all].contains(usage);

  @override
  bool get isGloballyAvailable {
    late Room room;
    if (component is MatrixRoomEmoticonComponent) {
      room = (component as MatrixRoomEmoticonComponent).room.matrixRoom;
    } else if (component is MatrixSpaceEmoticonComponent) {
      room = (component as MatrixSpaceEmoticonComponent).space.matrixRoom;
    } else {
      return false;
    }

    return room.client.isImagePackEnabledEverywhere(room.id, identifier);
  }
}
