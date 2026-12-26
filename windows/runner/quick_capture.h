#ifndef RUNNER_QUICK_CAPTURE_H_
#define RUNNER_QUICK_CAPTURE_H_

#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

// Нативный слой быстрого захвата OmniForge (Screen OCR и OCR из буфера обмена).
//
// Регистрирует MethodChannel `com.thodstein.omniforge/quick_capture`:
// ping, configureHotkeys, clearHotkeys, startRegionCapture,
// readClipboardImage, readClipboardFiles, readClipboardText, clipboardFormats.
//
// Глобальные горячие клавиши регистрируются через RegisterHotKey на главном
// окне; WM_HOTKEY транслируется в событие канала `onHotkey` с id
// `screenOcr`/`clipboardOcr`.
class QuickCapture {
public:
  static constexpr const char *kChannelName =
      "com.thodstein.omniforge/quick_capture";

  explicit QuickCapture(HWND host_window);
  ~QuickCapture();

  QuickCapture(const QuickCapture &) = delete;
  QuickCapture &operator=(const QuickCapture &) = delete;

  // Регистрирует MethodChannel и слушатель буфера обмена. Вызывать один раз на
  // платформенном потоке после создания окна и инициализации движка.
  void Initialize(flutter::BinaryMessenger *messenger);

  // Снимает хоткеи, отменяет активный захват, удаляет слушатель буфера и
  // освобождает канал (отложенно, если сейчас идёт модальный цикл захвата).
  void Shutdown();

  // Обработка WM_HOTKEY (id 1 — screenOcr, id 2 — clipboardOcr).
  // Возвращает true, если сообщение относилось к быстрому захвату.
  bool HandleHotkeyMessage(WPARAM wparam);

  // Отменяет активный захват области (если он есть).
  void CancelCapture();

  bool IsCaptureActive() const { return capturing_; }

private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleConfigureHotkeys(
      const flutter::EncodableValue *arguments,
      flutter::MethodResult<flutter::EncodableValue> *result);
  void
  HandleClearHotkeys(flutter::MethodResult<flutter::EncodableValue> *result);
  void HandleStartRegionCapture(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleReadClipboardImage(
      flutter::MethodResult<flutter::EncodableValue> *result);
  void HandleReadClipboardFiles(
      flutter::MethodResult<flutter::EncodableValue> *result);
  void HandleReadClipboardText(
      flutter::MethodResult<flutter::EncodableValue> *result);
  void HandleClipboardFormats(
      flutter::MethodResult<flutter::EncodableValue> *result);

  void UnregisterAllHotkeys();
  bool OpenClipboardWithRetry();
  void RemoveClipboardListener();
  void ReleaseChannel();

  HWND host_window_ = nullptr;
  bool clipboard_listener_added_ = false;
  bool capturing_ = false;
  bool cancel_requested_ = false;
  bool shutting_down_ = false;
  HWND overlay_window_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif // RUNNER_QUICK_CAPTURE_H_
