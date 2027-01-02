#ifndef OMNIFORGE_SHELL_EXT_UTIL_H_
#define OMNIFORGE_SHELL_EXT_UTIL_H_

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef WINVER
#define WINVER 0x0A00
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>

#include <string>
#include <vector>

namespace omniforge {

// HINSTANCE DLL (заполняется в DllMain).
extern HINSTANCE g_module_instance;

// Счётчик живых COM-объектов и LockServer для DllCanUnloadNow.
void LockModule();
void UnlockModule();
LONG ModuleLockCount();

// Полный путь к этой DLL.
std::wstring ModulePath();

// Каталог этой DLL (без завершающего '\').
std::wstring ModuleDirectory();

// Проверка существования обычного файла.
bool FileExists(const std::wstring &path);

// Чтение строкового значения реестра; пустая строка при ошибке/отсутствии.
std::wstring ReadRegistryString(HKEY root, const wchar_t *subkey,
                                const wchar_t *value_name);

// Возвращает путь к omniforge.exe: HKCU\Software\OmniForge\InstallPath,
// затем каталог этой DLL. Пустая строка, если файл не найден.
std::wstring ResolveExecutablePath();

// Экранирует аргумент командной строки Windows (заключает в кавычки).
std::wstring QuoteArgument(const std::wstring &arg);

// Запускает приложение без ожидания завершения (GUI, без консоли).
bool LaunchProcess(const std::wstring &executable,
                   const std::wstring &arguments);

} // namespace omniforge

#endif // OMNIFORGE_SHELL_EXT_UTIL_H_
