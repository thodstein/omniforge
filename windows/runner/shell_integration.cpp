#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef WINVER
#define WINVER 0x0A00
#endif

#include "shell_integration.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>
#include <windowsx.h>

#include <cwctype>
#include <limits>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "resource.h"
#include "utils.h"

#ifndef NIN_SELECT
#define NIN_SELECT (WM_USER + 0)
#endif
#ifndef NIN_KEYSELECT
#define NIN_KEYSELECT (WM_USER + 1)
#endif

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr wchar_t kMenuKeyPath[] = L"Software\\Classes\\*\\shell\\OmniForge";
constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayMenuShow = 1;
constexpr UINT kTrayMenuExit = 2;
constexpr size_t kMaxMenuItems = 5;
constexpr size_t kMaxPipelineIdLength = 64;
constexpr size_t kMaxTitleLength = 200;
constexpr size_t kMaxTooltipLength = 127;
constexpr int64_t kErrorInvalidArgument = ERROR_INVALID_PARAMETER;

EncodableValue MakeString(const char *value) {
  return EncodableValue(std::string(value));
}

EncodableValue MakeInt(int64_t value) {
  if (value >= std::numeric_limits<int32_t>::min() &&
      value <= std::numeric_limits<int32_t>::max()) {
    return EncodableValue(static_cast<int32_t>(value));
  }
  return EncodableValue(value);
}

const EncodableValue *FindValue(const EncodableMap &map, const char *key) {
  const auto it = map.find(EncodableValue(std::string(key)));
  if (it == map.end()) {
    return nullptr;
  }
  return &it->second;
}

EncodableValue MakeErrorResult(int64_t error, const char *message) {
  EncodableMap map;
  map[MakeString("ok")] = EncodableValue(false);
  map[MakeString("error")] = MakeInt(error);
  map[MakeString("message")] = MakeString(message);
  return EncodableValue(std::move(map));
}

EncodableValue MakeOkResult() {
  EncodableMap map;
  map[MakeString("ok")] = EncodableValue(true);
  return EncodableValue(std::move(map));
}

EncodableValue MakeOkCountResult(size_t count) {
  EncodableMap map;
  map[MakeString("ok")] = EncodableValue(true);
  map[MakeString("count")] = MakeInt(static_cast<int64_t>(count));
  return EncodableValue(std::move(map));
}

EncodableValue MakeTrayResult(bool enabled) {
  EncodableMap map;
  map[MakeString("ok")] = EncodableValue(true);
  map[MakeString("enabled")] = EncodableValue(enabled);
  return EncodableValue(std::move(map));
}

// Переводит UTF-8 в UTF-16; при некорректной последовательности возвращает
// false и не оставляет частичный результат.
bool Utf8ToWide(const std::string &utf8, std::wstring *out) {
  if (out == nullptr) {
    return false;
  }
  out->clear();
  if (utf8.empty()) {
    return true;
  }
  if (utf8.size() > static_cast<size_t>(std::numeric_limits<int>::max())) {
    return false;
  }
  const int source_length = static_cast<int>(utf8.size());
  const int length = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), source_length, nullptr, 0);
  if (length <= 0) {
    return false;
  }
  std::wstring result(static_cast<size_t>(length), L'\0');
  const int converted =
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                          source_length, result.data(), length);
  if (converted <= 0) {
    return false;
  }
  result.resize(static_cast<size_t>(converted));
  *out = std::move(result);
  return true;
}

std::wstring TrimWhitespace(const std::wstring &value) {
  size_t start = 0;
  size_t end = value.size();
  while (start < end && std::iswspace(value[start]) != 0) {
    ++start;
  }
  while (end > start && std::iswspace(value[end - 1]) != 0) {
    --end;
  }
  return value.substr(start, end - start);
}

bool ContainsControlCharacter(const std::wstring &value) {
  for (const wchar_t character : value) {
    const unsigned int code = static_cast<unsigned int>(character);
    if (code < 0x20u || code == 0x7Fu) {
      return true;
    }
  }
  return false;
}

// Идентификатор пайплайна попадает в путь реестра и командную строку
// Проводника: допускаем только [A-Za-z0-9_.-]{1,64}.
bool IsValidPipelineId(const std::string &id) {
  if (id.empty() || id.size() > kMaxPipelineIdLength) {
    return false;
  }
  for (const char character : id) {
    const bool allowed = (character >= 'A' && character <= 'Z') ||
                         (character >= 'a' && character <= 'z') ||
                         (character >= '0' && character <= '9') ||
                         character == '_' || character == '.' ||
                         character == '-';
    if (!allowed) {
      return false;
    }
  }
  return true;
}

