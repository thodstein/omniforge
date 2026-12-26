# Фикстуры электронной подписи (CMS SignedData / PKCS#7)

Набор минимальных фикстур для тестов `test/core/cms_inspector_test.dart`
(`lib/core/crypto/cms_inspector.dart`). Все файлы сгенерированы один раз OpenSSL 4.1.0
(Git for Windows, `C:\Program Files\Git\usr\bin\openssl.exe`). Приватные ключи и
конфигурационные файлы создавались во временном каталоге вне репозитория и удалены;
в репозитории только сертификаты, документ и подписи.

## Состав

| Файл              | Описание                                                                                                                                                                           |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `doc.bin`         | Подписываемый документ (1 690 байт, русский текст, LF).                                                                                                                            |
| `rsa-cert.pem`    | Самоподписанный X.509 v3 RSA-2048 (SHA-256): CN/ФИО, O, OU, C, ST, L, email, INN (NumericString), OGRN, SNILS, SKI/`digitalSignature`.                                             |
| `ec-cert.pem`     | Самоподписанный X.509 v3 ECDSA P-256 (prime256v1, SHA-256): ИП, INN, OGRNIP, SNILS, email, SKI/`digitalSignature`.                                                                 |
| `detached.p7s`    | Отсоединённая CMS SignedData, DER, RSA SHA-256, signedAttrs (detached).                                                                                                            |
| `detached.sig`    | Копия `detached.p7s` (проверка расширения `.sig`).                                                                                                                                 |
| `detached.pem`    | `detached.p7s` в PEM (`-----BEGIN CMS-----`), тот же CMS байт-в-байт.                                                                                                              |
| `attached.p7s`    | Присоединённая CMS (`-nodetach`), DER, RSA SHA-256.                                                                                                                                |
| `noattr.p7s`      | Отсоединённая CMS без signedAttrs (`-noattr`), DER, RSA SHA-256.                                                                                                                   |
| `sha384.p7s`      | Отсоединённая CMS, DER, RSA SHA-384.                                                                                                                                               |
| `sha512.p7s`      | Отсоединённая CMS, DER, RSA SHA-512.                                                                                                                                               |
| `pss.p7s`         | Отсоединённая CMS, DER, RSA-PSS SHA-256, saltLength = digest (32).                                                                                                                 |
| `ec-sha256.p7s`   | Отсоединённая CMS, DER, ECDSA P-256 SHA-256.                                                                                                                                       |
| `ec-sha384.p7s`   | Отсоединённая CMS, DER, ECDSA P-256 SHA-384.                                                                                                                                       |
| `multi.p7s`       | Отсоединённая CMS с двумя подписантами (RSA SHA-256 + ECDSA SHA-256).                                                                                                              |
| `nocerts.p7s`     | Отсоединённая CMS без сертификата подписанта (`-nocerts`), DER.                                                                                                                    |
| `keyid.p7s`       | Отсоединённая CMS, где sid подписанта — subjectKeyIdentifier (`-keyid`).                                                                                                           |
| `signed.pdf`      | Минимальный PDF 1.7 (7 045 байт) со встроенной подписью `/Sig` (`/ByteRange [0 756 6758 287]`, `/Contents` 3 000 байт с DER CMS и хвостовыми нулями); для `PdfSignatureExtractor`. |
| `signed-cert.pem` | Самоподписанный сертификат RSA-2048 подписи `signed.pdf` (CN `OmniForge Test Signer`, O `OmniForge Test`, email `test@omniforge.local`).                                           |

## Параметры сертификатов

- `rsa-cert.pem`: серийный номер `1122334455667788`, срок действия
  `2026-12-26 13:21:15 UTC` — `2036-12-23 13:21:15 UTC`,
  SHA-256 отпечаток `b5066ea93ab1929696cc4060e4776ccb560a00c861e08dce902344c3cbd323be`.
- `ec-cert.pem`: серийный номер `2233445566778899`, срок действия
  `2026-12-26 13:21:31 UTC` — `2036-12-23 13:21:31 UTC`,
  SHA-256 отпечаток `4728a2f24c61b833365e98cd8b6ddff9bbf9a5d5233ac2389669a58084aaed0f`.
- SKI RSA: `1bf301e8fbdf2781e274f9b9a023f951d2faa835`,
  SKI ECDSA: `9c90a11628577d3d55d2fc78f7a06925adca57c4`.

