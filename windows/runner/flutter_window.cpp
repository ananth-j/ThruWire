#include "flutter_window.h"

#include <optional>
#include <cstdint>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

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
  const HWND flutter_view = flutter_controller_->view()->GetNativeWindow();
  // Exclude embedded child windows (e.g. scrcpy) when Flutter repaints so the
  // mirror pane background does not paint over the native video surface.
  const LONG_PTR view_style = GetWindowLongPtrW(flutter_view, GWL_STYLE);
  SetWindowLongPtrW(flutter_view, GWL_STYLE, view_style | WS_CLIPCHILDREN);
  SetChildContent(flutter_view);

  scrcpy_channel_ = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "ThruWire/scrcpy_embed",
      &flutter::StandardMethodCodec::GetInstance());
  scrcpy_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "attach") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Error("bad_args", "Expected a map of window bounds");
            return;
          }
          const auto get_number = [args](const char* key) -> int {
            const auto it = args->find(flutter::EncodableValue(key));
            if (it == args->end()) return 0;
            if (const auto* value = std::get_if<int32_t>(&it->second)) {
              return *value;
            }
            if (const auto* value = std::get_if<int64_t>(&it->second)) {
              return static_cast<int>(*value);
            }
            return 0;
          };
          const auto it = args->find(flutter::EncodableValue("title"));
          if (it == args->end() ||
              !std::holds_alternative<std::string>(it->second)) {
            result->Error("bad_args", "Expected scrcpy window title");
            return;
          }
          const auto title = std::get<std::string>(it->second);
          const auto wide_title = std::wstring(title.begin(), title.end());
          const auto existing_it = scrcpy_windows_.find(wide_title);
          const bool already_attached =
              existing_it != scrcpy_windows_.end() &&
              IsWindow(existing_it->second);
          HWND target = already_attached ? existing_it->second : nullptr;
          if (!target) {
            if (existing_it != scrcpy_windows_.end()) {
              scrcpy_windows_.erase(existing_it);
            }
            // FindWindowW only matches top-level windows, so it is only used
            // until the scrcpy window is reparented into this Flutter view.
            target = FindWindowW(nullptr, wide_title.c_str());
          }
          if (!target) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          if (!already_attached) {
            // scrcpy creates its SDL window hidden at 0x0 and only shows it
            // after the first video frame arrives. Wait until it is visible
            // and sized so we don't reparent an uninitialized surface.
            RECT target_rect{};
            if (!IsWindowVisible(target) ||
                !GetClientRect(target, &target_rect) ||
                target_rect.right <= target_rect.left ||
                target_rect.bottom <= target_rect.top) {
              result->Success(flutter::EncodableValue(false));
              return;
            }
            const HWND parent = flutter_controller_->view()->GetNativeWindow();
            const LONG_PTR original_style =
                GetWindowLongPtrW(target, GWL_STYLE);
            // Update window styles before SetParent per Win32 guidelines.
            SetWindowLongPtrW(
                target, GWL_STYLE,
                (original_style | WS_CHILD | WS_CLIPSIBLINGS |
                 WS_CLIPCHILDREN) &
                    ~(WS_POPUP | WS_CAPTION | WS_THICKFRAME | WS_BORDER |
                      WS_DLGFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX |
                      WS_SYSMENU));
            SetLastError(0);
            const HWND previous_parent = SetParent(target, parent);
            const DWORD err = GetLastError();
            if (!previous_parent && err != 0) {
              SetWindowLongPtrW(target, GWL_STYLE, original_style);
              result->Error("set_parent_failed",
                            "Failed to embed scrcpy window (error " +
                                std::to_string(err) + ")");
              return;
            }
            scrcpy_windows_[wide_title] = target;
          }
          const int x = get_number("x");
          const int y = get_number("y");
          const int width = get_number("width");
          const int height = get_number("height");
          SetWindowPos(target, HWND_TOP, x, y, width, height,
                       SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_FRAMECHANGED);
          if (!already_attached) {
            RedrawWindow(target, nullptr, nullptr,
                         RDW_INVALIDATE | RDW_ALLCHILDREN);
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "detach") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (args) {
            const auto it = args->find(flutter::EncodableValue("title"));
            if (it != args->end() &&
                std::holds_alternative<std::string>(it->second)) {
              const auto title = std::get<std::string>(it->second);
              const auto wide_title = std::wstring(title.begin(), title.end());
              const auto window_it = scrcpy_windows_.find(wide_title);
              if (window_it != scrcpy_windows_.end()) {
                if (IsWindow(window_it->second)) {
                  PostMessageW(window_it->second, WM_CLOSE, 0, 0);
                }
                scrcpy_windows_.erase(window_it);
              }
            }
          }
          result->Success();
          return;
        }
        result->NotImplemented();
      });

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
  for (const auto& entry : scrcpy_windows_) {
    const auto window = entry.second;
    if (IsWindow(window)) {
      PostMessageW(window, WM_CLOSE, 0, 0);
    }
  }
  scrcpy_windows_.clear();
  scrcpy_channel_.reset();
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
