# ICC-профиль sRGB для PDF/A

`sRGB2014.icc` — стандартный ICC-профиль sRGB (описание профиля `sRGB2014`, 3024 байта),
используется только как встраиваемый профиль `DestOutputProfile` в `OutputIntent`
(`/S /GTS_PDFA1`) при структурном экспорте PDF/A.

Профиль распространяется International Color Consortium (ICC) для sRGB-цветового
пространства; файл включён в ресурсы приложения (`pubspec.yaml` → `assets/icc/`) и
передаётся PDF-движку при экспорте PDF/A. Сертификация PDF/A (veraPDF) не выполняется:
экспорт структурный (см. `ARCHITECTURE.md`, `PROGRESS.md`).
