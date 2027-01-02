# donor_sync — обновление донорских материалов OmniForge

Внутренний сервисный инструмент разработки. Он держит в синхроне файлы, скопированные
в репозиторий из локальных репозиториев-доноров (`donors/`), и манифест
`assets/donor/sync_manifest.json` с SHA-256 и размерами целевых файлов.

- **Рантайм приложения о донорах не знает.** Пользовательские поверхности OmniForge
  не упоминают сторонние проекты; трассировка ведётся только в `docs/09_DONORS.md`
  и в этом инструменте. Манифест — служебный файл репозитория, а не ассет UI.
- **Python разрешён только в `tools/`** (см. `AGENTS.md` §1.1): рантайм остаётся
  Dart/Flutter/Kotlin/C++/PowerShell, а генераторы и сервисные скрипты живут здесь.
- **Только стандартная библиотека Python** (без `pip`), нужен Python 3.11+.
- **Детерминированно и идемпотентно:** JSON без временных меток (`sort_keys`,
  `indent=2`, UTF-8, завершающий перевод строки), повторный `update` без изменений
  печатает «Изменений: 0» и не переписывает ни target-файлы, ни манифест.

## Синхронизируемые записи

Список записей задан константой `ENTRY_SPECS` в `tools/donor_sync/donor_sync.py`:

- 4 XML-пресета FileConverter (`Settings.default.xml` и три образца из
  `PresetSamples/`) → `assets/donor/fileconverter/`;
- 2 шрифта Montserrat из ImageToolbox (`montserrat_regular.ttf`,
  `montserrat_variable.ttf`) → `assets/fonts/Montserrat-Regular.ttf`,
  `assets/fonts/Montserrat-Variable.ttf`.

Дополнительно в манифесте есть справочная секция `ports` — список идей, перенесённых
в код OmniForge (без копирования и без проверки по хешам). Она нужна только для
трассировки к `docs/09_DONORS.md`.

## Команды

Запуск из корня репозитория (Windows PowerShell, Linux/macOS — аналогично):

```powershell
# Проверка целостности target-файлов по манифесту; donors/ не требуется.
python tools/donor_sync/donor_sync.py check --root .

# Информационное сравнение target ↔ манифест ↔ источник (exit 0 при любых статусах).
python tools/donor_sync/donor_sync.py status --root . --source donors

# Предпросмотр обновления: ничего не пишет.
python tools/donor_sync/donor_sync.py update --root . --dry-run

# Проверка расхождений перед CI/коммитом: exit 1, если что-то требует обновления,
# при этом ничего не изменяется.
python tools/donor_sync/donor_sync.py update --root . --check

# Применить обновление из donors/ (атомарная запись + обновление манифеста).
python tools/donor_sync/donor_sync.py update --root .

# check + сверка с источником, если каталог доноров доступен.
python tools/donor_sync/donor_sync.py verify --root . --source donors

# Перегенерировать манифест по текущим target-файлам, НЕ меняя target.
python tools/donor_sync/donor_sync.py manifest --root . --source donors

# Тесты инструмента (unittest, stdlib).
python -m unittest discover -s tools/donor_sync/tests -v
```

`--source` по умолчанию — `donors` относительно `--root`; можно передать другой
каталог (относительный или абсолютный), например `--source D:\OmniForge\donors`.
В манифесте пути всегда относительные от корня репозитория и начинаются с `donors/`.

### Коды выхода

| Команда    | 0                                                                    | 1                                                     |
| ---------- | -------------------------------------------------------------------- | ----------------------------------------------------- |
| `check`    | все target совпали с манифестом                                      | есть расхождения/пропажи, нет или повреждён манифест  |
| `status`   | статусы выведены (даже при расхождениях)                             | ошибка чтения/валидации манифеста                     |
| `update`   | изменения применены (или их нет); нет источника — предупреждение и 0 | ошибка манифеста/ФС, либо `--check` нашёл расхождения |
| `verify`   | check и сверка с источником пройдены                                 | ошибка check/сверки или манифеста                     |
| `manifest` | манифест записан или уже актуален                                    | target отсутствует или ошибка ФС                      |

### Статусы `status`

