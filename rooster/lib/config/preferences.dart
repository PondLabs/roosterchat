import 'dart:async';
import 'dart:convert';

import 'package:rooster/config/build_config.dart';
import 'package:rooster/config/platform_utils.dart';
import 'package:rooster/config/preferences/bool_preference.dart';
import 'package:rooster/config/preferences/double_preference.dart';
import 'package:rooster/config/preferences/preference.dart';
import 'package:rooster/config/preferences/string_list_preference.dart';
import 'package:rooster/config/preferences/string_preference.dart';
import 'package:rooster/config/theme_config.dart';
import 'package:rooster/main.dart';
import 'package:flutter/material.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tiamat/config/style/theme_amoled.dart';
import 'package:tiamat/config/style/theme_json_converter.dart';
import 'package:tiamat/config/style/theme_dark.dart';
import 'package:tiamat/config/style/theme_light.dart';
import 'package:tiamat/config/style/theme_you.dart';

class Preferences {
  SharedPreferences? _preferences;

  static const String registeredMatrixClients = "registered_matrix_clients";

  static const String _pushGateway = "push_gateway";

  static const String _optedInExperiments = "opted_in_experiments";

  static const String _syncedCalendarUrls = "synced_calendar_urls";

  static const String _systemHotkey = "system_wide_hotkey";

  static final StreamController onSettingChangedController =
      StreamController.broadcast();
  Stream get onSettingChanged => onSettingChangedController.stream;
  bool isInit = false;
  Future<void>? _initializing;

  /// Loads the preferences. Callers that overlap (the startup update check
  /// and the rest of initialisation) share the one load rather than each
  /// opening and rewriting the file; a later call loads again, which the
  /// tests rely on between cases.
  Future<void> init() {
    final inFlight = _initializing;
    if (inFlight != null) return inFlight;
    final load = _init();
    _initializing = load;
    load.whenComplete(() {
      if (identical(_initializing, load)) _initializing = null;
    });
    return load;
  }

  Future<void> _init() async {
    _preferences = await SharedPreferences.getInstance();
    // Remove the resumable donation-flow state left by older releases. The
    // flow no longer exists, so retaining this value would orphan user data.
    if (_preferences!.containsKey("running_donation_check_flow")) {
      await _preferences!.remove("running_donation_check_flow");
    }
    Preference.preferences = _preferences;
    isInit = true;
  }

  List<String>? getRegisteredMatrixClients() {
    if (_preferences!.containsKey(registeredMatrixClients)) {
      return _preferences!.getStringList(registeredMatrixClients);
    }

    return null;
  }

  void addRegisteredMatrixClient(String name) {
    List<String> names = List.empty(growable: true);
    if (_preferences!.containsKey(registeredMatrixClients)) {
      names = List.from(_preferences!.getStringList(registeredMatrixClients)!,
          growable: true);
    }

    names.add(name);
    _preferences!.setStringList(registeredMatrixClients, names);
  }

  void removeRegisteredMatrixClient(String name) {
    List<String>? names;
    if (_preferences!.containsKey(registeredMatrixClients)) {
      names = _preferences!.getStringList(registeredMatrixClients)!;
    }

    if (names != null) {
      if (names.contains(name)) {
        names.remove(name);
      }
      _preferences!.setStringList(registeredMatrixClients, names);
    }
  }

  Future<ThemeData> resolveTheme({Brightness? overrideBrightness}) async {
    if (overrideBrightness == null && shouldFollowSystemTheme.value) {
      overrideBrightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
    }

    if (!PlatformUtils.isWeb) {
      var custom = await ThemeConfig.getThemeByName(preferences.theme.value);
      if (custom != null) {
        var jsonString = await custom.readAsString();
        var json = const JsonDecoder().convert(jsonString);
        var themedata = await ThemeJsonConverter.fromJson(json, custom);
        if (themedata != null) {
          return themedata;
        }
      }
    }

    if (overrideBrightness == null && shouldFollowSystemColors.value) {
      if (theme.value == "dark") {
        overrideBrightness = Brightness.dark;
      }

      if (theme.value == "light") {
        overrideBrightness = Brightness.light;
      }
    }

    if (overrideBrightness != null && shouldFollowSystemColors.value) {
      return ThemeYou.theme(overrideBrightness);
    }

    if (overrideBrightness == Brightness.dark) {
      return switch (theme.value) {
        "dark" => ThemeDark.theme,
        "amoled" => ThemeAmoled.theme,
        _ => ThemeDark.theme,
      };
    }

    if (overrideBrightness == Brightness.light) {
      return ThemeLight.theme;
    }

    return switch (theme.value) {
      "light" => ThemeLight.theme,
      "dark" => ThemeDark.theme,
      "amoled" => ThemeAmoled.theme,
      _ => ThemeDark.theme,
    };
  }

