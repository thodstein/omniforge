#include "util.h"

#include <vector>

namespace omniforge {

HINSTANCE g_module_instance = nullptr;

namespace {

volatile LONG g_module_count = 0;

std::wstring TrimTrailingSlashes(std::wstring value) {
  while (value.size() > 1 && (value.back() == L'\\' || value.back() == L'/')) {
    value.pop_back();
  }
  return value;
}

} // namespace

void LockModule() { InterlockedIncrement(&g_module_count); }

void UnlockModule() { InterlockedDecrement(&g_module_count); }

LONG ModuleLockCount() { return g_module_count; }

std::wstring ModulePath() {
  std::vector<wchar_t> buffer(1024);
  for (;;) {
    SetLastError(ERROR_SUCCESS);
    const DWORD length = GetModuleFileNameW(g_module_instance, buffer.data(),
                                            static_cast<DWORD>(buffer.size()));
    if (length == 0) {
      return std::wstring();
    }
    if (length < buffer.size()) {
      return std::wstring(buffer.data(), length);
    }
    if (buffer.size() >= 32768) {
      return std::wstring();
    }
    buffer.resize(buffer.size() * 2);
  }
}

std::wstring ModuleDirectory() {
  const std::wstring path = ModulePath();
  const size_t separator = path.find_last_of(L"\\/");
  if (separator == std::wstring::npos) {
    return std::wstring();
  }
  return path.substr(0, separator);
}

bool FileExists(const std::wstring &path) {
  if (path.empty()) {
    return false;
  }
  const DWORD attributes = GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES &&
         (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

std::wstring ReadRegistryString(HKEY root, const wchar_t *subkey,
                                const wchar_t *value_name) {
  DWORD type = 0;
  DWORD size = 0;
  if (RegGetValueW(root, subkey, value_name, RRF_RT_REG_SZ, &type, nullptr,
                   &size) != ERROR_SUCCESS ||
      size < sizeof(wchar_t)) {
    return std::wstring();
  }
  std::wstring value(size / sizeof(wchar_t), L'\0');
  if (RegGetValueW(root, subkey, value_name, RRF_RT_REG_SZ, &type, value.data(),
                   &size) != ERROR_SUCCESS) {
    return std::wstring();
  }
  while (!value.empty() && value.back() == L'\0') {
    value.pop_back();
  }
  return value;
}

std::wstring ResolveExecutablePath() {
  const std::wstring install_dir = TrimTrailingSlashes(ReadRegistryString(
      HKEY_CURRENT_USER, L"Software\\OmniForge", L"InstallPath"));
  if (!install_dir.empty()) {
    const std::wstring candidate = install_dir + L"\\omniforge.exe";
    if (FileExists(candidate)) {
      return candidate;
    }
  }
  const std::wstring dll_dir = ModuleDirectory();
  if (!dll_dir.empty()) {
    const std::wstring candidate = dll_dir + L"\\omniforge.exe";
    if (FileExists(candidate)) {
      return candidate;
    }
  }
  return std::wstring();
}

std::wstring QuoteArgument(const std::wstring &arg) {
  std::wstring result;
  result.reserve(arg.size() + 2);
  result.push_back(L'"');
  size_t backslashes = 0;
  for (const wchar_t character : arg) {
    if (character == L'\\') {
      ++backslashes;
      continue;
    }
    if (character == L'"') {
      result.append(backslashes * 2 + 1, L'\\');
      result.push_back(L'"');
    } else {
      result.append(backslashes, L'\\');
      result.push_back(character);
    }
    backslashes = 0;
  }
  result.append(backslashes * 2, L'\\');
  result.push_back(L'"');
  return result;
}

bool LaunchProcess(const std::wstring &executable,
                   const std::wstring &arguments) {
  if (!FileExists(executable)) {
    return false;
  }
  const std::wstring command_line =
      QuoteArgument(executable) + L" " + arguments;
  std::vector<wchar_t> mutable_command_line(command_line.begin(),
                                            command_line.end());
  mutable_command_line.push_back(L'\0');
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  const BOOL created =
      CreateProcessW(executable.c_str(), mutable_command_line.data(), nullptr,
                     nullptr, FALSE, 0, nullptr, nullptr, &startup, &process);
  if (!created) {
    return false;
  }
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  return true;
}

} // namespace omniforge