- `identical` — target, манифест и источник совпадают;
- `outdated (source changed)` — target верен манифесту, но источник изменился;
- `modified (target drift)` — target не совпадает с манифестом;
- `missing-target` — target отсутствует;
- `missing-source` — каталог доноров есть, но конкретного файла источника нет;
- `source-missing` — каталог доноров недоступен, проверена только целостность по манифесту.

Если источник пропал, `update` не удаляет target и не выкидывает запись из манифеста:
он выводит предупреждение, оставляет запись и завершается с кодом 0. При `--check`
любые требуемые изменения (файлы или манифест) дают exit 1 и ничего не изменяют.

## Формат манифеста

`assets/donor/sync_manifest.json`:

```json
{
  "format": 1,
  "tool": "donor_sync",
  "version": "1.0.0",
  "entries": [
    {
      "id": "fileconverter-settings-default",
      "kind": "file",
      "target": "assets/donor/fileconverter/Settings.default.xml",
      "source": "donors/FileConverter/Application/FileConverter/Settings.default.xml",
      "sha256": "de9823cd862be7234513c4e0b76cc3d5fcb99ab2ab4f3c5d123c1be944dca8b7",
      "size": 97832,
      "source_commit": "5dce6c0980635e3a6ae8d8acff235bcc9b1441a4"
    }
  ],
  "ports": [
    {
      "id": "fileconverter-presets",
      "donor": "FileConverter",
      "source": "donors/FileConverter/Application/FileConverter/Settings.default.xml",
      "targets": ["lib/core/content/fileconverter_presets.dart"],
      "description": "Разбор XML-пресетов File Converter и сопоставление параметров с convert.file."
    }
  ]
}
```

- `sha256`/`size` относятся к **target**-файлу в репозитории — именно их проверяет
  `check` без доноров.
- `source` — путь относительно корня репозитория, обязательно внутри `donors/`.
- `source_commit` — необязательный базовый коммит донора из `donors/<Donor>/.git`
  (читается напрямую из файлов `.git`, без запуска git); записывается при генерации
  манифеста и при копировании изменённого файла.
- `ports` — необязательная справочная секция, по хешам не проверяется.

Валидация путей запрещает абсолютные пути, буквы дисков, обратные слэши, `.` и `..`
в сегментах, а `safe_join` дополнительно проверяет, что итоговый путь не выходит за
пределы корня (включая симлинки).

## Как добавить новую запись

1. Добавьте словарь в `ENTRY_SPECS` в `tools/donor_sync/donor_sync.py`:
   `id`, `kind`, `target`, `source` (`donors/<Donor>/...`, относительные POSIX-пути).
2. Убедитесь, что target уже лежит в репозитории (или source доступен и вы готовы
   выполнить `update`, который создаст недостающий target с каталогами).
3. Выполните `python tools/donor_sync/donor_sync.py manifest --root .` и проверьте
   вывод: при расхождении источника с target будет предупреждение, но target не
   изменится. Затем `update --dry-run` и `update` при необходимости.
4. Прогоните `check`, `verify` и тесты `tools/donor_sync/tests`.

## Связь с `docs/09_DONORS.md` и скрытой интеграцией

- `docs/09_DONORS.md` — единственный пользовательский/документационный след
  происхождения материалов: какие доноры и что именно из них перенесено.
- В приложении (UI, строки, «О программе») доноры не упоминаются; см. также
  `assets/fonts/DONORS.md` для атрибуции шрифтов.
- `sync_manifest.json` и `donor_sync.py` — внутренний инструмент репозитория:
  он позволяет без `donors/` проверить целостность скопированных ассетов (CI,
  чистая машина) и с `donors/` детерминированно подтянуть обновления.

## Проверки в репозитории

- `python tools/donor_sync/donor_sync.py check --root .` — целостность ассетов;
- `python tools/donor_sync/donor_sync.py status --root .` — сверка с `donors/`, если он есть;
- `python tools/donor_sync/donor_sync.py update --root . --dry-run` — предпросмотр;
- `python -m unittest discover -s tools/donor_sync/tests -v` — тесты инструмента;
- `node scripts/of-guard.mjs all` — общие guard-проверки (Python в `tools/` разрешён).