bool QueryExecutablePath(std::wstring *path) {
  if (path == nullptr) {
    return false;
  }
  std::vector<wchar_t> buffer(1024);
  for (;;) {
    SetLastError(ERROR_SUCCESS);
    const DWORD length = GetModuleFileNameW(nullptr, buffer.data(),
                                            static_cast<DWORD>(buffer.size()));
    if (length == 0) {
      return false;
    }
    if (length < buffer.size()) {
      path->assign(buffer.data(), length);
      return !path->empty();
    }
    if (buffer.size() >= 32768) {
      return false;
    }
    buffer.resize(buffer.size() * 2);
  }
}

struct ScopedRegKey {
  explicit ScopedRegKey(HKEY handle) : key(handle) {}
  ~ScopedRegKey() {
    if (key != nullptr) {
      RegCloseKey(key);
    }
  }
  ScopedRegKey(const ScopedRegKey &) = delete;
  ScopedRegKey &operator=(const ScopedRegKey &) = delete;
  HKEY key;
};

LSTATUS SetRegString(HKEY key, const wchar_t *name, const std::wstring &value) {
  const size_t byte_length = (value.size() + 1) * sizeof(wchar_t);
  if (byte_length > static_cast<size_t>(std::numeric_limits<DWORD>::max())) {
    return ERROR_INVALID_PARAMETER;
  }
  return RegSetValueExW(key, name, 0, REG_SZ,
                        reinterpret_cast<const BYTE *>(value.c_str()),
                        static_cast<DWORD>(byte_length));
}

struct PipelineEntry {
  std::wstring id;
  std::wstring title;
};

// Статические команды, которые добавляются в каскадное меню «OmniForge»
// помимо пользовательских пайплайнов. action == nullptr означает «открыть
// файл в приложении» (без --action).
struct StaticMenuEntry {
  const wchar_t *id;
  const wchar_t *title;
  const wchar_t *action;
};

constexpr StaticMenuEntry kStaticMenuEntries[] = {
    {L"omni-ocr", L"Распознать текст (OmniForge)", L"ocr"},
    {L"omni-compress-pdf", L"Сжать PDF (OmniForge)", L"compress"},
    {L"omni-to-pdf", L"Конвертировать в PDF (OmniForge)", L"topdf"},
    {L"omni-open", L"Открыть в OmniForge", nullptr},
};
constexpr size_t kStaticMenuItemCount =
    sizeof(kStaticMenuEntries) / sizeof(kStaticMenuEntries[0]);

// Записывает один пункт каскада `<menu>\shell\<id>` с подкомандой command.
LSTATUS WriteMenuEntry(HKEY parent, const std::wstring &id,
                       const std::wstring &title, const std::wstring &command) {
  // Проводник читает пункты каскадного подменю из `<menu>\shell\<id>`.
  const std::wstring item_subkey = L"shell\\" + id;
  HKEY item_raw = nullptr;
  LSTATUS status =
      RegCreateKeyExW(parent, item_subkey.c_str(), 0, nullptr, 0,
                      KEY_READ | KEY_WRITE, nullptr, &item_raw, nullptr);
  if (status != ERROR_SUCCESS) {
    return status;
  }
  ScopedRegKey item_key(item_raw);
  status = SetRegString(item_key.key, L"MUIVerb", title);
  if (status != ERROR_SUCCESS) {
    return status;
  }
  HKEY command_raw = nullptr;
  status =
      RegCreateKeyExW(item_key.key, L"command", 0, nullptr, 0,
                      KEY_READ | KEY_WRITE, nullptr, &command_raw, nullptr);
  if (status != ERROR_SUCCESS) {
    return status;
  }
  ScopedRegKey command_key(command_raw);
  return SetRegString(command_key.key, nullptr, command);
}

