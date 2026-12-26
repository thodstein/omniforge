# Local patch: flutter_secure_storage_windows 4.2.2 (OmniForge)

Вендорная копия `flutter_secure_storage_windows` 4.2.2 (MIT, upstream: https://github.com/mogol/flutter_secure_storage),
подключена через `dependency_overrides` в корневом `pubspec.yaml`.

## Зачем

Upstream-плагин для Windows использует ATL-макросы `CA2W`/`CW2A` (`#include <atlstr.h>`). Visual Studio Build Tools 2022
без опционального компонента «C++ ATL» не компилирует `atlstr.h`, из-за чего `flutter build windows` падал с
`error C1083: atlstr.h: No such file or directory`.

## Что изменено

- `windows/flutter_secure_storage_windows_plugin.cpp`:
  - удалён `#include <atlstr.h>`;
  - добавлены локальные `ToWide`/`ToNarrow` на `MultiByteToWideChar`/`WideCharToMultiByte` (UTF-8);
  - `CA2W`/`CW2A` заменены на `std::wstring`/`std::string` (с `const_cast` там, где WinAPI требует `LPWSTR`).

Функциональность и формат хранения (AES-GCM + ключ в Credential Manager, файлы `%APPDATA%`/.../`*.secure`) не менялись.
При обновлении `flutter_secure_storage` проверить, исправлен ли upstream, и при необходимости убрать override.
