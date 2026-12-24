#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "call_ducking.h"
#include "flutter/generated_plugin_registrant.h"
#include "instance_lock.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

// ROOSTER: quitting posts the quit message without destroying the window first
// (window_manager's destroy()), so OnDestroy has not run when main's stack
// unwinds. Without it here, the controller went by unique_ptr's destructor,
// which leaves the pointer set: the engine's child window told this one it was
// going, MessageHandler passed that on to the half destroyed controller, and
// the engine read its view through null. Every quit ended in an access
// violation (flutter_windows.dll, FlutterWindowsView::GetEngine).
FlutterWindow::~FlutterWindow() {
  FlutterWindow::OnDestroy();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // ROOSTER: call controls under the taskbar thumbnail (issue #146).
  voice_thumb_bar_ = std::make_unique<VoiceThumbBar>(
      GetHandle(), flutter_controller_->engine()->messenger());

  // ROOSTER: the in-game overlay. Only its channel until Dart starts it.
  game_overlay_ = std::make_unique<GameOverlay>(
      flutter_controller_->engine()->messenger());

  // ROOSTER: a Rooster that is closing gives the instance lock up, so the
  // next launch is a new start and not a second copy of this one
  // (SingleInstance.leave).
  instance_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.pondlabs.rooster/instance",
          &flutter::StandardMethodCodec::GetInstance());
  instance_channel_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "leave") {
      LeaveInstanceLock();
      result->Success();
    } else {
      result->NotImplemented();
    }
  });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
    // ROOSTER: Dart has drawn its loading page; the stand-in goes.
    if (splash_) {
      DestroyWindow(splash_);
      splash_ = nullptr;
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  // ROOSTER: the thumbnail buttons', the overlay's and the instance lock's
  // channels go before the engine they are on.
  voice_thumb_bar_ = nullptr;
  game_overlay_ = nullptr;
  instance_channel_ = nullptr;
  // Assigning null clears the pointer before it destroys what was there, so
  // the messages this sends to the window find no controller.
  flutter_controller_ = nullptr;

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // ROOSTER: the thumbnail buttons first, so no plugin takes their clicks
  // (tray_manager passes every WM_COMMAND on as a menu click).
  if (voice_thumb_bar_) {
    std::optional<LRESULT> result =
        voice_thumb_bar_->HandleMessage(hwnd, message, wparam, lparam);
    if (result) {
      return *result;
    }
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      // ROOSTER: sent to every window, also before the engine is there and
      // after it has gone.
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    // ROOSTER: a speaker or microphone plugged in gets the opt-out too.
    case WM_DEVICECHANGE:
      OptOutOfCallDucking();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
