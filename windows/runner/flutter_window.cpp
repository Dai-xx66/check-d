#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "desktop_multi_window/desktop_multi_window_plugin.h"

namespace {

class MiniWindowFrame {
 public:
  explicit MiniWindowFrame(HWND window) : window_(window) {}

  void SetCornerRadius(int radius) {
    corner_radius_ = radius;
    UpdateRegion();
  }

  void UpdateRegion() {
    if (corner_radius_ == 0 || applying_region_ || IsIconic(window_)) {
      return;
    }

    RECT bounds;
    if (!GetWindowRect(window_, &bounds)) {
      return;
    }
    const int dpi = static_cast<int>(GetDpiForWindow(window_));
    const int diameter = MulDiv(corner_radius_, dpi, USER_DEFAULT_SCREEN_DPI / 2);
    if (diameter <= 0) {
      return;
    }
    HRGN region = CreateRoundRectRgn(0, 0, bounds.right - bounds.left,
                                     bounds.bottom - bounds.top, diameter,
                                     diameter);
    if (!region) {
      return;
    }

    // Updating the region can synchronously dispatch another window message.
    applying_region_ = true;
    const bool applied =
        SetWindowRgn(window_, region, IsWindowVisible(window_)) != 0;
    applying_region_ = false;
    if (!applied) {
      DeleteObject(region);
    }
  }

 private:
  HWND window_;
  int corner_radius_ = 0;
  bool applying_region_ = false;
};

void RegisterMiniWindowFrame(flutter::FlutterViewController* controller) {
  auto* registrar = flutter::PluginRegistrarManager::GetInstance()
                        ->GetRegistrar<flutter::PluginRegistrarWindows>(
                            controller->engine()->GetRegistrarForPlugin(
                                "CheckDMiniWindowFrame"));
  auto frame = std::make_shared<MiniWindowFrame>(
      GetAncestor(controller->view()->GetNativeWindow(), GA_ROOT));
  flutter::MethodChannel<> channel(registrar->messenger(),
                                   "check_d/mini_window_frame",
                                   &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([frame](const auto& call, auto result) {
    if (call.method_name() != "setCornerRadius") {
      result->NotImplemented();
      return;
    }
    const auto* radius = std::get_if<int32_t>(call.arguments());
    if (!radius || *radius <= 0) {
      result->Error("invalid_radius", "A positive corner radius is required.");
      return;
    }
    frame->SetCornerRadius(*radius);
    result->Success();
  });
  registrar->RegisterTopLevelWindowProcDelegate(
      [frame](HWND, UINT message, WPARAM wparam,
              LPARAM) -> std::optional<LRESULT> {
        if (message == WM_DPICHANGED ||
            (message == WM_SIZE && wparam != SIZE_MINIMIZED)) {
          frame->UpdateRegion();
        }
        return std::nullopt;
      });
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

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
  DesktopMultiWindowSetWindowCreatedCallback([](void *controller) {
    auto *flutter_view_controller =
        reinterpret_cast<flutter::FlutterViewController *>(controller);
    RegisterPlugins(flutter_view_controller->engine());
    RegisterMiniWindowFrame(flutter_view_controller);
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