// Пишет каскадное меню HKCU\Software\Classes\*\shell\OmniForge. Возвращает
// код Win32 (ERROR_SUCCESS при успехе). Ключи закрываются RAII в любом исходе.
LSTATUS WriteContextMenu(const std::vector<PipelineEntry> &items,
                         const std::wstring &executable_path) {
  HKEY parent_raw = nullptr;
  LSTATUS status =
      RegCreateKeyExW(HKEY_CURRENT_USER, kMenuKeyPath, 0, nullptr, 0,
                      KEY_READ | KEY_WRITE, nullptr, &parent_raw, nullptr);
  if (status != ERROR_SUCCESS) {
    return status;
  }
  ScopedRegKey parent(parent_raw);
  // Удаляем старое поддерево пунктов (`shell\<id>`), чтобы не оставались
  // устаревшие id, и пустое значение по умолчанию (для каскада оно не нужно).
  status = RegDeleteTreeW(parent.key, L"shell");
  if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND) {
    return status;
  }
  RegDeleteValueW(parent.key, nullptr);
  status = SetRegString(parent.key, L"MUIVerb", L"OmniForge");
  if (status != ERROR_SUCCESS) {
    return status;
  }
  status = SetRegString(parent.key, L"Icon", executable_path);
  if (status != ERROR_SUCCESS) {
    return status;
  }
  status = SetRegString(parent.key, L"SubCommands", L"");
  if (status != ERROR_SUCCESS) {
    return status;
  }
  // Сначала статические команды OCR/PDF/открытия, затем избранные пайплайны.
  for (const StaticMenuEntry &entry : kStaticMenuEntries) {
    const std::wstring command =
        entry.action == nullptr ? L"\"" + executable_path + L"\" \"%1\""
                                : L"\"" + executable_path + L"\" --action " +
                                      entry.action + L" \"%1\"";
    status = WriteMenuEntry(parent.key, entry.id, entry.title, command);
    if (status != ERROR_SUCCESS) {
      return status;
    }
  }
  for (const PipelineEntry &item : items) {
    // Путь к exe и id в кавычках; id и путь не содержат кавычек/управляющих
    // символов, "%1" передаёт Проводник.
    const std::wstring command =
        L"\"" + executable_path + L"\" --pipeline \"" + item.id + L"\" \"%1\"";
    status = WriteMenuEntry(parent.key, item.id, item.title, command);
    if (status != ERROR_SUCCESS) {
      return status;
    }
  }
  return ERROR_SUCCESS;
}

} // namespace

ShellIntegration::ShellIntegration(HWND host_window)
    : host_window_(host_window) {}

ShellIntegration::~ShellIntegration() {
  shutting_down_ = true;
  RemoveTrayIcon();
  tray_enabled_ = false;
  ReleaseChannel();
}

void ShellIntegration::Initialize(flutter::BinaryMessenger *messenger) {
  taskbar_created_message_ = RegisterWindowMessageW(L"TaskbarCreated");
  if (messenger == nullptr) {
    return;
  }
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });
}

void ShellIntegration::Shutdown() {
  if (shutting_down_) {
    ReleaseChannel();
    return;
  }
  shutting_down_ = true;
  RemoveTrayIcon();
  tray_enabled_ = false;
  ReleaseChannel();
}

bool ShellIntegration::ShouldHideOnClose() const {
  return !shutting_down_ && tray_enabled_ && tray_icon_added_ && !force_close_;
}

void ShellIntegration::OnSessionEnding() { force_close_ = true; }

bool ShellIntegration::HandleTaskbarCreated(UINT message) {
  if (taskbar_created_message_ == 0 || message != taskbar_created_message_) {
    return false;
  }
  if (tray_enabled_ && !shutting_down_ && host_window_ != nullptr) {
    // После перезапуска Проводника старый значок исчезает — добавляем заново.
    tray_icon_added_ = false;
    DWORD error = 0;
    if (!AddOrModifyTrayIcon(tray_tooltip_, &error)) {
      tray_enabled_ = false;
    }
  }
  return true;
}

