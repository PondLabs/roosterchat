import 'dart:async';

import 'package:rooster/cache/file_cache.dart';
import 'package:rooster/browser_runtime.dart';
import 'package:rooster/client/client_manager.dart';
import 'package:rooster/client/components/component.dart';
import 'package:rooster/client/components/push_notification/android/unified_push_notifier.dart';
import 'package:rooster/client/components/push_notification/notification_manager.dart';
import 'package:rooster/client/components/voip/webrtc_default_devices.dart';
import 'package:rooster/config/build_config.dart';
import 'package:rooster/config/global_config.dart';
import 'package:rooster/config/languages.dart';
import 'package:rooster/config/layout_config.dart';
import 'package:rooster/config/platform_utils.dart';
import 'package:rooster/config/preferences.dart';
import 'package:rooster/config/subplatforms/subplatforms.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/diagnostic/diagnostics.dart';
import 'package:rooster/single_instance.dart';
import 'package:rooster/ui/organisms/overlay_windows/overlay_window_manager.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_demo.dart';
import 'package:rooster/ui/organisms/sunny_side_putt/putt_session.dart';
import 'package:rooster/ui/pages/bubble/bubble_page.dart';
import 'package:rooster/ui/pages/fatal_error/fatal_error_page.dart';
import 'package:rooster/ui/pages/loading/loading_page.dart';
import 'package:rooster/ui/pages/login/login_page.dart';
import 'package:rooster/ui/pages/main/main_page.dart';
import 'package:rooster/ui/pages/setup/menus/check_for_updates.dart';
import 'package:rooster/utils/legacy_data_migration.dart';
import 'package:rooster/utils/android_intent_helper.dart';
import 'package:rooster/utils/app_refresh/app_refresh.dart';
import 'package:rooster/utils/custom_safe_area.dart';
import 'package:rooster/utils/custom_uri.dart';
import 'package:rooster/utils/background_tasks/background_task_manager.dart';
import 'package:rooster/utils/database/database_server.dart';
import 'package:rooster/utils/emoji/unicode_emoji.dart';
import 'package:rooster/utils/event_bus.dart';
import 'package:rooster/utils/first_time_setup.dart';
import 'package:rooster/utils/language/app_language.dart';
import 'package:rooster/utils/focus_node_monitor.dart';
import 'package:rooster/utils/scaled_app.dart';
import 'package:rooster/utils/shortcuts_manager.dart';
import 'package:rooster/utils/system_wide_shortcuts/system_wide_shortcuts.dart';
import 'package:rooster/utils/text_scale_changer.dart';
import 'package:rooster/utils/update_checker.dart';
import 'package:rooster/utils/updater/self_updater.dart';
import 'package:rooster/utils/updater/startup_update.dart';
import 'package:rooster/utils/voice_controls/voice_control_surfaces.dart';
import 'package:rooster/utils/window_management.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:receive_intent/receive_intent.dart' hide Intent;
import 'package:tiamat/config/style/theme_changer.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:tiamat/config/style/theme_dark.dart';
import 'package:tiamat/tiamat.dart' as tiamat;

final GlobalKey<NavigatorState> navigator = GlobalKey();
FileCache? fileCache;
Preferences preferences = Preferences();
ShortcutsManager shortcutsManager = ShortcutsManager();
BackgroundTaskManager backgroundTaskManager = BackgroundTaskManager();
ClientManager? clientManager;
BrowserRuntime? browserRuntime;

bool isHeadless = false;

Future<void>? loading;

List<String> commandLineArgs = [];

@pragma('vm:entry-point')
void unifiedPushEntry() async {
  isHeadless = true;
  Log.prefix = "unified-push";
  await WidgetsFlutterBinding.ensureInitialized();
  await preferences.init();
  // The notifications this posts are in the app's language.
  await AppLanguage.load();
  await UnifiedPushNotifier().init();
}

@pragma('vm:entry-point')
void onBackgroundNotificationResponse(NotificationResponse details) {
  print("Got a background notification response: $details");
}