  Future<void> clear() async {
    await _preferences!.clear();
  }

  Future<void> setPushGateway(String value) async {
    await _preferences!.setString(_pushGateway, value);
  }

  String get pushGateway => BuildConfig.ENABLE_GOOGLE_SERVICES
      ? "push.commet.chat"
      : _preferences!.getString(_pushGateway) ?? "push.commet.chat";

  Future<void> setExperimentEnabled(String experiment, bool value) async {
    var experiments = _preferences?.getStringList(_optedInExperiments) ??
        List.empty(growable: true);

    if (value) {
      if (experiments.contains(experiment) == false) {
        experiments.add(experiment);
      }
    } else {
      experiments.removeWhere((e) => e == experiment);
    }

    await _preferences!.setStringList(_optedInExperiments, experiments);
  }

  bool isExperimentEnabled(String experiment) {
    return _preferences
            ?.getStringList(_optedInExperiments)
            ?.contains(experiment) ==
        true;
  }

  Map<String, dynamic> getCalendarSources(String roomId) {
    var content = _preferences!.getString(_syncedCalendarUrls + ".${roomId}");
    if (content != null) {
      return jsonDecode(content);
    } else {
      return {};
    }
  }

  Future<void> setCalendarSources(String roomId, Map<String, dynamic> sources) {
    return _preferences!
        .setString(_syncedCalendarUrls + ".${roomId}", jsonEncode(sources));
  }

  String getHotkeyId(String name) {
    return _systemHotkey + ".$name";
  }

  Future<void> setSystemHotkey(String name, HotKey? key) async {
    var k = getHotkeyId(name);

    if (key == null) {
      await _preferences!.remove(k);
    } else {
      await _preferences!.setString(k, jsonEncode(key.toJson()));
    }
  }

  HotKey? getSystemHotkey(String name) {
    var item = _preferences!.getString(getHotkeyId(name));
    if (item == null) return null;

    return HotKey.fromJson(jsonDecode(item));
  }

  Future<void> setVoipUserVolume(String userId, double volume) async {
    _preferences!.setDouble("call_user_volume:${userId}", volume);
  }

  double getVoipUserVolume(String userId) {
    return _preferences?.getDouble("call_user_volume:${userId}") ?? 1.0;
  }

  /// How loud one member's soundboard sounds are for us (0..1), on top of
  /// the soundboard volume, and apart from their voice and the DJ's music.
  Future<void> setSoundboardUserVolume(String userId, double volume) async {
    _preferences!.setDouble("call_soundboard_volume:$userId", volume);
  }

  double getSoundboardUserVolume(String userId) {
    return _preferences?.getDouble("call_soundboard_volume:$userId") ?? 1.0;
  }

  /// Volume of the system audio a member sends with their screen share, kept
  /// apart from their mic volume like Discord's stream volume.
  Future<void> setVoipScreenShareVolume(String userId, double volume) async {
    _preferences!.setDouble("call_screen_share_volume:${userId}", volume);
  }

  double getVoipScreenShareVolume(String userId) {
    return _preferences?.getDouble("call_screen_share_volume:${userId}") ?? 1.0;
  }

  /// Volume to go back to when a screen share is unmuted. Saved, because
  /// muting saves 0 as the volume and every control (tile, fullscreen,
  /// context menu) has to unmute to the same level.
  Future<void> setVoipScreenSharePremuteVolume(
      String userId, double volume) async {
    _preferences!.setDouble("call_screen_share_premute:${userId}", volume);
  }

  double getVoipScreenSharePremuteVolume(String userId) {
    return _preferences?.getDouble("call_screen_share_premute:${userId}") ??
        1.0;
  }

  String _acceptedCapabilitiesKey(String clientId, String widgetNamespace) =>
      "accepted_widget_capabilities:${clientId}:${widgetNamespace}";

  String _rejectedCapabilitiesKey(String clientId, String widgetNamespace) =>
      "rejected_widget_capabilities:${clientId}:${widgetNamespace}";

  String _widgetAllowedKey(String clientId, String widgetNamespace) =>
      "allowed_widget:${clientId}:${widgetNamespace}";