bool ShellIntegration::AddOrModifyTrayIcon(const std::wstring &tooltip,
                                           DWORD *error) {
  if (error != nullptr) {
    *error = ERROR_SUCCESS;
  }
  if (host_window_ == nullptr || !IsWindow(host_window_)) {
    if (error != nullptr) {
      *error = ERROR_INVALID_WINDOW_HANDLE;
    }
    return false;
  }
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = host_window_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  HICON icon =
      LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  if (icon == nullptr) {
    icon = LoadIconW(nullptr, IDI_APPLICATION);
  }
  // Иконки из LoadIcon разделяемые — DestroyIcon для них не вызывается.
  data.hIcon = icon;
  const std::wstring bounded_tooltip =
      tooltip.size() > kMaxTooltipLength ? tooltip.substr(0, kMaxTooltipLength)
                                         : tooltip;
  wcsncpy_s(data.szTip, bounded_tooltip.c_str(), _TRUNCATE);

  BOOL result = FALSE;
  if (tray_icon_added_) {
    result = Shell_NotifyIconW(NIM_MODIFY, &data);
    if (!result) {
      // Проводник мог перезапуститься: пробуем добавить значок заново.
      result = Shell_NotifyIconW(NIM_ADD, &data);
      if (!result) {
        tray_icon_added_ = false;
      }
    }
  } else {
    result = Shell_NotifyIconW(NIM_ADD, &data);
  }
  if (!result) {
    const DWORD last_error = GetLastError();
    if (error != nullptr) {
      *error = last_error == ERROR_SUCCESS ? ERROR_GEN_FAILURE : last_error;
    }
    return false;
  }
  tray_icon_added_ = true;
  tray_tooltip_ = bounded_tooltip;
  return true;
}

void ShellIntegration::RemoveTrayIcon() {
  if (!tray_icon_added_ || host_window_ == nullptr) {
    tray_icon_added_ = false;
    return;
  }
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = host_window_;
  data.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &data);
  tray_icon_added_ = false;
}

bool ShellIntegration::HandleTrayMessage(WPARAM wparam, LPARAM lparam) {
  if (shutting_down_ || !tray_icon_added_ || host_window_ == nullptr) {
    return false;
  }
  if (static_cast<UINT>(wparam) != kTrayIconId) {
    return false;
  }
  const UINT event = LOWORD(lparam);
  switch (event) {
  case WM_LBUTTONUP:
  case WM_LBUTTONDBLCLK:
  case NIN_SELECT:
  case NIN_KEYSELECT:
    ShowMainWindow();
    EmitTrayEvent("show");
    return true;
  case WM_RBUTTONUP:
  case WM_CONTEXTMENU:
    ShowTrayMenu();
    return true;
  default:
    return false;
  }
}

void ShellIntegration::ShowMainWindow() {
  if (host_window_ == nullptr || !IsWindow(host_window_)) {
    return;
  }
  ShowWindow(host_window_, SW_SHOWNORMAL);
  SetForegroundWindow(host_window_);
}

void ShellIntegration::ShowTrayMenu() {
  if (host_window_ == nullptr || !IsWindow(host_window_)) {
    return;
  }
  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  bool menu_built =
      AppendMenuW(menu, MF_STRING, kTrayMenuShow, L"Показать OmniForge") != 0 &&
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr) != 0 &&
      AppendMenuW(menu, MF_STRING, kTrayMenuExit, L"Выход") != 0;
  if (!menu_built) {
    DestroyMenu(menu);
    return;
  }
  POINT cursor{};
  GetCursorPos(&cursor);
  // Обязательно для корректного закрытия меню трея при клике вне его.
  SetForegroundWindow(host_window_);
  const UINT command = static_cast<UINT>(
      TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                     cursor.x, cursor.y, 0, host_window_, nullptr));
  DestroyMenu(menu);
  PostMessageW(host_window_, WM_NULL, 0, 0);
  if (command == kTrayMenuShow) {
    ShowMainWindow();
    EmitTrayEvent("show");
  } else if (command == kTrayMenuExit) {
    // Принудительный выход обходит режим «сворачивать в трей при закрытии».
    force_close_ = true;
    EmitTrayEvent("exit");
    PostMessageW(host_window_, WM_CLOSE, 0, 0);
  }
}

void ShellIntegration::EmitTrayEvent(const char *event) {
  if (!channel_ || shutting_down_) {
    return;
  }
  EncodableMap arguments;
  arguments[MakeString("event")] = MakeString(event);
  channel_->InvokeMethod(
      "onTrayEvent",
      std::make_unique<flutter::EncodableValue>(std::move(arguments)));
}

void ShellIntegration::ReleaseChannel() {
  if (!channel_) {
    return;
  }
  channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
}

void ShellIntegration::HandleSecondInstanceCommandLine(
    const std::wstring &command_line) {
  if (shutting_down_ || !channel_ || command_line.empty())
    return;
  int argc = 0;
  wchar_t **argv = ::CommandLineToArgvW(command_line.c_str(), &argc);
  if (argv == nullptr)
    return;
  EncodableList args;
  for (int i = 1; i < argc && args.size() < 64; ++i) {
    const std::string utf8 = Utf8FromUtf16(argv[i]);
    if (!utf8.empty()) {
      args.emplace_back(EncodableValue(utf8));
    }
  }
  ::LocalFree(argv);
  if (args.empty())
    return;
  channel_->InvokeMethod("onStartupArgs",
                         std::make_unique<EncodableValue>(std::move(args)));
}