@pragma('vm:entry-point')
void bubble() async {
  Log.prefix = "bubble";
  ensureBindingInit();
  await initNecessary();
  await initGuiRequirements();

  String? initialRoomId;
  String? initialClientId;

  var intent = await ReceiveIntent.getInitialIntent();

  if (intent?.extra?.containsKey("bubbleExtra") == true) {
    var uri = CustomURI.parse(intent!.extra!["bubbleExtra"]);

    if (uri is OpenRoomURI) {
      initialClientId = uri.clientId;
      initialRoomId = uri.roomId;
    }
  }

  Log.prefix = "bubble-$initialRoomId";

  var initialTheme = await preferences.resolveTheme();

  runApp(MaterialApp(
      title: BuildConfig.app,
      theme: initialTheme,
      navigatorKey: navigator,
      debugShowCheckedModeBanner: false,
      locale: AppLanguage.current.value.locale,
      supportedLocales: _supportedLocales,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => Provider<ClientManager>(
            create: (context) => clientManager!,
            child: child,
          ),
      home: BubblePage(
        clientManager!,
        initialClientId: initialClientId,
        initialRoom: initialRoomId,
      )));
}

void main(List<String> args) async {
  if (const bool.fromEnvironment('PUTT_DEMO')) {
    await runPuttDemo();
    return;
  }
  commandLineArgs = args;
  print(args);

  final format = DateFormat('HH:mm:ss');

  Logger.root.onRecord.listen((record) {
    print('${format.format(record.time)} ${record.level} : ${record.message}');
  });

  runZonedGuarded(appMain, Log.onError, zoneSpecification: Log.spec);
}

// The licence page only knows Dart packages; these are Rust crates linked
// into the voice DSP, whose licences ask to ship their notice.
void _registerNativeLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['DeepFilterNet'],
        await rootBundle.loadString('assets/licenses/deep_filter_MIT.txt'));
    yield LicenseEntryWithLineBreaks(['nnnoiseless', 'RNNoise'],
        await rootBundle.loadString('assets/licenses/nnnoiseless_BSD.txt'));
  });
}

void appMain() async {
  Log.prefix = "main";
  try {
    if (BuildConfig.WEB) {
      var info = await DeviceInfoPlugin().deviceInfo;
      if (info is WebBrowserInfo) {
        Layout.browserInfo = info;
      }
    }

    ensureBindingInit();
    _registerNativeLicenses();

    // The first thing someone who clicked Rooster sees is the loading window,
    // so they know it opened. On Windows the runner's lock already says
    // whether this is the first copy, so it goes up before anything that can
    // take a while (moving old data, asking a running copy, which waits up to
    // 3 s): with none of it on screen, a click looked like nothing happened.
    // A second copy shows nothing; it only hands over and quits.
    final secondary = commandLineArgs.contains(SingleInstance.secondaryFlag);
    final loadingShown = PlatformUtils.isWindows && !secondary;
    if (loadingShown) await _showLoadingWindow();

    if (PlatformUtils.isLinux || PlatformUtils.isWindows) {
      // Before anything opens the data directory, the single instance
      // socket included.
      await migrateLegacyDesktopData();

      // Not the first, by the Windows runner's lock: hand over and quit even
      // when the running one does not answer. A second copy would sync the
      // same account and show every notification twice.
      if (await SingleInstance.tryConnectToMainInstance(commandLineArgs,
              retryFor: secondary
                  ? SingleInstance.secondaryRetryFor
                  : Duration.zero) ||
          secondary) {
        // exit() wedges this process; quit through the window manager instead.
        await WindowManagement.close();
        return;
      } else {
        SingleInstance.becomeMainInstance();
      }
    }

    FlutterError.onError = Log.getFlutterErrorReporter(FlutterError.onError);

    isHeadless = PlatformUtils.isAndroid &&
        AppLifecycleState.detached == WidgetsBinding.instance.lifecycleState;

    // The browser keeps showing the splash in web/index.html until our first
    // frame, so only native needs something drawn while we start.
    //
    // The update check goes to GitHub while the rest starts: preferences,
    // the database, the accounts. It used to come first, and every launch
    // waited for that request (a second on a good day, 20 on a bad one)
    // before anything else began. It is waited for below, once the rest is
    // done and only briefly (StartupUpdate).
    StartupUpdate? update;
    if (!isHeadless && !kIsWeb) {
      if (!loadingShown) await _showLoadingWindow();
      update = StartupUpdate(SelfUpdater.instance,
          wanted: _updateWanted,
          close: () => WindowManagement.close(restarting: true))
        ..begin();
    }

    loading = initNecessary();

    if (isHeadless) {
      WidgetsBinding.instance.addObserver(AppStarter());
      await loading;
      return;
    } else {
      await loading;
    }

    if (update != null && await update.finish()) return;

    SystemWideShortcuts.init();

    await startGui();
  } catch (error, stacktrace) {
    runApp(FatalErrorPage(error, stacktrace));
  }
}

