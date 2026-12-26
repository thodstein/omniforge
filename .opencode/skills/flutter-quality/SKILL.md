---
name: "OmniForge Flutter quality"
description: "Проверка качества Flutter-приложения OmniForge: dart format, flutter analyze --no-pub (0 issues), flutter test --no-pub, build_runner после Drift-схемы, тесты обновлений/процессов/Drift, типовые ловушки окружения"
---

# Проверка качества Flutter-приложения OmniForge

Проект — в корне репозитория (`pubspec.yaml`, `lib/`, `test/`).

## Окружение

Flutter/Dart — `D:\tools\flutter\bin` и `D:\tools\flutter\bin\cache\dart-sdk\bin`; обёртки — `C:\Users\thods\.local\bin`.
Проектный плагин `omniforge-tools.ts` добавляет их в PATH shell-команд; при ручном запуске в PowerShell:

```powershell
$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;C:\Users\thods\.cargo\bin;" + $env:Path
```

## Обязательные проверки

```powershell
dart format lib test
flutter analyze --no-pub          # 0 issues: errors, warnings и info
flutter test --no-pub
```

- `--no-pub` используйте, когда `flutter pub get` уже выполнялся (не перекачивать зависимости на каждый прогон).
- После изменения Drift-схемы/таблиц/колонок:
  `dart run build_runner build --delete-conflicting-outputs` (поднять `schemaVersion`, добавить миграцию в `onUpgrade`,
  закоммитить сгенерированные `*.g.dart` вместе со схемой; не пересоздавать БД).
- Новые зависимости — только осознанно; после изменения `pubspec.yaml` — `flutter pub get`.

## Как писать тесты

- **Widget-тесты:** детерминированный размер экрана (`tester.view.physicalSize`, `devicePixelRatio = 1.0`, сброс в
  `addTearDown`); избегайте бесконечных `pumpAndSettle` при `CircularProgressIndicator` — используйте `pump(Duration)`
  или ожидание условия. Переопределяйте провайдеры (`ProviderScope(overrides: [...])`), не трогая сеть/диск.
- **Навигация:** тесты адаптивного каркаса для узкой (узкий экран → `NavigationBar`) и широкой (широкий экран →
  `NavigationRail`) ширины.
- **Drift:** in-memory БД (`NativeDatabase.memory()`), тесты миграций, CRUD истории/настроек/очередей, `file_hash_cache`
  инвалидация по size/mtime.
- **ProcessRunner:** реальные безопасные команды (`cmd /c echo ...`), парсинг прогресса, отмена (`CancellationToken`) —
  дерево процессов убито, потоки закрыты; для Windows-специфики `taskkill /F /T`.
- **TempFileManager:** создание/commit (SHA-256)/wipe/sweepStale в `Directory.systemTemp.createTemp(...)`, удаление в
  `finally`; проверка, что после ошибки в целевом каталоге ничего не появилось.
- **Обновления:** `MockClient` из `package:http/testing.dart` — параллельные источники манифеста (самый свежий),
  fallback на зеркала, несовпадение SHA-256/размера, отсутствие ассета; UI-тест кнопки «Проверить обновления».
- Временные каталоги — всегда уникальные и удаляются в `finally`; никакой реальной сети в тестах.

## Типовые ловушки

| Симптом                                              | Причина / решение                                                                                                             |
| ---------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `flutter`/`dart` не найдены                          | Добавь каталоги Flutter/Dart в PATH (см. выше)                                                                                |
| `flutter analyze` шумит на сгенерированных файлах    | Исключи `**/*.g.dart` в `analysis_options.yaml` (analyzer exclude), не отключай линты для кода                                |
| Тест висит на `pumpAndSettle`                        | Индикатор загрузки/анимация бесконечны — используй `pump` с длительностью/условие                                             |
| Ошибки после правки таблиц Drift                     | Запусти `build_runner build --delete-conflicting-outputs` и проверь `schemaVersion`/миграцию                                  |
| `sqlite3` hooks (SQLCipher) не собираются на Windows | Нужен компилятор C (VS Build Tools 2022 / clang-cl); проверь `flutter test test/core/database_test.dart`; в CI — Linux-раннер |
| Тест зависит от текущего времени/сети                | Зафиксируй часы/инжектируй зависимости; сеть — только MockClient/loopback                                                     |
| Windows-сборка падает на CMake                       | Убедись, что Visual Studio Build Tools 2022 (`D:\BuildTools`) видны `flutter doctor -v`                                       |

## Чек-лист перед завершением

- [ ] `dart format` применён к изменённым файлам.
- [ ] `flutter analyze --no-pub` — 0 issues.
- [ ] `flutter test --no-pub` — зелёный (или честный BLOCKED с причиной).
- [ ] Изменения Drift-схемы сопровождаются миграцией и `build_runner`.
- [ ] Все строки UI — на русском; `print()` в production отсутствует.
- [ ] `node scripts/of-guard.mjs all` — зелёный.