void ShellIntegration::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue> &call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string &method = call.method_name();
  if (method == "ping") {
    EncodableMap map;
    map[MakeString("available")] = EncodableValue(true);
    map[MakeString("platform")] = MakeString("windows");
    result->Success(EncodableValue(std::move(map)));
    return;
  }
  if (shutting_down_) {
    result->Error("UNAVAILABLE", "Приложение завершает работу.");
    return;
  }
  if (method == "registerContextMenu") {
    HandleRegisterContextMenu(call.arguments(), result.get());
    return;
  }
  if (method == "clearContextMenu") {
    HandleClearContextMenu(result.get());
    return;
  }
  if (method == "setTrayEnabled") {
    HandleSetTrayEnabled(call.arguments(), result.get());
    return;
  }
  result->NotImplemented();
}

void ShellIntegration::HandleRegisterContextMenu(
    const flutter::EncodableValue *arguments,
    flutter::MethodResult<flutter::EncodableValue> *result) {
  const auto *argument_map =
      arguments == nullptr ? nullptr : std::get_if<EncodableMap>(arguments);
  if (argument_map == nullptr) {
    result->Success(MakeErrorResult(kErrorInvalidArgument,
                                    "Ожидается объект с списком пайплайнов."));
    return;
  }
  const EncodableValue *pipelines_value = FindValue(*argument_map, "pipelines");
  const auto *pipelines = pipelines_value == nullptr
                              ? nullptr
                              : std::get_if<EncodableList>(pipelines_value);
  if (pipelines == nullptr) {
    result->Success(MakeErrorResult(kErrorInvalidArgument,
                                    "Поле pipelines должно быть списком."));
    return;
  }
  if (pipelines->size() > kMaxMenuItems) {
    result->Success(MakeErrorResult(
        kErrorInvalidArgument,
        "В контекстное меню можно добавить не более 5 пунктов."));
    return;
  }
  std::vector<PipelineEntry> items;
  items.reserve(pipelines->size());
  std::set<std::wstring> seen_ids;
  for (const EncodableValue &entry : *pipelines) {
    const auto *entry_map = std::get_if<EncodableMap>(&entry);
    if (entry_map == nullptr) {
      result->Success(
          MakeErrorResult(kErrorInvalidArgument,
                          "Пункт меню должен быть объектом {id, title}."));
      return;
    }
    const EncodableValue *id_value = FindValue(*entry_map, "id");
    const EncodableValue *title_value = FindValue(*entry_map, "title");
    const auto *id_string =
        id_value == nullptr ? nullptr : std::get_if<std::string>(id_value);
    const auto *title_string = title_value == nullptr
                                   ? nullptr
                                   : std::get_if<std::string>(title_value);
    if (id_string == nullptr || title_string == nullptr) {
      result->Success(
          MakeErrorResult(kErrorInvalidArgument,
                          "Пункт меню должен содержать строки id и title."));
      return;
    }
    if (!IsValidPipelineId(*id_string)) {
      result->Success(MakeErrorResult(
          kErrorInvalidArgument, "Идентификатор пайплайна допустим только из "
                                 "символов A-Z, a-z, 0-9, _, ., - (до 64)."));
      return;
    }
    std::wstring title_wide;
    if (!Utf8ToWide(*title_string, &title_wide)) {
      result->Success(MakeErrorResult(
          kErrorInvalidArgument,
          "Название пункта меню не является корректным UTF-8."));
      return;
    }
    title_wide = TrimWhitespace(title_wide);
    if (title_wide.empty() || title_wide.size() > kMaxTitleLength ||
        ContainsControlCharacter(title_wide)) {
      result->Success(MakeErrorResult(
          kErrorInvalidArgument,
          "Название пункта меню не должно быть пустым, содержать управляющие "
          "символы или превышать 200 символов."));
      return;
    }
    std::wstring id_wide;
    if (!Utf8ToWide(*id_string, &id_wide)) {
      result->Success(MakeErrorResult(kErrorInvalidArgument,
                                      "Некорректный идентификатор пайплайна."));
      return;
    }
    if (!seen_ids.insert(id_wide).second) {
      result->Success(
          MakeErrorResult(kErrorInvalidArgument,
                          "Идентификаторы пайплайнов не должны повторяться."));
      return;
    }
    items.push_back(PipelineEntry{std::move(id_wide), std::move(title_wide)});
  }

  if (items.empty()) {
    // Пустой список эквивалентен снятию контекстного меню.
    HandleClearContextMenu(result);
    return;
  }

  std::wstring executable_path;
  if (!QueryExecutablePath(&executable_path)) {
    const DWORD last_error = GetLastError();
    result->Success(MakeErrorResult(
        last_error == ERROR_SUCCESS ? ERROR_FILE_NOT_FOUND : last_error,
        "Не удалось определить путь к исполняемому файлу приложения."));
    return;
  }

  const LSTATUS status = WriteContextMenu(items, executable_path);
  if (status != ERROR_SUCCESS) {
    // Не оставляем частично записанное меню.
    RegDeleteTreeW(HKEY_CURRENT_USER, kMenuKeyPath);
    SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
    result->Success(MakeErrorResult(
        status, "Не удалось записать контекстное меню в реестр пользователя."));
    return;
  }
  SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
  result->Success(MakeOkCountResult(items.size() + kStaticMenuItemCount));
}

