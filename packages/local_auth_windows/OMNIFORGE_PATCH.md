# Local patch: local_auth_windows 2.0.2 (OmniForge)

Вендорная копия `local_auth_windows` 2.0.2 (BSD-3-Clause, upstream: https://github.com/flutter/packages,
`packages/local_auth/local_auth_windows`), подключена через `dependency_overrides` в корневом `pubspec.yaml`.

## Зачем

Плагин собирает C++ с `/await` и подключает `<experimental/coroutine>` (через C++/WinRT). В Visual Studio 2026
(MSVC 14.52, используется на GitHub Actions `windows-latest`) это стало ошибкой компиляции
`error C2338: STL1011: The /await compiler option, <experimental/coroutine> ... are deprecated ... You can define
_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`.

## Что изменено

- `windows/CMakeLists.txt`: для цели плагина добавлено
  `target_compile_definitions(${PLUGIN_NAME} PRIVATE _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)`.

Dart/Kotlin/C++ исходники плагина не менялись. При обновлении `local_auth` проверить, устранена ли проблема в
upstream (переход на C++20 `<coroutine>`), и при необходимости убрать override.
