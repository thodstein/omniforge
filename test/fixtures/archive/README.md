# Фикстуры архивного движка (RAR и ZSTD)

Маленькие эталонные архивы для реальных тестов `SevenZipEngine` (7-Zip 26.06):
официальный 7-Zip умеет читать RAR/RAR5 и ZSTD, но не создаёт их.

## RAR

Взяты из набора тестов libarchive (BSD-2-Clause,
`libarchive/libarchive/libarchive/test`, файлы `.rar.uu` декодированы из
uuencode без изменений):

| Файл                      | Размер | SHA-256                                                            | Содержимое                                                               |
| ------------------------- | ------ | ------------------------------------------------------------------ | ------------------------------------------------------------------------ |
| `rar5_stored.rar`         | 109 Б  | `35d75e315d164d2e329afc28f7d844f013271b4fcffd4ddd78efcdd114a383a7` | RAR5 (stored): `helloworld.txt` («hello libarchive test suite!»)         |
| `rar4_symlink.rar`        | 336 Б  | `d421b86f6290aefad61b2a36737253b2b30fe27c156bd95abfc230f24fe0307e` | RAR4: `test.txt`, символическая ссылка `testlink`, `testdir/test.txt`    |
| `rar5_multiple_files.rar` | 1656 Б | `65305723965a55a89b7e120d54807c6ae30b69532712aa20d3934296799e923b` | RAR5 (сжатый, `v6:m5`): `test1.bin`, `test2.bin` и ещё 2 файла по 4096 Б |
| `rar5_encrypted.rar`      | 391 Б  | `72b69a1d5f5757511e683a9207166c60e91ce0846ae446b8b332b085f9e0ba48` | RAR5: `a.txt`, `b.txt` (AES), `c.txt`, `d.txt` (AES) — проверка пароля   |

## ZSTD

Сгенерированы Node.js 24 (`zlib.zstdCompressSync`, официальный libzstd):

| Файл            | Размер | SHA-256                                                            | Содержимое                                                   |
| --------------- | ------ | ------------------------------------------------------------------ | ------------------------------------------------------------ |
| `hello.txt.zst` | 37 Б   | `ec17e829bad313bd96bc0f42eb687189767bc00efedb557ba73ec3d2be121763` | поток ZSTD: 400 Б (`'OmniForge ZSTD test\n' * 20`)           |
| `docs.tar.zst`  | 133 Б  | `f737ea46f8f404b1903fdd439b1a6002fc2e41bb83c61f7baa90b4e26778c3ea` | поток ZSTD от TAR с `docs/hello.txt` («Hello from tar.zst!») |
