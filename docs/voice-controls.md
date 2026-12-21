# Call controls outside the window

In a call, someone working in another window can mute, deafen or leave the
call without bringing Rooster to the front. On Windows the controls are the
buttons under the taskbar thumbnail, as Discord has them; elsewhere they are
the nearest thing each platform has (issue #146). The research behind this,
with sources, is `docs/research/issue-146-voice-taskbar-controls.md`.

## What the controls do

The behaviour follows Discord's, read from its client code:

- They show while in a call, from the moment it is joined (still connecting
  included), and go when it ends. A call that is only ringing is not one.
- Mute shows the slashed mic while muted *or deafened*. Its label is "Mute"
  or "Unmute".
- Deafen shows the slashed headset while deafened. Its label is "Deafen" or
  "Undeafen".
- Disconnect leaves every call the user is in, but does not decline one that
  is ringing (`CallManager.disconnect`).
- Deafening keeps the mute underneath, and undeafening goes back to it:
  someone who muted and then deafened is still muted afterwards. Unmuting
  while deafened undeafens too. `DeafenRule` holds this, and both kinds of
  session use it, so the call panel, the shortcuts and the tray behave the
  same way.

## Where the state comes from

`lib/utils/voice_controls/`:

| File | What it does |
| --- | --- |
| `voice_controls.dart` | `VoiceCallState`: the sessions reduced to in call / muted / deafened, the controls to show, and `press` |
| `voice_call_watcher.dart` | The one watcher every surface listens to. It tells them when the state changes, and presses what they report |
| `voice_control_surfaces.dart` | Starts the surfaces for this platform |

The tray (`lib/utils/voice_tray.dart`) uses the same watcher, and its menu
has the same three controls. Its mic is grey while we are quiet and green
while we are heard talking (`VoiceCallWatcher.speaking`, read on the calls'
200 ms volume tick, which only the tray turns on with `watchSpeaking`: it
flips with every word, and the other surfaces would redraw for nothing).

## Per platform

| Platform | Surface | Where |
| --- | --- | --- |
| Windows 10/11 | Buttons under the taskbar thumbnail | `taskbar_thumbnail.dart`, `rooster/windows/runner/voice_thumb_bar.cpp` |
| macOS | The Dock menu | `dock_menu.dart`, `rooster/macos/Runner/AppDelegate.swift` |
| Linux, every launcher | The desktop file's actions: ToggleMute, ToggleDeafen, Disconnect | `rooster/linux/flatpak/*.desktop`, `rooster/linux/debian/.../*.desktop` |
| Linux, Ubuntu Dock / Dash to Dock / Plank | A LauncherEntry quicklist with labels that follow the call | `launcher_quicklist.dart` |
| Android | A notification for as long as the call goes on | `android_call_service.dart`, `CallService.kt` |
| Linux, any SNI tray | The tray menu | `voice_tray.dart` |
| Chrome, Edge 116+, Firefox 151+ | A floating controls panel (Document Picture-in-Picture), from the call panel's pop-out button; Chrome 120+ also opens it when the tab is left mid-call | `browser_call_controls.dart`, `web/` |
| Browsers with the Media Session call actions (Safari 18.4+, Chrome) | `togglemicrophone`, `hangup`, `setMicrophoneActive` | `web/browser_call_controls_web.dart` |

### Windows

- The runner adds the three buttons whenever the window gets a taskbar
  button: the first show, a show after hiding, and Explorer restarting. After
  that it only updates them. Windows cannot remove buttons, so outside a call
  they are hidden.
- A click arrives as `WM_COMMAND` / `THBN_CLICKED`. The runner handles it
  before the plugins, because `tray_manager` passes every `WM_COMMAND` on as a
  menu click.
- Dart draws the icons: the call panel's Material glyphs, at the size the
  taskbar asks for (`SM_CXICON` at the window's DPI). The colours:
  - The taskbar follows "Windows mode" (`SystemUsesLightTheme`), not the app
    mode or Rooster's own theme, so the icons do too. They use WinUI's
    `TextFillColorPrimary`, and `SystemFillColorCritical` while muted or
    deafened.
  - A contrast theme gets `COLOR_BTNTEXT` for every glyph, and no red. The
    slash alone tells the state.
  - Theme, contrast or DPI changing (`WM_SETTINGCHANGE`, `WM_SYSCOLORCHANGE`,
    `WM_THEMECHANGED`, `WM_DPICHANGED`) redraws them straight away.

### macOS

- The Dock asks for its menu each time it opens it (`applicationDockMenu`).
  The runner builds it from the last items Dart sent: nothing outside a call.
- The items are text whose label changes (Mute / Unmute), as Apple's
  guidelines suggest for toggles. Dock menus do not reliably draw icons or
  checkmarks, and the system draws the text in its own light or dark look.
- Choosing an item does not bring the window forward.

### Linux

- No Linux shell has buttons on window thumbnails.
- The desktop file's actions run `rooster --shortcut <name>`. `linux/shortcuts.h`
  sends that to the running app over D-Bus
  (`com.pondlabs.rooster.Shortcuts`) and exits before GTK starts. Actions are
  static, so their labels cannot follow the call. They carry symbolic icon
  names, which the shell draws in its own theme.
- The quicklist is a `com.canonical.dbusmenu` menu announced with
  `com.canonical.Unity.LauncherEntry.Update`. KDE Plasma and plain GNOME Shell
  ignore quicklists and show the actions instead. The Flatpak needs
  `--talk-name=com.canonical.Unity` to see a dock come up after Rooster;
  sending the signal needs no permission.
- The tray icon files are named for the app (`rooster_tray_idle.png`,
  `_live`, `_speaking`, `_muted`). KDE Plasma's tray looks the file's name up in the icon
  theme before it reads the file, so `idle.png` and `live.png` showed the
  theme's Python IDLE and Outlook icons (MacTahoe, WhiteSur, Papirus). No
  dashes either: theme lookups fall back from `a-b` to `a`.

### Browser

- The Media Session has no action for deafening. Chrome only draws its call
  buttons in a *video* picture-in-picture window, which a voice call does not
  have. That is why the panel exists.
- The panel is plain DOM, because Flutter cannot draw into a second document
  yet. It follows the browser's light or dark look and `forced-colors` live,
  through CSS.
- Above its buttons it lists who is in the call, with a green ring on whoever
  is talking: it is the browser's in-game overlay (`docs/game-overlay.md`).
  The rows are kept from one render to the next, so the avatars (blob URLs
  of the same circles the native overlay draws) do not reload.

### Android

- Android silences the microphone soon after an app leaves the screen, and may
  end the app, unless it runs a foreground service of the `microphone` type.
  `android_call_service.dart` follows the same watcher and runs one
  (`CallService.kt`) from joining to leaving, with its notification: tapping it
  opens the app. The controls are not in the notification yet.
- The service starts with the app on screen, the only time Android gives it
  the microphone. Without the permission to record it runs as
  `mediaPlayback`, so the call is still heard, and takes the microphone type
  when the app is back on screen (`MainActivity.onResume`), which is also
  where the permission question returns to.
- Swiping the app away from the recent apps stops the service.
- Screen sharing keeps its own service (`flutter_background`, type
  `mediaProjection`): that type needs the user's consent to capture, which a
  plain call does not have.

## Checking by hand

- Linux quicklist: `dbus-monitor --session "interface='com.canonical.Unity.LauncherEntry'"`
  shows the announcement. Then
  `gdbus call --session --dest <sender> --object-path /com/pondlabs/rooster/Quicklist --method com.canonical.dbusmenu.GetLayout -- 0 -1 '@as []'`
  shows the menu.
- Linux actions: `rooster --shortcut toggle_mute` (or `toggle_deafen`,
  `disconnect`) against a running instance.
- Android: join a call, lock the phone for two minutes and keep talking; the
  others must still hear you. `adb shell dumpsys activity services
  com.pondlabs.rooster` lists `CallService` with its types.
