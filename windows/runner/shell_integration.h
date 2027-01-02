#ifndef RUNNER_SHELL_INTEGRATION_H_
#define RUNNER_SHELL_INTEGRATION_H_

#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <cstdint>
#include <memory>
#include <string>

// Нативный слой системной интеграции OmniForge для Windows:
//  - контекстное меню Проводника в HKCU\Software\Classes\*\shell\OmniForge
//    (каскадное подменю: статические команды «Распознать текст», «Сжать PDF»,
//    «Конвертировать в PDF», «Открыть в OmniForge» + топ-5 пайплайнов
//    пользователя, без прав администратора; команды передают --action
//    ocr|compress|topdf и пути файлов в запущенный экземпляр);
//  - значок в системном трее (показ окна, меню «Показать OmniForge» / «Выход»,
//    сворачивание окна в трей при закрытии);
//  - события onTrayEvent {event: "show" | "exit"} в Dart.
//
// Канал: com.thodstein.omniforge/windows_shell
//  - ping → {available: true, platform: "windows"}
//  - registerContextMenu {pipelines: [{id, title}, ...]} → {ok: true, count} |
//    {ok: false, error, message}
//  - clearContextMenu → {ok: true} | {ok: false, error, message}
//  - setTrayEnabled {enabled, tooltip?} → {ok: true, enabled} |
//    {ok: false, error, message}
class ShellIntegration {
public:
  static constexpr const char *kChannelName =
      "com.thodstein.omniforge/windows_shell";

  // Callback-сообщение значка трея (WM_APP + 0x60; не пересекается с
  // quick_capture: WM_APP + 0x51).
  static constexpr UINT kTrayCallbackMessage = WM_APP + 0x60;

  // Идентификатор WM_COPYDATA с командной строкой второго экземпляра
  // (single-instance mutex в main.cpp → уже запущенное окно).
  static constexpr ULONG_PTR kSecondInstanceCopyData = 0x4F463031;

  explicit ShellIntegration(HWND host_window);
  ~ShellIntegration();

  ShellIntegration(const ShellIntegration &) = delete;
  ShellIntegration &operator=(const ShellIntegration &) = delete;

  // Создаёт MethodChannel и регистрирует сообщение TaskbarCreated. Вызывать на
  // платформенном потоке после создания окна и инициализации движка.
  void Initialize(flutter::BinaryMessenger *messenger);

  // Идемпотентно удаляет значок трея и освобождает канал.
  void Shutdown();

  // Обрабатывает callback-сообщение значка трея (kTrayCallbackMessage).
  // Возвращает true, если сообщение относилось к трею.
  bool HandleTrayMessage(WPARAM wparam, LPARAM lparam);

  // true, если окно нужно скрыть в трей вместо закрытия: трей включён и
  // реально отображается, а принудительный выход («Выход» / завершение сеанса)
  // не запрошен.
  bool ShouldHideOnClose() const;

  // Завершение сеанса Windows (WM_QUERYENDSESSION / WM_ENDSESSION): закрытие
  // больше не сворачиваем в трей.
  void OnSessionEnding();

  // Пересоздаёт значок трея после перезапуска Проводника (TaskbarCreated).
  bool HandleTaskbarCreated(UINT message);

  // Разбирает командную строку второго запуска (UTF-16, как GetCommandLineW)
  // и отправляет аргументы (без имени исполняемого файла) в Dart событием
  // onStartupArgs для постановки пайплайна из контекстного меню Проводника.
  void HandleSecondInstanceCommandLine(const std::wstring &command_line);

private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleRegisterContextMenu(
      const flutter::EncodableValue *arguments,
      flutter::MethodResult<flutter::EncodableValue> *result);
  void HandleClearContextMenu(
      flutter::MethodResult<flutter::EncodableValue> *result);
  void
  HandleSetTrayEnabled(const flutter::EncodableValue *arguments,
                       flutter::MethodResult<flutter::EncodableValue> *result);

  bool AddOrModifyTrayIcon(const std::wstring &tooltip, DWORD *error);
  void RemoveTrayIcon();
  void ShowMainWindow();
  void ShowTrayMenu();
  void EmitTrayEvent(const char *event);
  void ReleaseChannel();

  HWND host_window_ = nullptr;
  bool shutting_down_ = false;
  bool tray_enabled_ = false;
  bool tray_icon_added_ = false;
  bool force_close_ = false;
  UINT taskbar_created_message_ = 0;
  std::wstring tray_tooltip_ = L"OmniForge";
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif // RUNNER_SHELL_INTEGRATION_H_