void ShellIntegration::HandleClearContextMenu(
    flutter::MethodResult<flutter::EncodableValue> *result) {
  const LSTATUS status = RegDeleteTreeW(HKEY_CURRENT_USER, kMenuKeyPath);
  if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND &&
      status != ERROR_PATH_NOT_FOUND) {
    result->Success(MakeErrorResult(
        status,
        "Не удалось удалить контекстное меню из реестра пользователя."));
    return;
  }
  SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
  result->Success(MakeOkResult());
}

void ShellIntegration::HandleSetTrayEnabled(
    const flutter::EncodableValue *arguments,
    flutter::MethodResult<flutter::EncodableValue> *result) {
  const auto *argument_map =
      arguments == nullptr ? nullptr : std::get_if<EncodableMap>(arguments);
  if (argument_map == nullptr) {
    result->Success(MakeErrorResult(kErrorInvalidArgument,
                                    "Ожидается объект {enabled, tooltip?}."));
    return;
  }
  const EncodableValue *enabled_value = FindValue(*argument_map, "enabled");
  const auto *enabled_bool =
      enabled_value == nullptr ? nullptr : std::get_if<bool>(enabled_value);
  if (enabled_bool == nullptr) {
    result->Success(
        MakeErrorResult(kErrorInvalidArgument,
                        "Поле enabled должно быть логическим значением."));
    return;
  }
  std::wstring tooltip = L"OmniForge";
  const EncodableValue *tooltip_value = FindValue(*argument_map, "tooltip");
  if (tooltip_value != nullptr &&
      !std::holds_alternative<std::monostate>(*tooltip_value)) {
    const auto *tooltip_string = std::get_if<std::string>(tooltip_value);
    if (tooltip_string == nullptr) {
      result->Success(MakeErrorResult(kErrorInvalidArgument,
                                      "Поле tooltip должно быть строкой."));
      return;
    }
    if (!tooltip_string->empty()) {
      std::wstring tooltip_wide;
      if (!Utf8ToWide(*tooltip_string, &tooltip_wide)) {
        result->Success(
            MakeErrorResult(kErrorInvalidArgument,
                            "Подсказка трея не является корректным UTF-8."));
        return;
      }
      tooltip_wide = TrimWhitespace(tooltip_wide);
      if (ContainsControlCharacter(tooltip_wide)) {
        result->Success(MakeErrorResult(
            kErrorInvalidArgument,
            "Подсказка трея не должна содержать управляющие символы."));
        return;
      }
      if (!tooltip_wide.empty()) {
        tooltip = tooltip_wide.size() > kMaxTooltipLength
                      ? tooltip_wide.substr(0, kMaxTooltipLength)
                      : tooltip_wide;
      }
    }
  }
  if (!*enabled_bool) {
    RemoveTrayIcon();
    tray_enabled_ = false;
    result->Success(MakeTrayResult(false));
    return;
  }
  DWORD error = 0;
  if (!AddOrModifyTrayIcon(tooltip, &error)) {
    tray_enabled_ = false;
    result->Success(
        MakeErrorResult(static_cast<int64_t>(error),
                        "Не удалось добавить значок в системный трей."));
    return;
  }
  tray_enabled_ = true;
  result->Success(MakeTrayResult(true));
}
