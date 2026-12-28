#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // Single-instance mutex в рамках сессии пользователя. Повторный запуск
  // (например, из контекстного меню Проводника) пересылает командную строку
  // уже запущенному окну через WM_COPYDATA и завершается.
  HANDLE single_instance =
      ::CreateMutexW(nullptr, FALSE, L"Local\\OmniForge.SingleInstance");
  if (single_instance != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = nullptr;
    for (int attempt = 0; attempt < 50 && existing == nullptr; ++attempt) {
      existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
      if (existing == nullptr) {
        ::Sleep(40);
      }
    }
    if (existing != nullptr) {
      const wchar_t *raw_command_line = ::GetCommandLineW();
      if (raw_command_line != nullptr) {
        const size_t length = wcslen(raw_command_line) + 1;
        if (length <= 32768) {
          COPYDATASTRUCT data{};
          data.dwData = 0x4F463031;
          data.cbData = static_cast<DWORD>(length * sizeof(wchar_t));
          data.lpData = const_cast<wchar_t *>(raw_command_line);
          DWORD_PTR result = 0;
          ::SendMessageTimeoutW(existing, WM_COPYDATA, 0,
                                reinterpret_cast<LPARAM>(&data),
                                SMTO_ABORTIFHUNG | SMTO_BLOCK, 2000, &result);
        }
      }
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      }
      ::ShowWindow(existing, SW_SHOW);
      ::SetForegroundWindow(existing);
    }
    ::CloseHandle(single_instance);
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"omniforge", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (single_instance != nullptr) {
    ::CloseHandle(single_instance);
  }
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
