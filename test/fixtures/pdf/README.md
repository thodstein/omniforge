# PDF test fixtures

Локальные копии PDF-фикстур (заменяют зависимость тестов от git-ignored `donors/`):

| Файл                          | Назначение                                                            |
| ----------------------------- | --------------------------------------------------------------------- |
| `test-3page.pdf`              | 3 страницы A5 с текстовым слоем «Page 1…3» (движок/задания PDF)       |
| `multipage-6.pdf`             | 6 страниц для merge/split/диффа                                       |
| `ocr-scanned.pdf`             | скан с изображением для проверки сжатия PDF                           |
| `garbage.pdf`                 | повреждённый PDF (repair должен вернуть ошибку)                       |
| `form-acroform.pdf`           | AcroForm: text/checkbox/choice/radio (`color_pick` Yes/No), read-only |
| `mushroom-life.pdf`           | 4 страницы со встроенными шрифтами и метаданными Info (PDF/A, XMP)    |
| `viewer-portfolio-sample.pdf` | PDF с вложением (удаление вложений в `pdf.metadata`)                  |

Фикстуры используются только тестами (`test/engines/windows_pdf_engine_test.dart`,
`test/features/pdf_tools/pdf_jobs_test.dart`) и не содержат персональных данных.
