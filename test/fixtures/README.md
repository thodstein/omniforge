# Тестовые фикстуры OmniForge

- `exif_rich.jpg` — JPEG 64×48 с богатым EXIF-блоком (Make/Model/Artist/Copyright/GPS и др.).
  Источник: тестовый ассет `metadata_round_trip/rich.jpg` из проекта-донора ImageToolbox
  (T8RIN/ImageToolbox), используется только для локальных тестов чтения/редактирования EXIF.
- `signature/` — набор фикстур CMS SignedData/X.509 (`.p7s`, `.sig`, PEM, сертификаты, `doc.bin`) и встроенной
  подписи PDF (`signed.pdf`), сгенерированных OpenSSL 4.1.0 локально; приватные ключи удалены. Подробности и
  команды перегенерации — `signature/README.md`. Используются тестами `cms_inspector_test.dart` и
  `pdf_signature_extractor_test.dart`.
