#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "quick_capture.h"
#include "shell_integration.h"

#ifndef WM_CLIPBOARDUPDATE
#define WM_CLIPBOARDUPDATE 0x031D
#endif

FlutterWindow::FlutterWindow(const flutter::DartProject &project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  if (quick_capture_) {
    quick_capture_->Shutdown();
    quick_capture_.reset();
  }
  if (shell_integration_) {
    shell_integration_->Shutdown();
    shell_integration_.reset();
  }
  flutter_controller_.reset();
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
  quick_capture_ = std::make_unique<QuickCapture>(GetHandle());
  quick_capture_->Initialize(flutter_controller_->engine()->messenger());
  shell_integration_ = std::make_unique<ShellIntegration>(GetHandle());
  shell_integration_->Initialize(flutter_controller_->engine()->messenger());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  const bool capture_active =
      quick_capture_ && quick_capture_->IsCaptureActive();
  if (quick_capture_) {
    quick_capture_->Shutdown();
  }
  if (shell_integration_) {
    shell_integration_->Shutdown();
  }
  // Если в этот момент выполняется модальный цикл захвата области, не
  // уничтожаем движок до завершения вызова канала (ответ уйдёт в живой
  // messenger); ~FlutterWindow освободит контроллер после выхода из цикла.
  if (flutter_controller_ && !capture_active) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Сворачивание в трей при закрытии: если трей включён и это не «Выход» из
  // меню трея/завершение сеанса, окно скрывается, приложение продолжает работу.
  if (message == WM_CLOSE && shell_integration_ &&
      shell_integration_->ShouldHideOnClose()) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
  if ((message == WM_QUERYENDSESSION || message == WM_ENDSESSION) &&
      shell_integration_) {
    shell_integration_->OnSessionEnding();
  }
  if (shell_integration_ && shell_integration_->HandleTaskbarCreated(message)) {
    return 0;
  }
  if (message == ShellIntegration::kTrayCallbackMessage && shell_integration_ &&
      shell_integration_->HandleTrayMessage(wparam, lparam)) {
    return 0;
  }
  if (message == WM_COPYDATA && shell_integration_) {
    const auto *data = reinterpret_cast<const COPYDATASTRUCT *>(lparam);
    if (data != nullptr &&
        data->dwData == ShellIntegration::kSecondInstanceCopyData &&
        data->lpData != nullptr && data->cbData >= sizeof(wchar_t) &&
        data->cbData <= 64 * 1024) {
      const size_t count = data->cbData / sizeof(wchar_t);
      std::wstring command_line(static_cast<const wchar_t *>(data->lpData),
                                count);
      while (!command_line.empty() && command_line.back() == L'\0') {
        command_line.pop_back();
      }
      shell_integration_->HandleSecondInstanceCommandLine(command_line);
      return TRUE;
    }
  }

  // Глобальные хоткеи и уведомления буфера обмена обрабатываем до Flutter и
  // DefWindowProc.
  if (message == WM_HOTKEY && quick_capture_ &&
      quick_capture_->HandleHotkeyMessage(wparam)) {
    return 0;
  }
  if (message == WM_CLIPBOARDUPDATE && quick_capture_) {
    return 0;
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
  case WM_CLOSE:
    if (quick_capture_) {
      quick_capture_->CancelCapture();
    }
    break;
  case WM_FONTCHANGE:
    if (flutter_controller_) {
      flutter_controller_->engine()->ReloadSystemFonts();
    }
    break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