  Future<void> setWidgetAllowed(
      String clientId, String widgetNamespace, bool allowed) async {
    await _preferences?.setBool(
        _widgetAllowedKey(clientId, widgetNamespace), allowed);
  }

  bool getWidgetAllowed(String clientId, String widgetNamespace) {
    return _preferences
            ?.getBool(_widgetAllowedKey(clientId, widgetNamespace)) ??
        false;
  }

  Future<void> allowWidgetCapabilityPermissions(String clientId,
      String widgetNamespace, List<String> capabilities) async {
    var currentAccepted = _preferences?.getStringList(
            _acceptedCapabilitiesKey(clientId, widgetNamespace)) ??
        [];

    var currentRejected = _preferences?.getStringList(
            _rejectedCapabilitiesKey(clientId, widgetNamespace)) ??
        [];

    currentAccepted = List.from(currentAccepted, growable: true);

    currentRejected = List.from(currentRejected, growable: true);

    for (var capability in capabilities) {
      currentRejected.remove(capability);

      if (currentAccepted.contains(capability) == false) {
        currentAccepted.add(capability);
      }
    }

    _preferences?.setStringList(
        _acceptedCapabilitiesKey(clientId, widgetNamespace), currentAccepted);
    _preferences?.setStringList(
        _rejectedCapabilitiesKey(clientId, widgetNamespace), currentRejected);
  }

  Future<void> rejectWidgetCapabilityPermissions(String clientId,
      String widgetNamespace, List<String> capabilities) async {
    var currentAccepted = _preferences?.getStringList(
            _acceptedCapabilitiesKey(clientId, widgetNamespace)) ??
        [];

    var currentRejected = _preferences?.getStringList(
            _rejectedCapabilitiesKey(clientId, widgetNamespace)) ??
        [];

    currentAccepted = List.from(currentAccepted, growable: true);

    currentRejected = List.from(currentRejected, growable: true);

    for (var capability in capabilities) {
      currentAccepted.remove(capability);

      if (currentRejected.contains(capability) == false) {
        currentRejected.add(capability);
      }
    }

    _preferences?.setStringList(
        _acceptedCapabilitiesKey(clientId, widgetNamespace), currentAccepted);
    _preferences?.setStringList(
        _rejectedCapabilitiesKey(clientId, widgetNamespace), currentRejected);
  }

  Future<List<String>> getAcceptedWidgetCapabilities(
      String clientId, String widgetNamespace) async {
    return _preferences?.getStringList(
            _acceptedCapabilitiesKey(clientId, widgetNamespace)) ??
        [];
  }

  Future<List<String>> getRejectedWidgetCapabilities(
      String clientId, String widgetNamespace) async {
    return _preferences?.getStringList(
            _rejectedCapabilitiesKey(clientId, widgetNamespace)) ??
        [];
  }

  Future<void> clearWidgetSettings(
      String clientId, String widgetNamespace) async {
    await _preferences
        ?.remove(_acceptedCapabilitiesKey(clientId, widgetNamespace));

    await _preferences
        ?.remove(_rejectedCapabilitiesKey(clientId, widgetNamespace));

    await _preferences?.remove(_widgetAllowedKey(clientId, widgetNamespace));
  }

  static const String _roomsListCache = "rooms_list_cache";

  Map<String, List<String>> getRoomsListCache() {
    var str = _preferences?.getString(_roomsListCache) ?? "{}";
    var data = jsonDecode(str) as Map<String, dynamic>;

    var result = Map<String, List<String>>.new();
    for (var entry in data.entries) {
      result[entry.key] = data.tryGetList<String>(entry.key) ?? [];
    }

    return result;
  }

  Future<void> storeRoomsListCache(Map<String, List<String>> rooms) async {
    await _preferences?.setString(_roomsListCache, jsonEncode(rooms));
  }

  BoolPreference shouldFollowSystemTheme =
      BoolPreference("should_follow_system_theme", defaultValue: false);

  BoolPreference shouldFollowSystemColors =
      BoolPreference("should_follow_system_colors", defaultValue: false);

  BoolPreference minimizeOnClose =
      BoolPreference("minimize_on_close", defaultValue: false);

  BoolPreference developerMode =
      BoolPreference("developer_mode", defaultValue: false);

  BoolPreference showStateEvents =
      BoolPreference("show_state_events", defaultValue: true);

  BoolPreference collapseStateEvents =
      BoolPreference("collapse_state_events", defaultValue: true);

