#include "explorer_command.h"

#include "class_ids.h"

#include <shlwapi.h>

#include <algorithm>
#include <cwctype>
#include <string>
#include <vector>

namespace omniforge {

namespace {

constexpr size_t kMaxLaunchPaths = 32;
constexpr size_t kMaxCommandLineLength = 28000;
constexpr CommandKind kSubCommands[] = {
    CommandKind::kOcr,
    CommandKind::kCompressPdf,
    CommandKind::kToPdf,
    CommandKind::kOpen,
};

std::wstring Lowercase(std::wstring value) {
  for (wchar_t &character : value) {
    character = static_cast<wchar_t>(std::towlower(character));
  }
  return value;
}

// Расширение файла в нижнем регистре без точки (пустая строка, если нет).
std::wstring ExtensionOf(const std::wstring &path) {
  const size_t separator = path.find_last_of(L"\\/");
  const size_t dot = path.find_last_of(L'.');
  if (dot == std::wstring::npos ||
      (separator != std::wstring::npos && dot < separator)) {
    return std::wstring();
  }
  return Lowercase(path.substr(dot + 1));
}

bool IsOcrSourceExtension(const std::wstring &extension) {
  static const wchar_t *const kExtensions[] = {L"pdf",  L"png",  L"jpg",
                                               L"jpeg", L"bmp",  L"gif",
                                               L"tif",  L"tiff", L"webp"};
  for (const wchar_t *candidate : kExtensions) {
    if (extension == candidate) {
      return true;
    }
  }
  return false;
}

bool IsSupportedForKind(CommandKind kind, const std::wstring &path) {
  const std::wstring extension = ExtensionOf(path);
  switch (kind) {
  case CommandKind::kRoot:
  case CommandKind::kOpen:
    return true;
  case CommandKind::kOcr:
    return IsOcrSourceExtension(extension);
  case CommandKind::kCompressPdf:
    return extension == L"pdf";
  case CommandKind::kToPdf:
    return !extension.empty() && extension != L"pdf";
  }
  return false;
}

const wchar_t *TitleForKind(CommandKind kind) {
  switch (kind) {
  case CommandKind::kRoot:
    return L"OmniForge: быстрые действия";
  case CommandKind::kOcr:
    return L"Распознать текст (OmniForge)";
  case CommandKind::kCompressPdf:
    return L"Сжать PDF (OmniForge)";
  case CommandKind::kToPdf:
    return L"Конвертировать в PDF (OmniForge)";
  case CommandKind::kOpen:
    return L"Открыть в OmniForge";
  }
  return L"OmniForge";
}

const wchar_t *ActionForKind(CommandKind kind) {
  switch (kind) {
  case CommandKind::kOcr:
    return L"ocr";
  case CommandKind::kCompressPdf:
    return L"compress";
  case CommandKind::kToPdf:
    return L"topdf";
  default:
    return nullptr;
  }
}

GUID CanonicalGuidForKind(CommandKind kind) {
  switch (kind) {
  case CommandKind::kOcr:
    return kGuidCanonicalOcr;
  case CommandKind::kCompressPdf:
    return kGuidCanonicalCompressPdf;
  case CommandKind::kToPdf:
    return kGuidCanonicalToPdf;
  case CommandKind::kOpen:
    return kGuidCanonicalOpen;
  case CommandKind::kRoot:
  default:
    return kClsidExplorerCommand;
  }
}

// Собирает файловые пути элементов и оставляет только подходящие для команды.
// Возвращает false, если подходящих путей нет.
bool CollectPaths(CommandKind kind, IShellItemArray *items,
                  std::vector<std::wstring> *paths) {
  paths->clear();
  if (items == nullptr) {
    return false;
  }
  DWORD count = 0;
  if (FAILED(items->GetCount(&count)) || count == 0) {
    return false;
  }
  for (DWORD index = 0; index < count && paths->size() < kMaxLaunchPaths;
       ++index) {
    IShellItem *item = nullptr;
    if (FAILED(items->GetItemAt(index, &item)) || item == nullptr) {
      continue;
    }
    PWSTR display_name = nullptr;
    const HRESULT hr = item->GetDisplayName(SIGDN_FILESYSPATH, &display_name);
    item->Release();
    if (FAILED(hr) || display_name == nullptr) {
      continue;
    }
    std::wstring path(display_name);
    CoTaskMemFree(display_name);
    if (path.empty() || !IsSupportedForKind(kind, path)) {
      continue;
    }
    if (std::find(paths->begin(), paths->end(), path) == paths->end()) {
      paths->push_back(std::move(path));
    }
  }
  return !paths->empty();
}

std::wstring BuildArguments(CommandKind kind,
                            const std::vector<std::wstring> &paths) {
  std::wstring arguments;
  const wchar_t *action = ActionForKind(kind);
  if (action != nullptr) {
    arguments = L"--action ";
    arguments += action;
  }
  for (const std::wstring &path : paths) {
    const std::wstring quoted = QuoteArgument(path);
    if (!arguments.empty() &&
        arguments.size() + quoted.size() + 1 > kMaxCommandLineLength) {
      break;
    }
    if (!arguments.empty()) {
      arguments.push_back(L' ');
    }
    arguments += quoted;
  }
  return arguments;
}

} // namespace

size_t SubCommandCount() {
  return sizeof(kSubCommands) / sizeof(kSubCommands[0]);
}

ExplorerCommand::ExplorerCommand(CommandKind kind) : kind_(kind) {
  LockModule();
}

ExplorerCommand::~ExplorerCommand() { UnlockModule(); }

HRESULT STDMETHODCALLTYPE ExplorerCommand::QueryInterface(REFIID riid,
                                                          void **ppv_object) {
  if (ppv_object == nullptr) {
    return E_POINTER;
  }
  *ppv_object = nullptr;
  if (IsEqualIID(riid, IID_IUnknown) ||
      IsEqualIID(riid, IID_IExplorerCommand)) {
    *ppv_object = static_cast<IExplorerCommand *>(this);
    AddRef();
    return S_OK;
  }
  return E_NOINTERFACE;
}

ULONG STDMETHODCALLTYPE ExplorerCommand::AddRef() {
  return static_cast<ULONG>(InterlockedIncrement(&ref_count_));
}

ULONG STDMETHODCALLTYPE ExplorerCommand::Release() {
  const LONG remaining = InterlockedDecrement(&ref_count_);
  if (remaining == 0) {
    delete this;
    return 0;
  }
  return static_cast<ULONG>(remaining);
}

HRESULT STDMETHODCALLTYPE ExplorerCommand::GetTitle(IShellItemArray *,
                                                    LPWSTR *name) {
  if (name == nullptr) {
    return E_POINTER;
  }
  *name = nullptr;
  return SHStrDupW(TitleForKind(kind_), name);
}

HRESULT STDMETHODCALLTYPE ExplorerCommand::GetIcon(IShellItemArray *,
                                                   LPWSTR *icon) {
  if (icon == nullptr) {
    return E_POINTER;
  }
  *icon = nullptr;
  const std::wstring executable = ResolveExecutablePath();
  if (executable.empty()) {
    return E_NOTIMPL;
  }
  const std::wstring location = executable + L",0";
  return SHStrDupW(location.c_str(), icon);
}

HRESULT STDMETHODCALLTYPE ExplorerCommand::GetToolTip(IShellItemArray *,
                                                      LPWSTR *infotip) {
  if (infotip != nullptr) {
    *infotip = nullptr;
  }
  return E_NOTIMPL;
}

HRESULT STDMETHODCALLTYPE ExplorerCommand::GetCanonicalName(GUID *guid) {
  if (guid == nullptr) {
    return E_POINTER;
  }
  *guid = CanonicalGuidForKind(kind_);
  return S_OK;
}

HRESULT STDMETHODCALLTYPE ExplorerCommand::GetState(IShellItemArray *items,
                                                    BOOL, EXPCMDSTATE *state) {
  if (state == nullptr) {
    return E_POINTER;
  }
  std::vector<std::wstring> paths;
  const bool has_paths = CollectPaths(kind_, items, &paths);
  *state = has_paths ? ECS_ENABLED : ECS_HIDDEN;
  return S_OK;
}

HRESULT STDMETHODCALLTYPE ExplorerCommand::Invoke(IShellItemArray *items,
                                                  IBindCtx *) {
  if (kind_ == CommandKind::kRoot) {
    return S_OK;
  }
  std::vector<std::wstring> paths;
  if (!CollectPaths(kind_, items, &paths)) {
    return E_INVALIDARG;
  }
  const std::wstring executable = ResolveExecutablePath();
  if (executable.empty()) {
    return HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
  }
  const std::wstring arguments = BuildArguments(kind_, paths);
  if (arguments.empty()) {
    return E_INVALIDARG;
  }
  if (!LaunchProcess(executable, arguments)) {
    const DWORD error = GetLastError();
    return error == ERROR_SUCCESS ? E_FAIL : HRESULT_FROM_WIN32(error);
  }
  return S_OK;
}

HRESULT STDMETHODCALLTYPE ExplorerCommand::GetFlags(EXPCMDFLAGS *flags) {
  if (flags == nullptr) {
    return E_POINTER;
  }
  *flags = kind_ == CommandKind::kRoot ? ECF_HASSUBCOMMANDS : ECF_DEFAULT;
  return S_OK;
}

HRESULT STDMETHODCALLTYPE
ExplorerCommand::EnumSubCommands(IEnumExplorerCommand **enumerator) {
  if (enumerator == nullptr) {
    return E_POINTER;
  }
  *enumerator = nullptr;
  if (kind_ != CommandKind::kRoot) {
    return E_NOTIMPL;
  }
  EnumExplorerCommand *created = new EnumExplorerCommand(0);
  if (created == nullptr) {
    return E_OUTOFMEMORY;
  }
  *enumerator = static_cast<IEnumExplorerCommand *>(created);
  return S_OK;
}

EnumExplorerCommand::EnumExplorerCommand(size_t index) : index_(index) {
  LockModule();
}

EnumExplorerCommand::~EnumExplorerCommand() { UnlockModule(); }

HRESULT STDMETHODCALLTYPE
EnumExplorerCommand::QueryInterface(REFIID riid, void **ppv_object) {
  if (ppv_object == nullptr) {
    return E_POINTER;
  }
  *ppv_object = nullptr;
  if (IsEqualIID(riid, IID_IUnknown) ||
      IsEqualIID(riid, IID_IEnumExplorerCommand)) {
    *ppv_object = static_cast<IEnumExplorerCommand *>(this);
    AddRef();
    return S_OK;
  }
  return E_NOINTERFACE;
}

ULONG STDMETHODCALLTYPE EnumExplorerCommand::AddRef() {
  return static_cast<ULONG>(InterlockedIncrement(&ref_count_));
}

ULONG STDMETHODCALLTYPE EnumExplorerCommand::Release() {
  const LONG remaining = InterlockedDecrement(&ref_count_);
  if (remaining == 0) {
    delete this;
    return 0;
  }
  return static_cast<ULONG>(remaining);
}

HRESULT STDMETHODCALLTYPE EnumExplorerCommand::Next(ULONG count,
                                                    IExplorerCommand **commands,
                                                    ULONG *fetched) {
  if (commands == nullptr) {
    return E_POINTER;
  }
  if (fetched != nullptr) {
    *fetched = 0;
  }
  const size_t total = SubCommandCount();
  ULONG produced = 0;
  while (produced < count && index_ < total) {
    ExplorerCommand *command = new ExplorerCommand(kSubCommands[index_]);
    if (command == nullptr) {
      if (produced == 0 && fetched != nullptr) {
        *fetched = 0;
      }
      return E_OUTOFMEMORY;
    }
    commands[produced] =
        static_cast<IExplorerCommand *>(command); // ref_count = 1
    ++produced;
    ++index_;
  }
  if (fetched != nullptr) {
    *fetched = produced;
  }
  return produced == count ? S_OK : S_FALSE;
}

HRESULT STDMETHODCALLTYPE EnumExplorerCommand::Skip(ULONG count) {
  const size_t total = SubCommandCount();
  if (count > total - std::min(index_, total)) {
    index_ = total;
    return S_FALSE;
  }
  index_ += count;
  return S_OK;
}

HRESULT STDMETHODCALLTYPE EnumExplorerCommand::Reset() {
  index_ = 0;
  return S_OK;
}

HRESULT STDMETHODCALLTYPE
EnumExplorerCommand::Clone(IEnumExplorerCommand **enumerator) {
  if (enumerator == nullptr) {
    return E_POINTER;
  }
  *enumerator = nullptr;
  EnumExplorerCommand *copy = new EnumExplorerCommand(index_);
  if (copy == nullptr) {
    return E_OUTOFMEMORY;
  }
  *enumerator = static_cast<IEnumExplorerCommand *>(copy);
  return S_OK;
}

} // namespace omniforge