/// The small window with the loading rooster, which also shows an update
/// being fetched.
Future<void> _showLoadingWindow() async {
  // In the system's language: the language picked in settings is only read
  // once the data directory may be opened.
  await AppLanguage.load();
  await WindowManagement.showLauncher();
  runApp(LoadingPage(update: SelfUpdater.instance.progress));
}

/// Whether a desktop build may fetch a newer release while the loading
/// window is up and restart into it before the app opens (see
/// docs/updating.md). Only a no stops it: whoever installed Rooster wants
/// the current one, and not having answered yet is not a no.
Future<bool> _updateWanted() async {
  await preferences.init();
  return preferences.checkForUpdates.value != false;
}

WidgetsBinding ensureBindingInit() {
  ScaledWidgetsFlutterBinding.ensureInitialized(
    scaleFactor: (deviceSize) {
      return 1;
    },
  );

  return WidgetsFlutterBinding.ensureInitialized();
}

/// Initializes the bare necessities for the app to run in headless mode
Future<void> initNecessary() async {
  // The desktop adapters start their single authenticated CEF host lazily
  // on the first surface open; constructing them here makes the public
  // runtime available to desktop callers without starting a process during
  // startup. Windows uses named pipes, Linux uses an owner-only Unix socket.
  if (PlatformUtils.isWindows) {
    browserRuntime ??= WindowsBrowserRuntime();
  } else if (PlatformUtils.isLinux) {
    browserRuntime ??= LinuxBrowserRuntime();
  }

  fileCache = FileCache.getFileCacheInstance();

  // Preferences, the database isolate, and global config are independent:
  // run them in parallel instead of sequentially.
  await Future.wait([
    preferences.init().then((_) => AppLanguage.load()),
    initDatabaseServer().then((_) async {
      if (fileCache != null) await fileCache!.init();
    }),
    GlobalConfig.init(),
  ]);

  clientManager = await ClientManager.init();
  Diagnostics.setPostInit();

  // Run cache expiration after ClientManager.init() so it does not delay
  // startup; the indexed last_accessed_timestamp query is sub-millisecond when
  // no entries are expired, and running it immediately ensures the cache
  // schema opens cleanly without leaving a dangling timer across restarts.
  final cache = fileCache;
  if (cache != null) {
    unawaited(cache.clean().catchError((Object e, StackTrace s) {
      Log.onError(e, s, content: "Could not clean file cache");
    }));
  }

  shortcutsManager.init();
  NotificationManager.init();

  NeedsPostLoginInit.doPostLoginInit();
}