  BoolPreference debugTranslations =
      BoolPreference("enable_translations_debug", defaultValue: false);

  BoolPreference pseudoTranslations =
      BoolPreference("enable_pseudo_translations", defaultValue: false);

  /// The code of the language picked in settings (`Languages`), or null to
  /// follow the system's. The web splash reads it from localStorage too.
  NullableStringPreference language =
      NullableStringPreference("app_language", defaultValue: null);

  BoolPreference tenorGifSearchEnabled =
      BoolPreference("enable_tenor_gif_search", defaultValue: false);

  //Workaround for: https://github.com/commetchat/commet/issues/202
  // ROOSTER: upstream issue reference retained; the workaround is ours to keep.
  BoolPreference stickerCompatibilityMode =
      BoolPreference("sticker_compatibility_mode", defaultValue: true);

  BoolPreference useFallbackTurnServer =
      BoolPreference("use_fallback_turn_server", defaultValue: false);

  BoolPreference urlPreviewInE2EEChat =
      BoolPreference("use_url_preview_in_e2ee_chat", defaultValue: false);

  BoolPreference messageEffectsEnabled =
      BoolPreference("message_effects_enabled", defaultValue: true);

  BoolPreference showRoomAvatars =
      BoolPreference("show_room_avatars", defaultValue: true);

  BoolPreference showRoomsInSidebar =
      BoolPreference("show_rooms_in_sidebar", defaultValue: false);

  /// The top of the Home screen's list: who is in a voice channel right
  /// now, and the quiet channels to pull up a chair in (docs/whos-around.md).
  BoolPreference showWhosAround =
      BoolPreference("show_whos_around", defaultValue: true);

  BoolPreference usePlaceholderRoomAvatars =
      BoolPreference("use_placeholder_room_avatars", defaultValue: false);

  BoolPreference previewMediaInPublicRooms =
      BoolPreference("preview_media_in_public_rooms", defaultValue: false);

  BoolPreference previewMediaInPrivateRooms =
      BoolPreference("preview_media_in_private_rooms", defaultValue: true);

  BoolPreference showMediaInNotifications =
      BoolPreference("show_media_in_notifications", defaultValue: true);

  BoolPreference formatNotificationBody =
      BoolPreference("format_notification_body", defaultValue: true);

  BoolPreference previewUrlInNotifications =
      BoolPreference("preview_urls_in_notification", defaultValue: true);

  BoolPreference useLegacyNotificationHandler =
      BoolPreference("use_legacy_notification_handler", defaultValue: false);

  BoolPreference openRoomsAtLastReadMessage =
      BoolPreference("open_rooms_at_last_read_message", defaultValue: false);

  BoolPreference askBeforeDeletingMessageEnabled =
      BoolPreference("ask_before_deleting_message_enabled", defaultValue: true);

  BoolPreference silenceNotifications = BoolPreference(
      "silence_notifications_when_other_device_active",
      defaultValue: true);

  BoolPreference showNotificationBadgesInTaskbar =
      BoolPreference("show_notification_badges_in_taskbar", defaultValue: true);

  BoolPreference disableTextCursorManagement =
      BoolPreference("disable_text_cursor_management", defaultValue: false);

  BoolPreference hideRoomSidePanel =
      BoolPreference("hide_room_side_panel", defaultValue: false);

  BoolPreference showRoomPreviewsInSpaceSidebar =
      BoolPreference("show_room_previews_in_space_sidebar", defaultValue: true);

  BoolPreference autoFocusMessageTextBox = BoolPreference(
      "auto_focus_message_textbox",
      defaultGetter: () => PlatformUtils.isAndroid ? false : true,
      defaultValue: false);

  BoolPreference automaticallyOpenSpace =
      BoolPreference("open_space_on_room_navigation", defaultValue: true);

  BoolPreference autoRotateImages =
      BoolPreference("lightbox_rotate_images", defaultValue: false);

  BoolPreference autoRotateVideos =
      BoolPreference("lightbox_rotate_videos", defaultValue: false);

  DoublePreference textScale =
      DoublePreference("text_scale", defaultValue: 1.0);

  BoolPreference doSimulcast =
      BoolPreference("livekit_use_simulcast", defaultValue: false);

  BoolPreference enableNotifications =
      BoolPreference("notifications_enabled", defaultValue: true);

  BoolPreference suppressNotificationWhenRoomFocused = BoolPreference(
      "suppress_notification_when_room_focused",
      defaultValue: true);

