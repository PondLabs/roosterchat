import 'package:rooster/client/client.dart';
import 'package:rooster/client/components/command/command_component.dart';
import 'package:rooster/client/components/emoticon/emoji_pack.dart';
import 'package:rooster/client/components/emoticon/emoticon.dart';
import 'package:rooster/client/components/emoticon/emoticon_component.dart';
import 'package:flutter/material.dart';
import 'package:fuzzy/fuzzy.dart';

class AutofillUtils {
  /// Caches compiled Fuzzy indexes per emoji list + threshold so searching
  /// 1,900+ Unicode emojis on every keystroke does not rebuild Bitap state.
  static final Expando<Map<double, Fuzzy<Emoticon>>> _emoticonFuzzyCache =
      Expando<Map<double, Fuzzy<Emoticon>>>('emoticonFuzzy');

  static List<AutofillSearchResult> search(String string, Client client,
      {Room? room}) {
    if (string.isEmpty) return const [];
    var firstChar = string.characters.first;

    string = string.substring(1);
    switch (firstChar) {
      case "/":
        final results = room != null ? searchCommands(string, room) : null;
        if (results == null || results.isEmpty) return const [];
        return _fuzzyResults(results, string.replaceAll("/", ""));
      case "#":
        // searchRooms already runs Fuzzy and limits to 20 sorted items.
        return room != null ? searchRooms(string, room) : const [];
      case "@":
        return room != null ? searchUsers(string, room) : const [];
      case ":":
        // searchEmoticon already runs Fuzzy and sorts by score.
        return searchEmoticon(string, client: client, room: room);
      default:
        return const [];
    }
  }

  static List<AutofillSearchResult> _fuzzyResults(
      List<AutofillSearchResult> results, String query) {
    var fuzzy = Fuzzy<AutofillSearchResult>(results,
        options: FuzzyOptions(keys: [
          WeightedKey(
              name: "alternate",
              getter: (obj) => obj.alternateSearchTerm ?? "",
              weight: 1),
          WeightedKey(
              name: "result", getter: (result) => result.result, weight: 1)
        ]));

    return fuzzy.search(query, 20).map((e) => e.item).toList();
  }

  static List<AutofillSearchResult> searchCommands(String string, Room room) {
    var component = room.client.getComponent<CommandComponent>();
    if (component != null) {
      var result = component.getCommands();
      return result.map((e) => AutofillSearchResult(e, "/$e")).toList();
    } else {
      return [];
    }
  }

  static List<AutofillSearchResult> searchUsers(String string, Room room) {
    // Score lightweight (displayName, userId) entries first and only resolve
    // avatars and hash colors for the top 20 returned results.
    final candidates = <({String displayName, String id, String? alternate})>[];
    for (final id in room.memberIds) {
      final member = room.getMemberOrFallback(id);
      candidates
          .add((displayName: member.displayName, id: id, alternate: null));
    }
    if (room.permissions.canMentionRoom) {
      candidates
          .add((displayName: "@room", id: "@room", alternate: "@everyone"));
    }

    final fuzzy = Fuzzy<({String displayName, String id, String? alternate})>(
      candidates,
      options: FuzzyOptions(keys: [
        WeightedKey(
            name: "alternate", getter: (obj) => obj.alternate ?? "", weight: 1),
        WeightedKey(
            name: "result", getter: (obj) => obj.displayName, weight: 1),
      ]),
    );

    final matches = fuzzy.search(string, 20);
    return matches.map<AutofillSearchResult>((match) {
      final item = match.item;
      if (item.id == "@room") {
        return AutofillSearchResult("@room", "@room",
            alternateSearchTerm: "@everyone");
      }
      final member = room.getMemberOrFallback(item.id);
      return AutofillSearchResultAvatar(member.displayName, member.identifier,
          member.avatar, member.defaultColor);
    }).toList();
  }

  static List<AutofillSearchResult> searchRooms(String string, Room room) {
    var seen = <Room>{};
    var rooms = <Room>[];
    var spaces = room.client.spaces
        .where((element) => element.containsRoom(room.identifier));
    for (var space in spaces) {
      for (var candidate in space.rooms) {
        if (seen.add(candidate)) {
          rooms.add(candidate);
        }
      }
    }
    var fuzzy = Fuzzy<Room>(rooms,
        options: FuzzyOptions(keys: [
          WeightedKey(
              name: "displayName",
              getter: (result) {
                return result.displayName;
              },
              weight: 1)
        ]));

    return fuzzy.search(string, 20).map((e) {
      return AutofillSearchResult(e.item.displayName, e.item.identifier);
    }).toList();
  }

  static List<AutofillSearchResult> searchEmoticon(String string,
      {int limit = 20,
      required Client client,
      Room? room,
      double threshold = 0.2}) {
    List<EmoticonPack>? packs;
    if (room != null) {
      var emoticons = room.getComponent<RoomEmoticonComponent>();
      packs = emoticons?.availableEmoji;
    } else {
      var emoticons = client.getComponent<EmoticonComponent>();
      packs = emoticons?.availablePacks;
    }

    if (packs == null) return [];

    return searchEmoticonPacks(string, packs,
        limit: limit, threshold: threshold);
  }

  /// Fuzzy-searches the emoji of [packs] by shortcode, best matches first.
  static List<AutofillSearchResultEmoticon> searchEmoticonPacks(
      String string, List<EmoticonPack> packs,
      {int limit = 20, double threshold = 0.2}) {
    var result = <AutofillSearchResultEmoticon>[];

    for (var pack in packs) {
      final list = pack.emoji;
      if (list.isEmpty) continue;
      final byThreshold =
          _emoticonFuzzyCache[list] ??= <double, Fuzzy<Emoticon>>{};
      final fuzzy = byThreshold.putIfAbsent(
        threshold,
        () => Fuzzy<Emoticon>(list,
            options: FuzzyOptions(threshold: threshold, keys: [
              WeightedKey(
                  name: "shortcode",
                  getter: (obj) => obj.shortcode ?? "",
                  weight: 1)
            ])),
      );

      var searchResult = fuzzy.search(string, limit);

      for (final e in searchResult) {
        result.add(AutofillSearchResultEmoticon(
            e.item.shortcode!, e.item.slug, e.item,
            score: e.score));
      }

      if (result.length >= limit) {
        break;
      }
    }

    result.sort((a, b) => a.score.compareTo(b.score));

    return result;
  }
}

class AutofillSearchResult {
  String result;
  String slug;
  String? alternateSearchTerm;
  AutofillSearchResult(this.result, this.slug, {this.alternateSearchTerm});
}

class AutofillSearchResultAvatar extends AutofillSearchResult {
  ImageProvider? image;
  Color fallbackColor;

  AutofillSearchResultAvatar(
      super.result, super.slug, this.image, this.fallbackColor);
}

class AutofillSearchResultEmoticon extends AutofillSearchResult {
  Emoticon emoticon;
  double score;
  AutofillSearchResultEmoticon(super.result, super.slug, this.emoticon,
      {this.score = 0});
}