/// Initializes everything that is needed to run in GUI mode
Future<void> initGuiRequirements() async {
  isHeadless = false;

  // Give desktop more decoded-image headroom so switching rooms or viewing a
  // photo does not evict visible avatars and thumbnails.
  final imageCache = PaintingBinding.instance.imageCache;
  imageCache.maximumSize = 1500;
  final isDesktop =
      PlatformUtils.isWindows || PlatformUtils.isLinux || PlatformUtils.isMacOS;
  imageCache.maximumSizeBytes = isDesktop ? 200 << 20 : 120 << 20;

  // The app has its own right-click menus (messages, rooms, members); in
  // the browser the page's own menu would open over them.
  if (kIsWeb) await BrowserContextMenu.disableContextMenu();

  MediaKit.ensureInitialized();
  AppLanguage.follow();

  UnicodeEmojis.load();

  // The room list names the games people play from outside the call too.
  registerSunnySidePutt();

  tiamat.getAppScale = () {
    return preferences.appScale.value;
  };
}

/// Initializes gui requirements and launches the gui
Future<void> startGui() async {
  String? initialRoomId;
  String? initialClientId;

  await initGuiRequirements();
  AppRefresh.init();

  // The picked microphone and speakers, before anything plays: WebRTC only
  // moves to a new output device when playout next starts, so setting it
  // once a call is already running is too late. Not awaited — nothing here
  // waits on the audio devices to draw a window — but joining a call waits
  // on its own call to this.
  unawaited(WebrtcDefaultDevices.apply().catchError((Object e, StackTrace s) {
    Log.onError(e, s, content: "Could not apply the saved audio devices");
  }));

  if (PlatformUtils.isAndroid) {
    enableEdgeToEdge();

    var initialIntent = await ReceiveIntent.getInitialIntent();
    ReceiveIntent.receivedIntentStream.listen((event) {
      Log.i("Received intent: ${initialIntent}");
      var uri = AndroidIntentHelper.getUriFromIntent(event);
      if (uri is OpenRoomURI) {
        EventBus.doOpenRoom(uri.roomId, clientId: uri.clientId);
      }
    });

    Log.i("Initial intent: ${initialIntent}");

    var uri = AndroidIntentHelper.getUriFromIntent(initialIntent);

    if (uri is OpenRoomURI) {
      initialClientId = uri.clientId;
      initialRoomId = uri.roomId;
    }
  }

  double scale = preferences.appScale.value;

  ScaledWidgetsFlutterBinding.instance.scaleFactor = (deviceSize) {
    return scale;
  };

  var initialTheme = await preferences.resolveTheme();

  if (preferences.checkForUpdates.value == null &&
      UpdateChecker.shouldCheckForUpdates) {
    FirstTimeSetup.registerPostLoginSetup(UpdateCheckerSetup());
  }

  if (PlatformUtils.isAndroid) {
    var roomsListCache = Map<String, List<String>>.new();
    for (var client in clientManager!.clients) {
      roomsListCache[client.identifier] =
          client.rooms.map((i) => i.identifier).toList();
    }

    preferences.storeRoomsListCache(roomsListCache);
  }

  await WindowManagement.openMainWindow();
  runApp(App(
    clientManager: clientManager!,
    initialTheme: initialTheme,
    initialClientId: initialClientId,
    initialRoom: initialRoomId,
  ));

  WindowManagement.init().then((_) {
    Subplatforms.init();
  });
  VoiceControlSurfaces.init();
}

void enableEdgeToEdge() async {
  var theme = await preferences.resolveTheme();
  SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.edgeToEdge); // Enable Edge-to-Edge on Android 10+
  SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      systemNavigationBarColor:
          Colors.transparent, // Setting a transparent navigation bar color
      systemNavigationBarContrastEnforced: true, // Default
      systemNavigationBarIconBrightness: theme.brightness == Brightness.dark
          ? Brightness.light
          : Brightness.dark));
}

// Flutter only binds Ctrl+V to paste on Windows and Linux. Ctrl+Shift+V is
// what people press for "paste as plain text", and Shift+Insert is what some
// clipboard managers send. A browser already pastes on these itself.
final Map<ShortcutActivator, Intent>? _appShortcuts = BuildConfig.WEB
    ? null
    : {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.keyV,
            control: true,
            shift: true): const PasteTextIntent(SelectionChangedCause.keyboard),
        const SingleActivator(LogicalKeyboardKey.insert, shift: true):
            const PasteTextIntent(SelectionChangedCause.keyboard),
      };