  BoolPreference experimentEnableE2eeElementCall = BoolPreference(
      "experiment_enabled_e2ee_element_call",
      defaultValue: false);

  BoolPreference useSharedIsolateInBackgroundTasks = BoolPreference(
      "use_shared_isolate_in_background_tasks",
      defaultValue: false);

  BoolPreference showPerformanceOverlay =
      BoolPreference("show_performance_overlay", defaultValue: false);

  DoublePreference notificationsVolume =
      DoublePreference("notifications_volume", defaultValue: 90.0);

  /// Single per-user Soundboard volume (0..100). Local-only preference;
  /// never sent to other participants. 0 = mute.
  DoublePreference soundboardVolume =
      DoublePreference("soundboard_volume", defaultValue: 80.0);

  /// How loud the DJ booth's music plays for this user (0..1): the room's
  /// music as a listener, their own music as the DJ. Local-only.
  DoublePreference djMusicVolume =
      DoublePreference("dj_music_volume", defaultValue: 0.6);

  /// Level the booth's mute button goes back to.
  DoublePreference djMusicPremuteVolume =
      DoublePreference("dj_music_premute_volume", defaultValue: 0.6);

  /// Favorite soundboard sound ids, oldest first. Local-only.
  StringListPreference soundboardFavorites =
      StringListPreference("soundboard_favorites", defaultValue: []);

  /// Soundboard sound played when joining a voice channel. Null = none.
  NullableStringPreference soundboardEntranceSoundId = NullableStringPreference(
      "soundboard_entrance_sound_id",
      defaultValue: null);

  /// Space the entrance sound is limited to. Null = every Space.
  NullableStringPreference soundboardEntranceSpaceId = NullableStringPreference(
      "soundboard_entrance_space_id",
      defaultValue: null);

  DoublePreference streamBitrate =
      DoublePreference("screenshare_bitrate_mbps", defaultValue: 8);

  DoublePreference streamAudioBitrate =
      DoublePreference("stream_audio_kbps", defaultValue: 96);

  DoublePreference streamFramerate =
      DoublePreference("screenshare_fps", defaultValue: 60);

  StringPreference streamCodec =
      StringPreference("livekit_screenshare_codec", defaultValue: "av1");

  StringPreference streamResolution = StringPreference(
      "livekit_screenshare_resolution",
      defaultValue: "1920x1080");

  DoublePreference appScale = DoublePreference("app_scale", defaultValue: 1.0);

  /// Width of the desktop sidebar (space icons and the channel list), set by
  /// dragging its right edge.
  DoublePreference sidebarWidth =
      DoublePreference("desktop_sidebar_width", defaultValue: 320);

  /// Which corner of a call tile the developer-mode stream info sits in
  /// ([StreamDebugInfo]): topLeft, topRight, bottomRight or bottomLeft.
  StringPreference streamDebugInfoCorner =
      StringPreference("stream_debug_info_corner", defaultValue: "topLeft");

  /// The in-game overlay on Windows: who is talking, and messages, over a
  /// fullscreen or borderless game (docs/game-overlay.md).
  BoolPreference gameOverlayEnabled =
      BoolPreference("game_overlay_enabled", defaultValue: true);

  /// Which corner of the game's screen lists the call: topLeft, topRight,
  /// bottomLeft or bottomRight.
  StringPreference gameOverlayVoiceCorner =
      StringPreference("game_overlay_voice_corner", defaultValue: "topLeft");

  /// Whether the call's list only has who is talking right now.
  BoolPreference gameOverlayOnlyTalking =
      BoolPreference("game_overlay_only_talking", defaultValue: false);

  /// Which corner shows messages over the game, or "off".
  StringPreference gameOverlayMessageCorner = StringPreference(
      "game_overlay_message_corner",
      defaultValue: "bottomRight");

  /// Which messages the overlay shows; a message shows when any kind it is
  /// is on. Direct messages.
  BoolPreference gameOverlayMessagesDirect =
      BoolPreference("game_overlay_messages_direct", defaultValue: true);

  /// Messages that mention us or one of our keywords.
  BoolPreference gameOverlayMessagesMentions =
      BoolPreference("game_overlay_messages_mentions", defaultValue: true);

  /// Every message in the channel of the call we are in, whether it would
  /// notify or not.
  BoolPreference gameOverlayMessagesCallChannel =
      BoolPreference("game_overlay_messages_call_channel", defaultValue: true);