## Как перегенерировать (OpenSSL CLI)

Временный каталог, конфиг `req` с `string_mask = utf8only`, `utf8 = yes` и секцией `dn`
(`C`, `ST`, `L`, `O`, `OU`, `CN`, `emailAddress`, `INN`, `OGRN`, `SNILS` / `OGRNIP`),
`x509_extensions` с `basicConstraints`, `keyUsage`, `extendedKeyUsage`,
`subjectKeyIdentifier = hash`, `authorityKeyIdentifier = keyid,issuer`.
OpenSSL сам кодирует INN/OGRN/SNILS/OGRNIP как `NumericString`; значение SNILS в конфиге
указывается без разделителей (11 цифр).

```powershell
$openssl = 'C:\Program Files\Git\usr\bin\openssl.exe'
$openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out rsa-key.pem
$openssl req -x509 -new -key rsa-key.pem -out rsa-cert.pem -days 3650 `
  -set_serial 0x1122334455667788 -config rsa.cnf -extensions v3
$openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out ec-key.pem
$openssl req -x509 -new -key ec-key.pem -out ec-cert.pem -days 3650 `
  -set_serial 0x2233445566778899 -config ec.cnf -extensions v3

$openssl cms -sign -in doc.bin -binary -outform DER -out detached.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha256
$openssl cms -cmsout -inform DER -in detached.p7s -outform PEM -out detached.pem
$openssl cms -sign -in doc.bin -binary -outform DER -out attached.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha256 -nodetach
$openssl cms -sign -in doc.bin -binary -outform DER -out noattr.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha256 -noattr
$openssl cms -sign -in doc.bin -binary -outform DER -out sha384.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha384
$openssl cms -sign -in doc.bin -binary -outform DER -out sha512.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha512
$openssl cms -sign -in doc.bin -binary -outform DER -out pss.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha256 `
  -keyopt rsa_padding_mode:pss -keyopt rsa_pss_saltlen:digest
$openssl cms -sign -in doc.bin -binary -outform DER -out ec-sha256.p7s `
  -signer ec-cert.pem -inkey ec-key.pem -md sha256
$openssl cms -sign -in doc.bin -binary -outform DER -out ec-sha384.p7s `
  -signer ec-cert.pem -inkey ec-key.pem -md sha384
$openssl cms -sign -in doc.bin -binary -outform DER -out multi.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem `
  -signer ec-cert.pem -inkey ec-key.pem -md sha256
$openssl cms -sign -in doc.bin -binary -outform DER -out nocerts.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha256 -nocerts
$openssl cms -sign -in doc.bin -binary -outform DER -out keyid.p7s `
  -signer rsa-cert.pem -inkey rsa-key.pem -md sha256 -keyid
Copy-Item detached.p7s detached.sig
```

Флаг `-binary` обязателен и при подписи, и при проверке (`openssl cms -verify -binary`),
иначе OpenSSL канонизирует переводы строк и подпись не сходится с `doc.bin`.

## Встроенная подпись PDF (`signed.pdf`)

`PdfSignatureExtractor` проверяет `/ByteRange` и `/Contents` встроенной подписи PDF
через `CmsInspector.inspectDetachedRanges`. Для фикстуры собрана минимальная структура
PDF 1.7 (каталог, страница A4, текст «Signed PDF test page», AcroForm-поле
`Signature1`, словарь `/Sig` с `/SubFilter /adbe.pkcs7.detached`):

1. В `/Contents <...>` зарезервированы 3 000 байт (6 000 hex-символов), в `/ByteRange`
   заранее записаны числа фиксированной ширины;
2. диапазоны `[0, начало_<hex>, конец_hex>, длина_хвоста]` охватывают весь файл, кроме
   `<hex>`, а xref-смещения не меняются после заполнения hex;
3. содержимое диапазонов подписано `openssl cms -sign -binary -outform DER -md sha256`,
   DER дополнен нулями до 3 000 байт и вписан в `/Contents`;
4. приватный ключ и cert.pem создавались во временном каталоге вне репозитория; в
   репозитории остались только `signed.pdf` и `signed-cert.pem`.

`qpdf --check test/fixtures/signature/signed.pdf` завершается с кодом 0; подпись
криптографически проверяется тестами `test/core/pdf_signature_extractor_test.dart`.