final List<Locale> _supportedLocales =
    Languages.supported.map((language) => language.locale).toList();

class App extends StatelessWidget {
  const App(
      {super.key,
      required this.clientManager,
      this.initialTheme,
      this.initialRoom,
      this.initialClientId});
  final ThemeData? initialTheme;
  final ClientManager clientManager;

  final String? initialRoom;
  final String? initialClientId;

  @override
  Widget build(BuildContext context) {
    return CustomSafeArea(
      child: OverlayWindowsManager(
        child: FocusNodeMonitor(
          child: TextScaleChanger(
            child: ThemeChanger(
                shouldFollowSystemTheme: () =>
                    preferences.shouldFollowSystemTheme.value,
                getDarkTheme: () {
                  return preferences.resolveTheme(
                      overrideBrightness: Brightness.dark);
                },
                getLightTheme: () {
                  return preferences.resolveTheme(
                      overrideBrightness: Brightness.light);
                },
                initialTheme: initialTheme ?? ThemeDark.theme,
                materialAppBuilder: (context, theme) {
                  // The Material widgets' own strings (text selection, date
                  // pickers) follow the language picked in settings.
                  return ValueListenableBuilder<Language>(
                    valueListenable: AppLanguage.current,
                    builder: (context, language, _) => MaterialApp(
                      title: BuildConfig.app,
                      theme: theme,
                      locale: language.locale,
                      supportedLocales: _supportedLocales,
                      localizationsDelegates:
                          GlobalMaterialLocalizations.delegates,
                      showPerformanceOverlay:
                          preferences.showPerformanceOverlay.value,
                      debugShowCheckedModeBanner: false,
                      shortcuts: _appShortcuts,
                      navigatorKey: navigator,
                      builder: (context, child) => Provider<ClientManager>(
                        create: (context) => clientManager,
                        child: child,
                      ),
                      home: AppView(
                        clientManager: clientManager,
                        initialClientId: initialClientId,
                        initialRoom: initialRoom,
                      ),
                    ),
                  );
                }),
          ),
        ),
      ),
    );
  }
}

class AppView extends StatefulWidget {
  const AppView(
      {required this.clientManager,
      super.key,
      this.initialClientId,
      this.initialRoom});
  final ClientManager clientManager;
  final String? initialRoom;
  final String? initialClientId;

  @override
  State<AppView> createState() => _AppViewState();
}

class _AppViewState extends State<AppView> {
  StreamSubscription? _onClientRemovedSubscription;
  StreamSubscription? _onClientAddedSubscription;
  late bool isInitiallyLoggedIn;

  @override
  void initState() {
    super.initState();
    _onClientRemovedSubscription =
        widget.clientManager.onClientRemoved.stream.listen((_) {
      if (!widget.clientManager.isLoggedIn()) {
        navigator.currentState?.popUntil((route) => route.isFirst);
        setState(() {});
      }
    });
    _onClientAddedSubscription =
        widget.clientManager.onClientAdded.stream.listen((_) {
      setState(() {});
    });

    isInitiallyLoggedIn = widget.clientManager.isLoggedIn();
  }

  @override
  void dispose() {
    _onClientRemovedSubscription?.cancel();
    _onClientAddedSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return widget.clientManager.isLoggedIn()
        ? MainPage(
            widget.clientManager,
            initialClientId: widget.initialClientId,
            initialRoom: widget.initialRoom,
            wasLoggedInAtStartup: isInitiallyLoggedIn,
          )
        : LoginPage(onSuccess: (_) {
            setState(() {});
          });
  }
}

class AppStarter with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.detached) return;
    if (loading != null) {
      await loading;
    }

    if (isHeadless) {
      startGui();
    }

    super.didChangeAppLifecycleState(state);
  }
}