  /// Whatever else notifies: rooms set to notify of every message.
  BoolPreference gameOverlayMessagesOther =
      BoolPreference("game_overlay_messages_other", defaultValue: true);

  DoublePreference emojiPickerHeight =
      DoublePreference("emoji_picker_height", defaultValue: 300);

  DoublePreference customOnscreenKeyboardViewOffset = DoublePreference(
      "custom_onscreen_keyboard_view_offset",
      defaultValue: 0.0);

  StringPreference proxyUrl =
      // Our own Worker (proxy/ at the repo root), holding our KLIPY key.
      StringPreference("proxy_url",
          defaultValue: "rooster-proxy.apbiancofriber.workers.dev");

  StringPreference fallbackTurnServer = StringPreference("fallback_turn_server",
      defaultValue: "stun:turn.matrix.org");

  StringPreference theme = StringPreference("app_theme", defaultValue: "dark");

  NullableStringPreference lastOpenedVersion =
      NullableStringPreference("last_run_version", defaultValue: null);

  NullableBoolPreference unifiedPushEnabled =
      NullableBoolPreference("unified_push_enabled", defaultValue: null);

  NullableBoolPreference checkForUpdates =
      NullableBoolPreference("check_for_updates", defaultValue: null);

  NullableStringPreference layoutOverride =
      NullableStringPreference("layout_override", defaultValue: null);

  NullableStringPreference voipDefaultAudioInput =
      NullableStringPreference("voip_default_audio_input", defaultValue: null);

  NullableStringPreference voipDefaultAudioOutput =
      NullableStringPreference("voip_default_audio_output", defaultValue: null);

  NullableStringPreference voipDefaultVideoInput =
      NullableStringPreference("voip_default_video_input", defaultValue: null);

  // Voice DSP (docs/voice-audio-processing.md). Noise suppression defaults
  // to on except on Android, where the Rust library is not built yet and the
  // interplay with hardware DSP is untested.
  BoolPreference voipNoiseSuppression = BoolPreference("voip_noise_suppression",
      defaultValue: true, defaultGetter: () => !PlatformUtils.isAndroid);

  BoolPreference voipInputSensitivityAuto =
      BoolPreference("voip_input_sensitivity_auto", defaultValue: true);

  /// Manual gate threshold in dBFS, used when [voipInputSensitivityAuto] is off.
  DoublePreference voipInputSensitivityDb =
      DoublePreference("voip_input_sensitivity_db", defaultValue: -50);

  BoolPreference voipFarEndDucking =
      BoolPreference("voip_far_end_ducking", defaultValue: true);

  /// Hold back whatever of the microphone the loudspeakers explain: the
  /// system mix on desktop (loopback capture), WebRTC playout everywhere.
  /// Nothing happens for a headset user; see docs/voice-audio-processing.md.
  BoolPreference voipSpeakerBleed =
      BoolPreference("voip_speaker_bleed", defaultValue: true);

  /// Let the laughs, shouts, singing and other pitched sounds through that
  /// noise suppression would remove; see docs/voice-audio-processing.md.
  BoolPreference voipKeepVocalSounds =
      BoolPreference("voip_keep_vocal_sounds", defaultValue: true);

  /// Play other people's screen shares as soon as they start, instead of
  /// waiting for "Watch stream" (issue #50).
  BoolPreference voipAutoWatchScreenShares =
      BoolPreference("voip_auto_watch_screen_shares", defaultValue: false);

  /// The status chosen from the dot by our name: a `UserPresenceStatus`
  /// name, online (which still turns away when idle) by default.
  StringPreference presenceStatus =
      StringPreference("presence_status", defaultValue: "online");

  NullableStringPreference filterClient =
      NullableStringPreference("filter_client_id", defaultValue: null);

  NullableStringPreference fcmKey =
      NullableStringPreference("fcm_key", defaultValue: null);

  NullableStringPreference unifiedPushEndpoint =
      NullableStringPreference("unified_push_endpoint", defaultValue: null);

  NullableStringPreference lastDownloadLocation =
      NullableStringPreference("last_download_location", defaultValue: null);

  DoublePreference videoPlayerVolume =
      DoublePreference("video_player_volume", defaultValue: 100.0);

  StringListPreference expandedSpaceGroups =
      StringListPreference("expanded_space_groups", defaultValue: []);

  /// Channel categories closed in a space's sidebar, as
  /// "<space local id>/<category id>".
  StringListPreference collapsedChannelCategories =
      StringListPreference("collapsed_channel_categories", defaultValue: []);
}
