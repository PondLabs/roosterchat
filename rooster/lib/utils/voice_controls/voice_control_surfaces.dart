import 'package:rooster/debug/log.dart';
import 'package:rooster/utils/game_overlay/game_overlay.dart';
import 'package:rooster/utils/voice_controls/android_call_service.dart';
import 'package:rooster/utils/voice_controls/browser_call_controls.dart';
import 'package:rooster/utils/voice_controls/dock_menu.dart';
import 'package:rooster/utils/voice_controls/launcher_quicklist.dart';
import 'package:rooster/utils/voice_controls/taskbar_thumbnail.dart';

/// Starts the call controls outside the window for this platform (issue
/// #146). The tray, which has them in its menu, starts with the window
/// (WindowManagement.init).
class VoiceControlSurfaces {
  static void init() {
    if (TaskbarThumbnail.supported) {
      TaskbarThumbnail.instance.start().catchError((Object e, StackTrace s) {
        Log.onError(e, s, content: "Could not set up the taskbar buttons");
      });
    }

    if (DockMenu.supported) {
      DockMenu.instance.start().catchError((Object e, StackTrace s) {
        Log.onError(e, s, content: "Could not set up the Dock menu");
      });
    }

    if (BrowserCallControls.supported) {
      BrowserCallControls.start().catchError((Object e, StackTrace s) {
        Log.onError(e, s,
            content: "Could not set up the browser call controls");
      });
    }

    if (AndroidCallService.supported) {
      AndroidCallService.instance.start().catchError((Object e, StackTrace s) {
        Log.onError(e, s, content: "Could not set up the call service");
      });
    }

    if (GameOverlay.supported) {
      GameOverlay.instance.start().catchError((Object e, StackTrace s) {
        Log.onError(e, s, content: "Could not set up the in-game overlay");
      });
    }

    // Linux also has the desktop file's actions (linux/flatpak and
    // linux/debian), which need nothing started here.
    if (LauncherQuicklist.supported) {
      LauncherQuicklist.instance.start().catchError((Object e, StackTrace s) {
        Log.onError(e, s, content: "Could not set up the launcher quicklist");
      });
    }
  }
}
