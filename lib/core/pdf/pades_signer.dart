import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils;
import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart' as pc;

import '../crypto/cms_inspector.dart';
import 'der_codec.dart';
import 'pdf_timestamp.dart';

/// Ошибка подписания PDF (сертификат/ключ, структура PDF, CMS).
class PadesSignException implements Exception {
  const PadesSignException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Загруженная идентичность подписанта: сертификат и соответствующий RSA-ключ.
class PadesSigningIdentity {
  PadesSigningIdentity({
    required this.certificateDer,
    required this.certificate,
    required this.privateKey,
    required this.expired,
    required this.notYetValid,
    this.extraCertificates = const <Uint8List>[],
  });

  /// DER-кодировка сертификата подписанта.
  final Uint8List certificateDer;

  /// Разобранные реквизиты сертификата (CN, O, ИНН/ОГРН, срок действия).
  final CmsCertificate certificate;

  /// Закрытый ключ RSA (modulus, d, p, q).
  final pc.RSAPrivateKey privateKey;

  /// Срок действия сертификата истёк на момент проверки.
  final bool expired;

  /// Сертификат ещё не вступил в силу на момент проверки.
  final bool notYetValid;

  /// Дополнительные сертификаты цепочки (если есть в PKCS#12/PEM).
  final List<Uint8List> extraCertificates;

  /// Сертификат действителен на момент проверки (без проверки цепочки доверия).
  bool get validNow => !expired && !notYetValid;

  String? get commonName => certificate.commonName;

  String? get organization => certificate.organization;
}

/// Параметры подписи PDF.
class PadesSignOptions {
  const PadesSignOptions({
    this.fieldName,
    this.reason,
    this.location,
    this.contactInfo,
    this.timestampUrl,
    this.signingTime,
  });

  /// Имя поля подписи; `null` — автоматический подбор свободного имени
  /// (`Signature1`, `Signature2`, …).
  final String? fieldName;

  /// Причина подписания (словарь `/Reason`).
  final String? reason;

  /// Место подписания (словарь `/Location`).
  final String? location;

  /// Контактные данные подписанта (словарь `/ContactInfo`).
  final String? contactInfo;

  /// URL службы меток времени RFC 3161; `null` — без сети и без метки времени.
  final String? timestampUrl;

  /// Момент подписания; `null` — текущее время UTC.
  final DateTime? signingTime;
}

/// Результат подписания PDF.
class PadesSignResult {
  const PadesSignResult({
    required this.pdfBytes,
    required this.cmsBytes,
    required this.byteRange,
    required this.digestSha256Hex,
    required this.fieldName,
    required this.timestamped,
    required this.algorithm,
    required this.signatureBytes,
    this.timestampUrl,
    this.timestampGenTime,
  });

  /// Итоговый PDF с инкрементальным обновлением и встроенной подписью.
  final Uint8List pdfBytes;

  /// DER CMS SignedData (detached).
  final Uint8List cmsBytes;

  /// Массив `/ByteRange` итогового PDF.
  final List<int> byteRange;

  /// SHA-256 подписанных диапазонов (hex в нижнем регистре).
  final String digestSha256Hex;

  /// Имя поля подписи в AcroForm.
  final String fieldName;

  /// В CMS встроен токен метки времени TSA.
  final bool timestamped;

  /// Адрес службы меток времени, если использовалась.
  final String? timestampUrl;

  /// Время генерации метки TSA (UTC ISO-8601), если использовалась.
  final String? timestampGenTime;

  /// Имя алгоритма подписи для отчёта.
  final String algorithm;

  /// Размер CMS в байтах (без выравнивающих нулей `/Contents`).
  final int signatureBytes;
}

/// Загрузка сертификата и ключа из PEM/DER/PKCS#12.
abstract final class PadesCredentialLoader {
  static const String _rsaEncryptionOid = '1.2.840.113549.1.1.1';
  static const String _rsaPssOid = '1.2.840.113549.1.1.10';
  static const String _pbes2Oid = '1.2.840.113549.1.5.13';
  static const String _pbkdf2Oid = '1.2.840.113549.1.5.12';
  static const String _pkcs12PbePrefix = '1.2.840.113549.1.12.1.';
  static const String _dataOid = '1.2.840.113549.1.7.1';
  static const String _encryptedDataOid = '1.2.840.113549.1.7.6';

  /// Загружает идентичность подписанта.
  ///
  /// [certOrStoreBytes] — PEM-сертификат (возможно с ключом в том же файле),
  /// DER-сертификат либо PKCS#12/PFX. [privateKeyBytes] — отдельный PEM/DER
  /// ключ. [certPassword] — пароль PKCS#12; [keyPassword] — пароль закрытого
  /// ключа (PKCS#8 PBES2, legacy PEM, PKCS#12 PBE). [pkcs12] — принудительный
  /// выбор формата; `null` — автоопределение.
  static PadesSigningIdentity load({
    required Uint8List certOrStoreBytes,
    Uint8List? privateKeyBytes,
    String? certPassword,
    String? keyPassword,
    bool? pkcs12,
    DateTime? now,
  }) {
    if (certOrStoreBytes.isEmpty) {
      throw const PadesSignException('Файл сертификата пуст.');
    }
    final usePkcs12 =
        pkcs12 ??
        (!_looksLikePem(certOrStoreBytes) &&
            !_looksLikeX509Der(certOrStoreBytes) &&
            _looksLikePfx(certOrStoreBytes));
    if (usePkcs12) {
      return loadPkcs12(certOrStoreBytes, password: certPassword, now: now);
    }
    return _loadPemOrDer(
      certOrStoreBytes,
      privateKeyBytes: privateKeyBytes,
      keyPassword: keyPassword,
      now: now,
    );
  }

  /// Загружает идентичность из PKCS#12/PFX.
  static PadesSigningIdentity loadPkcs12(
    Uint8List bytes, {
    String? password,
    DateTime? now,
  }) {
    try {
      final contents = _parsePkcs12(bytes, password);
      final selected = _selectIdentity(contents.certificates, contents.keys);
      return _buildIdentity(
        selected.certDer,
        selected.key,
        selected.extras,
        now ?? DateTime.now(),
      );
    } on PadesSignException {
      rethrow;
    } on FormatException catch (error) {
      throw PadesSignException(
        'Некорректный файл PKCS#12: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw PadesSignException(
        'Не удалось прочитать PKCS#12: $error',
        cause: error,
      );
    }
  }

  static bool _looksLikePem(Uint8List bytes) {
    final text = latin1.decode(bytes, allowInvalid: true);
    return text.contains('-----BEGIN ');
  }

  static bool _looksLikeX509Der(Uint8List bytes) {
    try {
      final root = Der.parse(bytes);
      if (root.tag != Der.tagSequence || root.end != bytes.length) return false;
      final parts = root.children();
      if (parts.length != 3) return false;
      return parts[0].tag == Der.tagSequence &&
          parts[1].tag == Der.tagSequence &&
          parts[2].tag == Der.tagBitString;
    } on FormatException {
      return false;
    }
  }

  static bool _looksLikePfx(Uint8List bytes) {
    try {
      final root = Der.parse(bytes);
      if (root.tag != Der.tagSequence) return false;
      final parts = root.children();
      if (parts.length < 2) return false;
      if (parts[0].tag != Der.tagInteger) return false;
      if (Der.readInteger(parts[0].value) != BigInt.from(3)) return false;
      if (parts[1].tag != Der.tagSequence) return false;
      final contentInfo = parts[1].children();
      if (contentInfo.length < 2 ||
          contentInfo[0].tag != Der.tagObjectIdentifier) {
        return false;
      }
      final oid = Der.readOid(contentInfo[0].value);
      return oid == _dataOid || oid == _encryptedDataOid;
    } on FormatException {
      return false;
    }
  }

  static PadesSigningIdentity _loadPemOrDer(
    Uint8List certOrStoreBytes, {
    Uint8List? privateKeyBytes,
    String? keyPassword,
    DateTime? now,
  }) {
    try {
      final certDers = <Uint8List>[];
      List<_PemBlock> certBlocks = const <_PemBlock>[];
      if (_looksLikePem(certOrStoreBytes)) {
        certBlocks = _readPemBlocks(certOrStoreBytes);
        for (final block in certBlocks) {
          if (_isCertificateLabel(block.label)) {
            certDers.add(_extractCertificateDer(block.der));
          }
        }
      } else {
        final root = Der.parse(certOrStoreBytes);
        certDers.add(Uint8List.fromList(root.bytes));
      }
      if (certDers.isEmpty) {
        throw const PadesSignException(
          'В файле не найден сертификат X.509 (ожидается PEM-блок CERTIFICATE '
          'или DER-сертификат).',
        );
      }

      pc.RSAPrivateKey? key;
      if (privateKeyBytes != null && privateKeyBytes.isNotEmpty) {
        key = _loadKeyBytes(privateKeyBytes, keyPassword);
      } else if (_looksLikePem(certOrStoreBytes)) {
        final keyBlocks = certBlocks
            .where((block) => _isPrivateKeyLabel(block.label))
            .toList(growable: false);
        if (keyBlocks.isNotEmpty) {
          key = _loadKeyBlock(keyBlocks.first, keyPassword);
        }
      }
      if (key == null) {
        throw const PadesSignException(
          'Не найден закрытый ключ RSA. Укажите файл ключа (keyPath) или '
          'используйте PKCS#12.',
        );
      }
      final selected = _selectIdentity(certDers, <pc.RSAPrivateKey>[key]);
      return _buildIdentity(
        selected.certDer,
        selected.key,
        selected.extras,
        now ?? DateTime.now(),
      );
    } on PadesSignException {
      rethrow;
    } on FormatException catch (error) {
      throw PadesSignException(
        'Некорректные данные сертификата или ключа: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw PadesSignException(
        'Не удалось загрузить сертификат или ключ: $error',
        cause: error,
      );
    }
  }

  static pc.RSAPrivateKey _loadKeyBytes(Uint8List bytes, String? password) {
    if (_looksLikePem(bytes)) {
      final blocks = _readPemBlocks(bytes);
      final keyBlock = blocks
          .where((block) => _isPrivateKeyLabel(block.label))
          .toList(growable: false);
      if (keyBlock.isEmpty) {
        throw const PadesSignException(
          'В файле ключа не найден PEM-блок закрытого ключа.',
        );
      }
      return _loadKeyBlock(keyBlock.first, password);
    }
    final root = Der.parse(bytes);
    if (root.tag != Der.tagSequence) {
      throw const PadesSignException('Файл ключа не является DER-структурой.');
    }
    final parts = root.children();
    if (parts.isEmpty) {
      throw const PadesSignException('Пустая DER-структура ключа.');
    }
    if (parts.first.tag == Der.tagSequence) {
      final encrypted = _parseEncryptedPrivateKeyInfo(root);
      final inner = _decryptEncryptedPrivateKeyInfo(
        encrypted.algorithm,
        encrypted.encryptedData,
        password,
      );
      return _parsePrivateKeyBytes(inner);
    }
    return _parsePrivateKeyBytes(Uint8List.fromList(root.bytes));
  }

  static pc.RSAPrivateKey _loadKeyBlock(_PemBlock block, String? password) {
    final label = block.label.toUpperCase();
    switch (label) {
      case 'PRIVATE KEY':
        return _parsePrivateKeyBytes(block.der);
      case 'RSA PRIVATE KEY':
        final procType = block.headers['proc-type'];
        final dekInfo = block.headers['dek-info'];
        if (procType != null &&
            procType.toUpperCase().contains('ENCRYPTED') &&
            dekInfo != null) {
          return _decryptLegacyEncryptedRsaKey(block.der, dekInfo, password);
        }
        return _parsePrivateKeyBytes(block.der);
      case 'ENCRYPTED PRIVATE KEY':
        return _parsePrivateKeyBytes(
          _decryptPkcs8Encrypted(block.der, password),
        );
      case 'EC PRIVATE KEY':
      case 'DSA PRIVATE KEY':
        throw PadesSignException(
          'Ключи $label не поддерживаются: требуются ключи RSA.',
        );
      default:
        throw PadesSignException('Неподдерживаемый тип ключа: $label.');
    }
  }

  static bool _isCertificateLabel(String label) {
    final normalized = label.toUpperCase();
    return normalized == 'CERTIFICATE' ||
        normalized == 'X509 CERTIFICATE' ||
        normalized == 'TRUSTED CERTIFICATE';
  }

  static bool _isPrivateKeyLabel(String label) {
    final normalized = label.toUpperCase();
    return normalized == 'PRIVATE KEY' ||
        normalized == 'RSA PRIVATE KEY' ||
        normalized == 'ENCRYPTED PRIVATE KEY' ||
        normalized == 'EC PRIVATE KEY' ||
        normalized == 'DSA PRIVATE KEY';
  }

  static Uint8List _extractCertificateDer(Uint8List bytes) {
    final root = Der.parse(bytes);
    return Uint8List.fromList(root.bytes);
  }

  static List<_PemBlock> _readPemBlocks(Uint8List bytes) {
    final text = latin1.decode(bytes, allowInvalid: true);
    final blocks = <_PemBlock>[];
    final pattern = RegExp(
      r'-----BEGIN ([A-Z0-9 ]+)-----([\s\S]*?)-----END \1-----',
    );
    for (final match in pattern.allMatches(text)) {
      final label = match.group(1)!.trim();
      final body = match.group(2)!;
      final lines = body.split(RegExp(r'\r?\n'));
      final headers = <String, String>{};
      var index = 0;
      while (index < lines.length) {
        final line = lines[index].trim();
        if (line.isEmpty) {
          index++;
          break;
        }
        final colon = line.indexOf(':');
        if (colon <= 0) break;
        headers[line.substring(0, colon).trim().toLowerCase()] = line
            .substring(colon + 1)
            .trim();
        index++;
      }
      final base64Part = lines
          .sublist(index)
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .join();
      if (base64Part.isEmpty) {
        throw FormatException('Пустой PEM-блок $label.');
      }
      final Uint8List der;
      try {
        der = base64.decode(base64Part);
      } on FormatException catch (error) {
        throw FormatException('Некорректный base64 в PEM-блоке $label: $error');
      }
      blocks.add(_PemBlock(label: label, headers: headers, der: der));
    }
    return blocks;
  }

  static ({DerElement algorithm, Uint8List encryptedData})
  _parseEncryptedPrivateKeyInfo(DerElement root) {
    final parts = root.children();
    if (parts.length != 2 ||
        parts[0].tag != Der.tagSequence ||
        parts[1].tag != Der.tagOctetString) {
      throw const FormatException('Повреждён EncryptedPrivateKeyInfo.');
    }
    return (
      algorithm: parts[0],
      encryptedData: Uint8List.fromList(parts[1].octetStringValue()),
    );
  }

  static Uint8List _decryptPkcs8Encrypted(Uint8List bytes, String? password) {
    final root = Der.parse(bytes);
    if (root.tag != Der.tagSequence) {
      throw const FormatException(
        'EncryptedPrivateKeyInfo должен быть SEQUENCE.',
      );
    }
    final parsed = _parseEncryptedPrivateKeyInfo(root);
    return _decryptEncryptedPrivateKeyInfo(
      parsed.algorithm,
      parsed.encryptedData,
      password,
    );
  }

  static Uint8List _decryptEncryptedPrivateKeyInfo(
    DerElement algorithm,
    Uint8List encryptedData,
    String? password,
  ) {
    final algParts = algorithm.children();
    if (algParts.isEmpty || algParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException('Повреждён AlgorithmIdentifier ключа.');
    }
    final oid = Der.readOid(algParts[0].value);
    if (oid == _pbes2Oid) {
      if (algParts.length < 2) {
        throw const FormatException('В PBES2 отсутствуют параметры.');
      }
      final pw = Uint8List.fromList(utf8.encode(password ?? ''));
      return _decryptPbes2(
        algParts[1],
        encryptedData,
        pw,
        password == null || password.isEmpty
            ? 'Закрытый ключ зашифрован: укажите пароль (keyPassword).'
            : 'Не удалось расшифровать закрытый ключ: неверный пароль или '
                  'повреждённый файл.',
      );
    }
    if (oid.startsWith(_pkcs12PbePrefix)) {
      final candidates = _pkcs12PasswordCandidates(password);
      final parameters = algParts.length > 1 ? algParts[1] : null;
      return _tryPasswords(
        candidates,
        (candidate) =>
            _tryDecryptPkcs12Pbe(oid, parameters, encryptedData, candidate),
        password == null || password.isEmpty
            ? 'Закрытый ключ зашифрован: укажите пароль (keyPassword).'
            : 'Не удалось расшифровать закрытый ключ: неверный пароль или '
                  'повреждённый файл.',
      );
    }
    throw PadesSignException(
      'Неподдерживаемый алгоритм шифрования закрытого ключа: OID $oid.',
    );
  }

  static pc.RSAPrivateKey _parsePrivateKeyBytes(Uint8List bytes) {
    final root = Der.parse(bytes);
    if (root.tag != Der.tagSequence) {
      throw const FormatException('Закрытый ключ должен быть SEQUENCE.');
    }
    final parts = root.children();
    if (parts.isEmpty) {
      throw const FormatException('Пустая структура закрытого ключа.');
    }
    if (parts.first.tag == Der.tagInteger &&
        parts.length >= 3 &&
        parts[1].tag == Der.tagSequence &&
        parts[2].tag == Der.tagOctetString) {
      // PKCS#8 PrivateKeyInfo.
      final version = Der.readInteger(parts[0].value).toInt();
      if (version != 0 && version != 1) {
        throw FormatException(
          'Неподдерживаемая версия PrivateKeyInfo: $version.',
        );
      }
      final algParts = parts[1].children();
      if (algParts.isEmpty || algParts[0].tag != Der.tagObjectIdentifier) {
        throw const FormatException('Повреждён алгоритм в PrivateKeyInfo.');
      }
      final algOid = Der.readOid(algParts[0].value);
      if (algOid != _rsaEncryptionOid && algOid != _rsaPssOid) {
        throw PadesSignException(
          'Поддерживаются только ключи RSA (алгоритм ключа: OID $algOid).',
        );
      }
      final inner = parts[2].octetStringValue();
      final innerRoot = Der.parse(inner);
      return _parseRsaPrivateKeyDer(innerRoot);
    }
    return _parseRsaPrivateKeyDer(root);
  }

  static pc.RSAPrivateKey _parseRsaPrivateKeyDer(DerElement root) {
    if (root.tag != Der.tagSequence) {
      throw const FormatException('RSAPrivateKey должен быть SEQUENCE.');
    }
    final parts = root.children();
    if (parts.length < 9) {
      throw const FormatException(
        'RSAPrivateKey повреждён: ожидается не менее 9 целых полей.',
      );
    }
    for (final part in parts.take(9)) {
      if (part.tag != Der.tagInteger) {
        throw const FormatException('RSAPrivateKey: ожидались INTEGER-поля.');
      }
    }
    final version = Der.readInteger(parts[0].value).toInt();
    if (version != 0 && version != 1) {
      throw FormatException('Неподдерживаемая версия RSAPrivateKey: $version.');
    }
    final n = Der.readInteger(parts[1].value);
    final d = Der.readInteger(parts[3].value);
    final p = Der.readInteger(parts[4].value);
    final q = Der.readInteger(parts[5].value);
    if (n <= BigInt.zero || d <= BigInt.zero) {
      throw const FormatException('Некорректные параметры RSA-ключа.');
    }
    return pc.RSAPrivateKey(n, d, p, q);
  }

  static pc.RSAPrivateKey _decryptLegacyEncryptedRsaKey(
    Uint8List encryptedDer,
    String dekInfo,
    String? password,
  ) {
    if (password == null || password.isEmpty) {
      throw const PadesSignException(
        'Закрытый ключ зашифрован: укажите пароль (keyPassword).',
      );
    }
    final comma = dekInfo.indexOf(',');
    if (comma <= 0) {
      throw const FormatException('Некорректный заголовок DEK-Info.');
    }
    final cipherName = dekInfo.substring(0, comma).trim().toUpperCase();
    final iv = Der.fromHex(dekInfo.substring(comma + 1).trim());
    final int keyLength;
    final pc.BlockCipher engine;
    switch (cipherName) {
      case 'AES-128-CBC':
        keyLength = 16;
        engine = pc.AESEngine();
      case 'AES-192-CBC':
        keyLength = 24;
        engine = pc.AESEngine();
      case 'AES-256-CBC':
        keyLength = 32;
        engine = pc.AESEngine();
      case 'DES-EDE3-CBC':
        keyLength = 24;
        engine = pc.DESedeEngine();
      default:
        throw PadesSignException(
          'Неподдерживаемый шифр закрытого ключа в PEM: $cipherName.',
        );
    }
    if (iv.length != 8 && iv.length != 16) {
      throw const FormatException('Некорректный IV в заголовке DEK-Info.');
    }
    final salt = iv.sublist(0, 8);
    final key = _evpBytesToKey(
      password: password,
      salt: salt,
      keyLength: keyLength,
    );
    try {
      final padded = _decryptCbc(engine, key, iv, encryptedDer);
      final plain = _removePkcs7Padding(padded, engine.blockSize);
      return _parsePrivateKeyBytes(plain);
    } on PadesSignException {
      rethrow;
    } on FormatException catch (error) {
      throw PadesSignException(
        'Не удалось расшифровать закрытый ключ: неверный пароль или '
        'повреждённый файл (${error.message}).',
        cause: error,
      );
    }
  }

  static Uint8List _evpBytesToKey({
    required String password,
    required Uint8List salt,
    required int keyLength,
  }) {
    final passwordBytes = utf8.encode(password);
    final material = <int>[];
    var previous = <int>[];
    while (material.length < keyLength) {
      final input = <int>[...previous, ...passwordBytes, ...salt];
      previous = crypto.md5.convert(input).bytes;
      material.addAll(previous);
    }
    return Uint8List.fromList(material.sublist(0, keyLength));
  }

  /* ------------------------------------------------------------ PKCS#12 */

  static ({List<Uint8List> certificates, List<pc.RSAPrivateKey> keys})
  _parsePkcs12(Uint8List bytes, String? password) {
    final root = Der.parse(bytes);
    if (root.tag != Der.tagSequence) {
      throw const FormatException('PFX должен быть SEQUENCE.');
    }
    final parts = root.children();
    if (parts.length < 2) {
      throw const FormatException('PFX содержит менее двух полей.');
    }
    if (parts[0].tag != Der.tagInteger ||
        Der.readInteger(parts[0].value) != BigInt.from(3)) {
      throw const FormatException('Ожидается PFX версии 3.');
    }
    final authSafe = parts[1];
    if (authSafe.tag != Der.tagSequence) {
      throw const FormatException('authSafe должен быть ContentInfo.');
    }
    final authParts = authSafe.children();
    if (authParts.length < 2 || authParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException('Повреждён ContentInfo authSafe.');
    }
    final authOid = Der.readOid(authParts[0].value);
    if (authOid != _dataOid) {
      throw FormatException('authSafe PFX должен иметь тип data ($authOid).');
    }
    final wrapper = parts[1].children()[1];
    if (wrapper.tag != 0xA0) {
      throw const FormatException('authSafe: ожидался контейнер [0].');
    }
    final inner = Der.parse(wrapper.value);
    final authSafeBytes = inner.octetStringValue();

    final passwordCandidates = _pkcs12PasswordCandidates(password);
    final utf8Password = Uint8List.fromList(utf8.encode(password ?? ''));
    if (parts.length >= 3) {
      _verifyPkcs12Mac(parts[2], authSafeBytes, password, passwordCandidates);
    }

    final certificates = <Uint8List>[];
    final keys = <pc.RSAPrivateKey>[];
    final authenticated = Der.parse(authSafeBytes);
    if (authenticated.tag != Der.tagSequence) {
      throw const FormatException('AuthenticatedSafe должен быть SEQUENCE.');
    }
    for (final contentInfo in authenticated.children()) {
      if (contentInfo.tag != Der.tagSequence) {
        throw const FormatException('Элемент AuthenticatedSafe повреждён.');
      }
      final ciParts = contentInfo.children();
      if (ciParts.length < 2 || ciParts[0].tag != Der.tagObjectIdentifier) {
        throw const FormatException('Повреждён ContentInfo AuthenticatedSafe.');
      }
      final oid = Der.readOid(ciParts[0].value);
      if (oid == _dataOid) {
        final dataWrapper = ciParts[1];
        if (dataWrapper.tag != 0xA0) {
          throw const FormatException('ContentInfo data: ожидался [0].');
        }
        final octets = Der.parse(dataWrapper.value).octetStringValue();
        final safeContents = Der.parse(octets);
        _parseSafeContents(
          safeContents,
          certificates,
          keys,
          passwordCandidates,
          utf8Password,
          password,
          depth: 1,
        );
      } else if (oid == _encryptedDataOid) {
        final dataWrapper = ciParts[1];
        if (dataWrapper.tag != 0xA0) {
          throw const FormatException(
            'ContentInfo encryptedData: ожидался [0].',
          );
        }
        final encryptedData = Der.parse(dataWrapper.value);
        if (encryptedData.tag != Der.tagSequence) {
          throw const FormatException('EncryptedData должен быть SEQUENCE.');
        }
        final edParts = encryptedData.children();
        if (edParts.length < 2 || edParts[1].tag != Der.tagSequence) {
          throw const FormatException('Повреждён EncryptedData.');
        }
        final eci = edParts[1].children();
        if (eci.length < 3 ||
            eci[1].tag != Der.tagSequence ||
            (eci[2].tag & 0x1F) != 0) {
          throw const FormatException('Повреждён EncryptedContentInfo.');
        }
        final algorithm = eci[1];
        final ciphertext = _encryptedContentBytes(eci[2]);
        final decrypted = _decryptPbeData(
          algorithm,
          ciphertext,
          passwordCandidates,
          utf8Password,
          'Не удалось расшифровать содержимое PKCS#12: неверный пароль или '
          'повреждённый файл.',
        );
        final safeContents = Der.parse(decrypted);
        _parseSafeContents(
          safeContents,
          certificates,
          keys,
          passwordCandidates,
          utf8Password,
          password,
          depth: 1,
        );
      } else {
        throw FormatException(
          'Неподдерживаемый тип ContentInfo в PKCS#12: OID $oid.',
        );
      }
    }
    return (certificates: certificates, keys: keys);
  }

  static Uint8List _encryptedContentBytes(DerElement element) {
    if (element.tag == 0x80) {
      return Uint8List.fromList(element.value);
    }
    if (element.tag == 0xA0) {
      final builder = BytesBuilder(copy: false);
      for (final child in element.children()) {
        builder.add(child.octetStringValue());
      }
      return builder.takeBytes();
    }
    throw const FormatException('Некорректный тег зашифрованного содержимого.');
  }

  static void _verifyPkcs12Mac(
    DerElement macDataElement,
    Uint8List authSafeBytes,
    String? password,
    List<Uint8List> passwordCandidates,
  ) {
    if (macDataElement.tag != Der.tagSequence) {
      throw const FormatException('MacData должен быть SEQUENCE.');
    }
    final parts = macDataElement.children();
    if (parts.length < 2 ||
        parts[0].tag != Der.tagSequence ||
        parts[1].tag != Der.tagOctetString) {
      throw const FormatException('Повреждён MacData.');
    }
    final digestInfo = parts[0].children();
    if (digestInfo.length < 2 ||
        digestInfo[0].tag != Der.tagSequence ||
        digestInfo[1].tag != Der.tagOctetString) {
      throw const FormatException('Повреждён DigestInfo в MacData.');
    }
    final algParts = digestInfo[0].children();
    if (algParts.isEmpty || algParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException('Повреждён алгоритм MAC в MacData.');
    }
    final digestOid = Der.readOid(algParts[0].value);
    final digestSpec = _digestByOid(digestOid);
    if (digestSpec == null) {
      throw PadesSignException(
        'Неподдерживаемый алгоритм MAC PKCS#12: OID $digestOid.',
      );
    }
    final expected = digestInfo[1].octetStringValue();
    final salt = parts[1].octetStringValue();
    var iterations = 1;
    if (parts.length >= 3 && parts[2].tag == Der.tagInteger) {
      iterations = Der.readInteger(parts[2].value).toInt();
    }
    if (iterations <= 0 || iterations > 10000000) {
      throw FormatException('Недопустимое число итераций MAC: $iterations.');
    }
    for (final candidate in passwordCandidates) {
      final generator = pc.PKCS12ParametersGenerator(pc.Digest(digestSpec.name))
        ..init(candidate, salt, iterations);
      final key = generator.generateDerivedMacParameters(digestSpec.sizeBytes);
      final hmac = pc.Mac('${digestSpec.name}/HMAC')
        ..init(pc.KeyParameter(key.key));
      final actual = hmac.process(Uint8List.fromList(authSafeBytes));
      if (_constantTimeEquals(actual, expected)) return;
    }
    throw const PadesSignException(
      'Неверный пароль PKCS#12 (проверка целостности MAC не пройдена).',
    );
  }

  static void _parseSafeContents(
    DerElement safeContents,
    List<Uint8List> certificates,
    List<pc.RSAPrivateKey> keys,
    List<Uint8List> passwordCandidates,
    Uint8List utf8Password,
    String? password, {
    required int depth,
  }) {
    if (depth > 4) {
      throw const FormatException('Слишком глубокая вложенность SafeContents.');
    }
    if (safeContents.tag != Der.tagSequence) {
      throw const FormatException('SafeContents должен быть SEQUENCE.');
    }
    final bags = safeContents.children();
    if (bags.length > 10000) {
      throw const FormatException('Слишком много SafeBag в PKCS#12.');
    }
    const certBagOid = '1.2.840.113549.1.12.10.1.3';
    const keyBagOid = '1.2.840.113549.1.12.10.1.1';
    const shroudedKeyBagOid = '1.2.840.113549.1.12.10.1.2';
    const safeContentsBagOid = '1.2.840.113549.1.12.10.1.6';
    const x509CertificateOid = '1.2.840.113549.1.9.22.1';
    for (final bag in bags) {
      if (bag.tag != Der.tagSequence) {
        throw const FormatException('SafeBag должен быть SEQUENCE.');
      }
      final bagParts = bag.children();
      if (bagParts.length < 2 ||
          bagParts[0].tag != Der.tagObjectIdentifier ||
          bagParts[1].tag != 0xA0) {
        throw const FormatException('Повреждён SafeBag.');
      }
      final bagId = Der.readOid(bagParts[0].value);
      final bagValue = Der.parse(bagParts[1].value);
      switch (bagId) {
        case certBagOid:
          if (bagValue.tag != Der.tagSequence) {
            throw const FormatException('CertBag должен быть SEQUENCE.');
          }
          final certParts = bagValue.children();
          if (certParts.length < 2 ||
              certParts[0].tag != Der.tagObjectIdentifier ||
              certParts[1].tag != 0xA0) {
            throw const FormatException('Повреждён CertBag.');
          }
          final certType = Der.readOid(certParts[0].value);
          if (certType != x509CertificateOid) {
            throw FormatException(
              'Неподдерживаемый тип сертификата в PKCS#12: OID $certType.',
            );
          }
          final certOctets = Der.parse(certParts[1].value).octetStringValue();
          final certRoot = Der.parse(certOctets);
          certificates.add(Uint8List.fromList(certRoot.bytes));
          break;
        case keyBagOid:
          keys.add(_parsePrivateKeyBytes(Uint8List.fromList(bagValue.bytes)));
          break;
        case shroudedKeyBagOid:
          if (bagValue.tag != Der.tagSequence) {
            throw const FormatException(
              'EncryptedPrivateKeyInfo должен быть SEQUENCE.',
            );
          }
          final shrouded = _parseEncryptedPrivateKeyInfo(bagValue);
          final decrypted = _decryptEncryptedPrivateKeyInfoCandidates(
            shrouded.algorithm,
            shrouded.encryptedData,
            passwordCandidates,
            utf8Password,
            password,
          );
          keys.add(_parsePrivateKeyBytes(decrypted));
          break;
        case safeContentsBagOid:
          _parseSafeContents(
            bagValue,
            certificates,
            keys,
            passwordCandidates,
            utf8Password,
            password,
            depth: depth + 1,
          );
          break;
        default:
          // CRL/secret bags для подписи не используются — пропускаем.
          break;
      }
    }
  }

  static Uint8List _decryptEncryptedPrivateKeyInfoCandidates(
    DerElement algorithm,
    Uint8List encryptedData,
    List<Uint8List> passwordCandidates,
    Uint8List utf8Password,
    String? password,
  ) {
    final algParts = algorithm.children();
    if (algParts.isEmpty || algParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException('Повреждён AlgorithmIdentifier ключа.');
    }
    final oid = Der.readOid(algParts[0].value);
    final parameters = algParts.length > 1 ? algParts[1] : null;
    if (oid == _pbes2Oid) {
      return _decryptPbes2(
        parameters,
        encryptedData,
        utf8Password,
        'Не удалось расшифровать закрытый ключ PKCS#12: неверный пароль или '
        'повреждённый файл.',
      );
    }
    if (oid.startsWith(_pkcs12PbePrefix)) {
      return _tryPasswords(
        passwordCandidates,
        (candidate) =>
            _tryDecryptPkcs12Pbe(oid, parameters, encryptedData, candidate),
        password == null || password.isEmpty
            ? 'Закрытый ключ PKCS#12 зашифрован: укажите пароль.'
            : 'Не удалось расшифровать закрытый ключ PKCS#12: неверный пароль '
                  'или повреждённый файл.',
      );
    }
    throw PadesSignException(
      'Неподдерживаемый алгоритм шифрования ключа PKCS#12: OID $oid.',
    );
  }

  static Uint8List _decryptPbeData(
    DerElement algorithm,
    Uint8List ciphertext,
    List<Uint8List> passwordCandidates,
    Uint8List utf8Password,
    String failureMessage,
  ) {
    final algParts = algorithm.children();
    if (algParts.isEmpty || algParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException('Повреждён AlgorithmIdentifier шифрования.');
    }
    final oid = Der.readOid(algParts[0].value);
    final parameters = algParts.length > 1 ? algParts[1] : null;
    if (oid == _pbes2Oid) {
      return _decryptPbes2(
        parameters,
        ciphertext,
        utf8Password,
        failureMessage,
      );
    }
    if (oid.startsWith(_pkcs12PbePrefix)) {
      return _tryPasswords(
        passwordCandidates,
        (candidate) =>
            _tryDecryptPkcs12Pbe(oid, parameters, ciphertext, candidate),
        failureMessage,
      );
    }
    throw PadesSignException(
      'Неподдерживаемый алгоритм шифрования PKCS#12: OID $oid.',
    );
  }

  static Uint8List _tryPasswords(
    List<Uint8List> candidates,
    Uint8List? Function(Uint8List candidate) attempt,
    String failureMessage,
  ) {
    Object? lastError;
    for (final candidate in candidates) {
      try {
        final result = attempt(candidate);
        if (result != null) return result;
      } on Object catch (error) {
        lastError = error;
      }
    }
    throw PadesSignException(failureMessage, cause: lastError);
  }

  static Uint8List? _tryDecryptPkcs12Pbe(
    String oid,
    DerElement? parameters,
    Uint8List ciphertext,
    Uint8List passwordBytes,
  ) {
    if (parameters == null) {
      throw const FormatException('Отсутствуют параметры PKCS#12 PBE.');
    }
    final params = parameters.children();
    if (params.length < 2 ||
        params[0].tag != Der.tagOctetString ||
        params[1].tag != Der.tagInteger) {
      throw const FormatException('Повреждены параметры PKCS#12 PBE.');
    }
    final salt = params[0].octetStringValue();
    final iterations = Der.readInteger(params[1].value).toInt();
    if (iterations <= 0 || iterations > 10000000) {
      throw FormatException('Недопустимое число итераций PBE: $iterations.');
    }
    final generator = pc.PKCS12ParametersGenerator(pc.Digest('SHA-1'))
      ..init(passwordBytes, salt, iterations);
    final suffix = oid.substring(_pkcs12PbePrefix.length);
    switch (suffix) {
      case '1':
        final key = generator.generateDerivedParameters(16).key;
        return _decryptRc4(key, ciphertext);
      case '2':
        final key = generator.generateDerivedParameters(5).key;
        return _decryptRc4(key, ciphertext);
      case '3':
        final derived = generator.generateDerivedParametersWithIV(24, 8);
        final padded = _decryptCbc(
          pc.DESedeEngine(),
          _derivedKey(derived),
          derived.iv,
          ciphertext,
        );
        return _removePkcs7Padding(padded, 8);
      case '4':
        final derived = generator.generateDerivedParametersWithIV(16, 8);
        final key16 = _derivedKey(derived);
        final key24 = Uint8List.fromList(<int>[
          ...key16,
          ...key16.sublist(0, 8),
        ]);
        final padded = _decryptCbc(
          pc.DESedeEngine(),
          key24,
          derived.iv,
          ciphertext,
        );
        return _removePkcs7Padding(padded, 8);
      case '5':
        final derived = generator.generateDerivedParametersWithIV(16, 8);
        return _decryptRc2Cbc(
          _derivedKey(derived),
          128,
          derived.iv,
          ciphertext,
        );
      case '6':
        final derived = generator.generateDerivedParametersWithIV(5, 8);
        return _decryptRc2Cbc(_derivedKey(derived), 40, derived.iv, ciphertext);
      default:
        throw PadesSignException(
          'Неподдерживаемый алгоритм PKCS#12 PBE: OID $oid.',
        );
    }
  }

  static Uint8List _decryptPbes2(
    DerElement? parameters,
    Uint8List ciphertext,
    Uint8List passwordBytes,
    String failureMessage,
  ) {
    try {
      if (parameters == null || parameters.tag != Der.tagSequence) {
        throw const FormatException('В PBES2 отсутствуют параметры.');
      }
      final params = parameters.children();
      if (params.length < 2 ||
          params[0].tag != Der.tagSequence ||
          params[1].tag != Der.tagSequence) {
        throw const FormatException('Повреждены параметры PBES2.');
      }
      final kdfParts = params[0].children();
      if (kdfParts.length < 2 ||
          kdfParts[0].tag != Der.tagObjectIdentifier ||
          kdfParts[1].tag != Der.tagSequence) {
        throw const FormatException('Повреждён KDF в PBES2.');
      }
      final kdfOid = Der.readOid(kdfParts[0].value);
      if (kdfOid != _pbkdf2Oid) {
        throw FormatException('Неподдерживаемый KDF в PBES2: OID $kdfOid.');
      }
      final pbkdfParams = kdfParts[1].children();
      if (pbkdfParams.length < 2 ||
          pbkdfParams[0].tag != Der.tagOctetString ||
          pbkdfParams[1].tag != Der.tagInteger) {
        throw const FormatException('Повреждены параметры PBKDF2.');
      }
      final salt = pbkdfParams[0].octetStringValue();
      final iterations = Der.readInteger(pbkdfParams[1].value).toInt();
      if (iterations <= 0 || iterations > 10000000) {
        throw FormatException(
          'Недопустимое число итераций PBKDF2: $iterations.',
        );
      }
      var prfOid = '1.2.840.113549.2.7';
      int? keyLengthParam;
      for (var i = 2; i < pbkdfParams.length; i++) {
        final field = pbkdfParams[i];
        if (field.tag == Der.tagInteger) {
          keyLengthParam = Der.readInteger(field.value).toInt();
        } else if (field.tag == Der.tagSequence) {
          final prfParts = field.children();
          if (prfParts.isNotEmpty &&
              prfParts.first.tag == Der.tagObjectIdentifier) {
            prfOid = Der.readOid(prfParts.first.value);
          }
        }
      }
      final prf = _pbkdf2PrfName(prfOid);
      if (prf == null) {
        throw FormatException('Неподдерживаемый PRF PBKDF2: OID $prfOid.');
      }
      final encParts = params[1].children();
      if (encParts.isEmpty || encParts[0].tag != Der.tagObjectIdentifier) {
        throw const FormatException('Повреждена схема шифрования PBES2.');
      }
      final encOid = Der.readOid(encParts[0].value);
      final scheme = _pbes2Scheme(encOid);
      if (scheme == null) {
        throw FormatException(
          'Неподдерживаемая схема шифрования PBES2: OID $encOid.',
        );
      }
      final encParams = encParts.length > 1 ? encParts[1] : null;
      final keyLength = keyLengthParam ?? scheme.keyLength;
      if (keyLength != scheme.keyLength) {
        throw FormatException(
          'Длина ключа PBES2 ($keyLength) не соответствует схеме.',
        );
      }
      final iv = _extractPbes2Iv(encParams, scheme);
      final hmac = pc.HMac.withDigest(pc.Digest(prf));
      final derivator = pc.PBKDF2KeyDerivator(hmac)
        ..init(pc.Pbkdf2Parameters(salt, iterations, scheme.keyLength));
      final key = derivator.process(passwordBytes);
      final Uint8List padded;
      if (scheme.kind == _SymmetricSchemeKind.rc2) {
        final cbc = pc.CBCBlockCipher(pc.RC2Engine())
          ..init(
            false,
            pc.ParametersWithIV(
              pc.RC2Parameters(key, bits: scheme.effectiveKeyBits),
              iv,
            ),
          );
        padded = _cbcDecryptBlocks(cbc, ciphertext);
      } else {
        final engine = scheme.kind == _SymmetricSchemeKind.desEde3
            ? pc.DESedeEngine()
            : pc.AESEngine();
        padded = _decryptCbc(engine, key, iv, ciphertext);
      }
      return _removePkcs7Padding(padded, scheme.blockSize);
    } on PadesSignException {
      rethrow;
    } on Object catch (error) {
      throw PadesSignException(failureMessage, cause: error);
    }
  }

  static _SymmetricScheme? _pbes2Scheme(String oid) {
    switch (oid) {
      case '2.16.840.1.101.3.4.1.2':
        return const _SymmetricScheme(
          kind: _SymmetricSchemeKind.aes,
          keyLength: 16,
          blockSize: 16,
        );
      case '2.16.840.1.101.3.4.1.22':
        return const _SymmetricScheme(
          kind: _SymmetricSchemeKind.aes,
          keyLength: 24,
          blockSize: 16,
        );
      case '2.16.840.1.101.3.4.1.42':
        return const _SymmetricScheme(
          kind: _SymmetricSchemeKind.aes,
          keyLength: 32,
          blockSize: 16,
        );
      case '1.2.840.113549.3.7':
        return const _SymmetricScheme(
          kind: _SymmetricSchemeKind.desEde3,
          keyLength: 24,
          blockSize: 8,
        );
      case '1.2.840.113549.3.2':
        return const _SymmetricScheme(
          kind: _SymmetricSchemeKind.rc2,
          keyLength: 8,
          blockSize: 8,
          effectiveKeyBits: 64,
        );
      default:
        return null;
    }
  }

  static Uint8List _extractPbes2Iv(
    DerElement? params,
    _SymmetricScheme scheme,
  ) {
    if (params == null) {
      throw const FormatException('В PBES2 отсутствует IV.');
    }
    Uint8List iv;
    if (params.tag == Der.tagOctetString) {
      iv = params.octetStringValue();
    } else if (params.tag == Der.tagSequence &&
        scheme.kind == _SymmetricSchemeKind.rc2) {
      final parts = params.children();
      if (parts.isEmpty || parts.last.tag != Der.tagOctetString) {
        throw const FormatException('Повреждены параметры RC2-CBC.');
      }
      iv = parts.last.octetStringValue();
    } else {
      throw const FormatException('Некорректные параметры схемы шифрования.');
    }
    if (iv.length != scheme.blockSize) {
      throw FormatException(
        'Некорректная длина IV: ${iv.length} (ожидалось ${scheme.blockSize}).',
      );
    }
    return Uint8List.fromList(iv);
  }

  static String? _pbkdf2PrfName(String oid) {
    switch (oid) {
      case '1.2.840.113549.2.7':
        return 'SHA-1';
      case '1.2.840.113549.2.8':
        return 'SHA-224';
      case '1.2.840.113549.2.9':
        return 'SHA-256';
      case '1.2.840.113549.2.10':
        return 'SHA-384';
      case '1.2.840.113549.2.11':
        return 'SHA-512';
      default:
        return null;
    }
  }

  static ({String name, int sizeBytes})? _digestByOid(String oid) {
    switch (oid) {
      case '1.3.14.3.2.26':
        return (name: 'SHA-1', sizeBytes: 20);
      case '2.16.840.1.101.3.4.2.4':
        return (name: 'SHA-224', sizeBytes: 28);
      case '2.16.840.1.101.3.4.2.1':
        return (name: 'SHA-256', sizeBytes: 32);
      case '2.16.840.1.101.3.4.2.2':
        return (name: 'SHA-384', sizeBytes: 48);
      case '2.16.840.1.101.3.4.2.3':
        return (name: 'SHA-512', sizeBytes: 64);
      default:
        return null;
    }
  }

  static List<Uint8List> _pkcs12PasswordCandidates(String? password) {
    if (password == null || password.isEmpty) {
      return <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(<int>[0, 0]),
      ];
    }
    final units = password.codeUnits;
    final bytes = Uint8List((units.length + 1) * 2);
    for (var i = 0; i < units.length; i++) {
      bytes[i * 2] = (units[i] >> 8) & 0xFF;
      bytes[i * 2 + 1] = units[i] & 0xFF;
    }
    return <Uint8List>[bytes];
  }

  static Uint8List _derivedKey(pc.ParametersWithIV derived) {
    final parameters = derived.parameters;
    if (parameters is! pc.KeyParameter) {
      throw const FormatException('KDF не вернул ключ.');
    }
    return parameters.key;
  }

  static Uint8List _decryptRc4(Uint8List key, Uint8List ciphertext) {
    final engine = pc.RC4Engine()..init(false, pc.KeyParameter(key));
    return engine.process(ciphertext);
  }

  static Uint8List _decryptRc2Cbc(
    Uint8List key,
    int effectiveKeyBits,
    Uint8List iv,
    Uint8List ciphertext,
  ) {
    final cbc = pc.CBCBlockCipher(pc.RC2Engine())
      ..init(
        false,
        pc.ParametersWithIV(pc.RC2Parameters(key, bits: effectiveKeyBits), iv),
      );
    final padded = _cbcDecryptBlocks(cbc, ciphertext);
    return _removePkcs7Padding(padded, 8);
  }

  static Uint8List _decryptCbc(
    pc.BlockCipher engine,
    Uint8List key,
    Uint8List iv,
    Uint8List ciphertext,
  ) {
    final cbc = pc.CBCBlockCipher(engine)
      ..init(false, pc.ParametersWithIV(pc.KeyParameter(key), iv));
    return _cbcDecryptBlocks(cbc, ciphertext);
  }

  static Uint8List _cbcDecryptBlocks(
    pc.CBCBlockCipher cipher,
    Uint8List ciphertext,
  ) {
    final blockSize = cipher.blockSize;
    if (ciphertext.isEmpty || ciphertext.length % blockSize != 0) {
      throw const FormatException('Длина шифротекста не кратна размеру блока.');
    }
    final output = Uint8List(ciphertext.length);
    for (var offset = 0; offset < ciphertext.length; offset += blockSize) {
      cipher.processBlock(ciphertext, offset, output, offset);
    }
    return output;
  }

  static Uint8List _removePkcs7Padding(Uint8List data, int blockSize) {
    if (data.isEmpty) {
      throw const FormatException('Пустые расшифрованные данные.');
    }
    final pad = data.last;
    if (pad < 1 || pad > blockSize || pad > data.length) {
      throw const FormatException('Некорректное дополнение PKCS#7.');
    }
    for (var i = data.length - pad; i < data.length; i++) {
      if (data[i] != pad) {
        throw const FormatException('Некорректное дополнение PKCS#7.');
      }
    }
    return Uint8List.sublistView(data, 0, data.length - pad);
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /* ------------------------------------------------- сертификат и ключ */

  static ({Uint8List certDer, pc.RSAPrivateKey key, List<Uint8List> extras})
  _selectIdentity(List<Uint8List> certDers, List<pc.RSAPrivateKey> keys) {
    if (keys.isEmpty) {
      throw const PadesSignException('Не найден закрытый ключ RSA.');
    }
    if (certDers.isEmpty) {
      throw const PadesSignException('Не найден сертификат X.509.');
    }
    for (final key in keys) {
      for (var i = 0; i < certDers.length; i++) {
        ({BigInt modulus, BigInt exponent}) publicKey;
        try {
          publicKey = _rsaPublicKeyFromCert(certDers[i]);
        } on FormatException {
          continue;
        }
        if (publicKey.modulus == key.modulus) {
          final extras = <Uint8List>[
            for (var j = 0; j < certDers.length; j++)
              if (j != i) certDers[j],
          ];
          return (certDer: certDers[i], key: key, extras: extras);
        }
      }
    }
    throw const PadesSignException(
      'Закрытый ключ не соответствует ни одному сертификату из файла.',
    );
  }

  static PadesSigningIdentity _buildIdentity(
    Uint8List certDer,
    pc.RSAPrivateKey key,
    List<Uint8List> extras,
    DateTime now,
  ) {
    final CmsCertificate certificate;
    try {
      certificate = CmsInspector.parseCertificate(certDer);
    } on FormatException catch (error) {
      throw PadesSignException(
        'Некорректный сертификат X.509: ${error.message}',
        cause: error,
      );
    }
    final publicKey = _rsaPublicKeyFromCert(certDer);
    if (publicKey.modulus != key.modulus) {
      throw const PadesSignException(
        'Закрытый ключ не соответствует сертификату.',
      );
    }
    final moment = now.toUtc();
    final notBefore = certificate.notBefore;
    final notAfter = certificate.notAfter;
    final expired = notAfter != null && moment.isAfter(notAfter.toUtc());
    final notYetValid = notBefore != null && moment.isBefore(notBefore.toUtc());
    return PadesSigningIdentity(
      certificateDer: Uint8List.fromList(certDer),
      certificate: certificate,
      privateKey: key,
      expired: expired,
      notYetValid: notYetValid,
      extraCertificates: List<Uint8List>.unmodifiable(
        extras.map(Uint8List.fromList),
      ),
    );
  }

  static ({BigInt modulus, BigInt exponent}) _rsaPublicKeyFromCert(
    Uint8List certDer,
  ) {
    final root = Der.parse(certDer);
    if (root.tag != Der.tagSequence) {
      throw const FormatException('Сертификат должен быть SEQUENCE.');
    }
    final certParts = root.children();
    if (certParts.length < 3 || certParts[0].tag != Der.tagSequence) {
      throw const FormatException('Повреждён сертификат X.509.');
    }
    final tbs = certParts[0].children();
    var index = 0;
    if (tbs.isNotEmpty && tbs[0].tag == 0xA0) index = 1;
    // serial, signature, issuer, validity, subject, subjectPublicKeyInfo
    if (tbs.length < index + 6) {
      throw const FormatException('В tbsCertificate недостаточно полей.');
    }
    final spki = tbs[index + 5];
    if (spki.tag != Der.tagSequence) {
      throw const FormatException('Повреждён subjectPublicKeyInfo.');
    }
    final spkiParts = spki.children();
    if (spkiParts.length < 2 ||
        spkiParts[0].tag != Der.tagSequence ||
        spkiParts[1].tag != Der.tagBitString) {
      throw const FormatException('Повреждён subjectPublicKeyInfo.');
    }
    final algParts = spkiParts[0].children();
    if (algParts.isEmpty || algParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException('Повреждён AlgorithmIdentifier ключа.');
    }
    final algOid = Der.readOid(algParts[0].value);
    if (algOid != _rsaEncryptionOid && algOid != _rsaPssOid) {
      throw FormatException('Сертификат содержит не RSA-ключ (OID $algOid).');
    }
    final bitString = spkiParts[1].value;
    if (bitString.length < 2 || bitString[0] != 0) {
      throw const FormatException('Повреждён открытый ключ в сертификате.');
    }
    final rsaKey = Der.parse(Uint8List.sublistView(spkiParts[1].value, 1));
    if (rsaKey.tag != Der.tagSequence) {
      throw const FormatException('RSAPublicKey должен быть SEQUENCE.');
    }
    final keyParts = rsaKey.children();
    if (keyParts.length < 2 ||
        keyParts[0].tag != Der.tagInteger ||
        keyParts[1].tag != Der.tagInteger) {
      throw const FormatException('Повреждён RSAPublicKey.');
    }
    return (
      modulus: Der.readInteger(keyParts[0].value),
      exponent: Der.readInteger(keyParts[1].value),
    );
  }
}

class _PemBlock {
  const _PemBlock({
    required this.label,
    required this.headers,
    required this.der,
  });

  final String label;
  final Map<String, String> headers;
  final Uint8List der;
}

enum _SymmetricSchemeKind { aes, desEde3, rc2 }

class _SymmetricScheme {
  const _SymmetricScheme({
    required this.kind,
    required this.keyLength,
    required this.blockSize,
    this.effectiveKeyBits,
  });

  final _SymmetricSchemeKind kind;
  final int keyLength;
  final int blockSize;
  final int? effectiveKeyBits;
}

/* ------------------------------------------------------ подпись PAdES */

/// PAdES-подписант PDF (detached CMS SignedData, SHA-256, RSA PKCS#1 v1.5).
///
/// Добавляет инкрементальное обновление PDF: словарь `/Sig` с `/ByteRange`
/// и `/Contents`, поле подписи `/Widget` (`/FT /Sig`), обновлённый `/AcroForm`
/// (`/SigFlags 3`) и новый каталог. Работает с уже подписанными PDF: сохраняет
/// существующие поля и ссылку `/Prev`, не меняя прежние байты документа.
abstract final class PadesSigner {
  static const String subFilter = 'adobe.pkcs7.detached';
  static const String digestOid = '2.16.840.1.101.3.4.2.1';
  static const String rsaEncryptionOid = '1.2.840.113549.1.1.1';
  static const String dataOid = '1.2.840.113549.1.7.1';
  static const String signedDataOid = '1.2.840.113549.1.7.2';
  static const String contentTypeAttrOid = '1.2.840.113549.1.9.3';
  static const String messageDigestAttrOid = '1.2.840.113549.1.9.4';
  static const String signingTimeAttrOid = '1.2.840.113549.1.9.5';
  static const String signatureTimestampAttrOid = '1.2.840.113549.1.9.16.2.14';
  static const String algorithmName = 'sha256WithRSAEncryption';

  /// Проверяет имя поля подписи (латиница/кириллица, цифры, `_`, `-`).
  static String validateFieldName(String raw) {
    final value = raw.trim();
    if (value.isEmpty) {
      throw const PadesSignException('Имя поля подписи не может быть пустым.');
    }
    if (value.length > 64) {
      throw const PadesSignException('Имя поля подписи длиннее 64 символов.');
    }
    if (!RegExp(r'^[A-Za-zА-Яа-яЁё0-9_-]+$').hasMatch(value)) {
      throw PadesSignException(
        'Некорректное имя поля подписи «$value»: допустимы буквы, цифры, «_» '
        'и «-».',
      );
    }
    return value;
  }

  /// Подписывает PDF-байты [pdfBytes] и возвращает обновлённый файл и CMS.
  ///
  /// Если задан [PadesSignOptions.timestampUrl], после вычисления подписи
  /// выполняется запрос RFC 3161 (только в этом случае используется сеть).
  /// [timestampClient] позволяет подставить транспорт в тестах.
  static Future<PadesSignResult> sign({
    required Uint8List pdfBytes,
    required PadesSigningIdentity identity,
    PadesSignOptions options = const PadesSignOptions(),
    TimestampClient? timestampClient,
  }) async {
    if (pdfBytes.isEmpty) {
      throw const PadesSignException('PDF-файл пуст.');
    }
    final signingTime = (options.signingTime ?? DateTime.now()).toUtc();
    final reason = _sanitizeOptionText(options.reason, 'reason');
    final location = _sanitizeOptionText(options.location, 'location');
    final contactInfo = _sanitizeOptionText(options.contactInfo, 'contactInfo');
    final timestampUrl = options.timestampUrl?.trim();
    Uri? timestampUri;
    if (timestampUrl != null && timestampUrl.isNotEmpty) {
      timestampUri = Uri.tryParse(timestampUrl);
      if (timestampUri == null ||
          (timestampUri.scheme.toLowerCase() != 'http' &&
              timestampUri.scheme.toLowerCase() != 'https') ||
          timestampUri.host.isEmpty) {
        throw PadesSignException(
          'Некорректный адрес службы меток времени: $timestampUrl '
          '(ожидается http:// или https://).',
        );
      }
    }
    final originalText = latin1.decode(pdfBytes, allowInvalid: true);
    final headerIndex = originalText.indexOf('%PDF-');
    if (headerIndex < 0 || headerIndex > 1024) {
      throw const PadesSignException(
        'Файл не является PDF (не найден заголовок %PDF-).',
      );
    }
    final trailer = _readTrailerInfo(pdfBytes, originalText);

    String effectiveFieldName;
    if (options.fieldName != null) {
      effectiveFieldName = validateFieldName(options.fieldName!);
      if (_pdfHasFieldName(originalText, effectiveFieldName)) {
        throw PadesSignException(
          'Поле подписи «$effectiveFieldName» уже существует в PDF. Укажите '
          'другое имя (fieldName).',
        );
      }
    } else {
      effectiveFieldName = '';
      for (var index = 1; index <= 9999; index++) {
        final candidate = 'Signature$index';
        if (!_pdfHasFieldName(originalText, candidate)) {
          effectiveFieldName = candidate;
          break;
        }
      }
      if (effectiveFieldName.isEmpty) {
        throw const PadesSignException(
          'Не удалось подобрать свободное имя поля подписи (Signature1…).',
        );
      }
    }

    final signerDisplayName =
        identity.certificate.commonName?.trim().isNotEmpty == true
        ? identity.certificate.commonName!.trim()
        : (identity.certificate.organization?.trim().isNotEmpty == true
              ? identity.certificate.organization!.trim()
              : 'Сертификат ЭП');

    final timestampOwnsClient = timestampUri != null && timestampClient == null;
    final client = timestampUri == null
        ? null
        : (timestampClient ?? TimestampClient());
    try {
      final capacities = timestampUri != null
          ? const <int>[8192, 16384, 32768, 65536, 131072]
          : const <int>[4096, 8192, 16384, 32768, 65536];
      for (final capacity in capacities) {
        final preview = _buildIncrementalPreview(
          pdfBytes: pdfBytes,
          originalText: originalText,
          trailer: trailer,
          identity: identity,
          fieldName: effectiveFieldName,
          signerDisplayName: signerDisplayName,
          signingTime: signingTime,
          reason: reason,
          location: location,
          contactInfo: contactInfo,
          capacity: capacity,
        );
        Uint8List cms;
        try {
          final built = await _buildCms(
            contentDigest: preview.digest,
            identity: identity,
            signingTime: signingTime,
            timestampUri: timestampUri,
            timestampClient: client,
          );
          cms = built.cms;
          if (cms.length > capacity) {
            continue;
          }
          final finalBytes = Uint8List.fromList(preview.bytes);
          _writeHexContents(
            finalBytes,
            preview.contentsStart + 1,
            cms,
            capacity,
          );
          final verification = CmsInspector.inspectDetachedRanges(
            fullFile: finalBytes,
            byteRanges: preview.byteRange,
            cmsContents: cms,
          );
          if (!verification.allValid || !verification.detached) {
            final reasonText = verification.signers
                .map((signer) => signer.error ?? signer.status)
                .join('; ');
            throw PadesSignException(
              'Внутренняя проверка созданной подписи не пройдена'
              '${reasonText.isEmpty ? '' : ': $reasonText'}.',
            );
          }
          return PadesSignResult(
            pdfBytes: finalBytes,
            cmsBytes: cms,
            byteRange: preview.byteRange,
            digestSha256Hex: preview.digestHex,
            fieldName: effectiveFieldName,
            timestamped: built.timestamp != null,
            timestampUrl: built.timestamp == null ? null : timestampUrl,
            timestampGenTime: built.timestamp?.genTime
                .toUtc()
                .toIso8601String(),
            algorithm: algorithmName,
            signatureBytes: cms.length,
          );
        } on TimestampException catch (error) {
          throw PadesSignException(error.message, cause: error);
        }
      }
      throw const PadesSignException(
        'Не удалось подобрать размер поля /Contents для CMS — превышен '
        'допустимый размер подписи.',
      );
    } finally {
      if (timestampOwnsClient) client?.close();
    }
  }

  static String? _sanitizeOptionText(String? raw, String key) {
    if (raw == null) return null;
    final value = raw.trim();
    if (value.isEmpty) return null;
    if (value.length > 1024) {
      throw PadesSignException(
        'Поле «$key» слишком длинное (максимум 1024 символа).',
      );
    }
    return value;
  }

  static bool _pdfHasFieldName(String pdfText, String fieldName) {
    final encoded = _pdfTextString(fieldName);
    final pattern = RegExp(r'/T\s*' + RegExp.escape(encoded));
    return pattern.hasMatch(pdfText);
  }

  static String _pdfTextString(String value) {
    var ascii = true;
    for (final unit in value.codeUnits) {
      if (unit < 0x20 || unit > 0x7E) {
        ascii = false;
        break;
      }
    }
    if (ascii) {
      final escaped = value
          .replaceAll('\\', '\\\\')
          .replaceAll('(', '\\(')
          .replaceAll(')', '\\)');
      return '($escaped)';
    }
    final buffer = StringBuffer('<FEFF');
    for (final unit in value.codeUnits) {
      buffer.write(unit.toRadixString(16).toUpperCase().padLeft(4, '0'));
    }
    buffer.write('>');
    return buffer.toString();
  }

  static String _pdfDate(DateTime moment) {
    final t = moment.toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return 'D:${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}+00\'00\'';
  }

  static _IncrementalPreview _buildIncrementalPreview({
    required Uint8List pdfBytes,
    required String originalText,
    required _PdfTrailerInfo trailer,
    required PadesSigningIdentity identity,
    required String fieldName,
    required String signerDisplayName,
    required DateTime signingTime,
    required String? reason,
    required String? location,
    required String? contactInfo,
    required int capacity,
  }) {
    final catalogRaw = _readObjectValueRaw(
      originalText,
      trailer.rootNumber,
      trailer.rootGeneration,
    );
    if (catalogRaw == null || !catalogRaw.startsWith('<<')) {
      throw const PadesSignException(
        'Не удалось прочитать словарь каталога PDF (/Root) для подписи.',
      );
    }
    final catalogEntries = _parsePdfDictEntries(catalogRaw, 'каталог PDF');
    final acroEntry = catalogEntries
        .where((entry) => entry.key == 'AcroForm')
        .toList(growable: false);
    String? existingAcroRaw;
    if (acroEntry.isNotEmpty) {
      final rawValue = acroEntry.first.value.trim();
      final ref = _parsePdfRef(rawValue);
      if (ref != null) {
        existingAcroRaw = _readObjectValueRaw(
          originalText,
          ref.number,
          ref.generation,
        );
      } else if (rawValue.startsWith('<<')) {
        existingAcroRaw = rawValue;
      }
    }
    var existingFieldsInner = '';
    final otherAcroEntries = <_PdfDictEntry>[];
    if (existingAcroRaw != null && existingAcroRaw.startsWith('<<')) {
      final acroEntries = _parsePdfDictEntries(
        existingAcroRaw,
        'словарь AcroForm',
      );
      for (final entry in acroEntries) {
        if (entry.key == 'Fields') {
          var fieldsRaw = entry.value.trim();
          final fieldsRef = _parsePdfRef(fieldsRaw);
          if (fieldsRef != null) {
            fieldsRaw =
                _readObjectValueRaw(
                  originalText,
                  fieldsRef.number,
                  fieldsRef.generation,
                ) ??
                '';
          }
          if (fieldsRaw.startsWith('[') && fieldsRaw.endsWith(']')) {
            existingFieldsInner = fieldsRaw
                .substring(1, fieldsRaw.length - 1)
                .trim();
          }
          continue;
        }
        if (entry.key == 'SigFlags') continue;
        otherAcroEntries.add(entry);
      }
    }

    final sigNumber = trailer.size;
    final fieldNumber = trailer.size + 1;
    final acroFormNumber = trailer.size + 2;
    final catalogNumber = trailer.size + 3;
    final newSize = trailer.size + 4;

    final zeroHex = String.fromCharCodes(List<int>.filled(capacity * 2, 0x30));
    final sigDict = StringBuffer('<<')
      ..write(' /Type /Sig')
      ..write(' /Filter /Adobe.PPKLite')
      ..write(' /SubFilter /$subFilter')
      ..write(' /ByteRange [0 0000000000 0000000000 0000000000]')
      ..write(' /Contents <')
      ..write(zeroHex)
      ..write('>')
      ..write(' /M ${_pdfTextString(_pdfDate(signingTime))}')
      ..write(' /Name ${_pdfTextString(signerDisplayName)}');
    if (reason != null) sigDict.write(' /Reason ${_pdfTextString(reason)}');
    if (location != null) {
      sigDict.write(' /Location ${_pdfTextString(location)}');
    }
    if (contactInfo != null) {
      sigDict.write(' /ContactInfo ${_pdfTextString(contactInfo)}');
    }
    sigDict.write(' >>');

    final widgetDict =
        '<< /Type /Annot /Subtype /Widget /FT /Sig '
        '/T ${_pdfTextString(fieldName)} '
        '/V $sigNumber 0 R /F 132 /Rect [0 0 0 0] >>';

    final acroDict = StringBuffer('<<')
      ..write(' /Fields [')
      ..write(existingFieldsInner.isEmpty ? '' : '$existingFieldsInner ')
      ..write('$fieldNumber 0 R]')
      ..write(' /SigFlags 3');
    for (final entry in otherAcroEntries) {
      acroDict.write(' /${entry.key} ${entry.value}');
    }
    acroDict.write(' >>');

    final catalogDict = StringBuffer('<<');
    for (final entry in catalogEntries) {
      if (entry.key == 'AcroForm') continue;
      catalogDict.write(' /${entry.key} ${entry.value}');
    }
    catalogDict.write(' /AcroForm $acroFormNumber 0 R >>');

    final append = StringBuffer('\n');
    final offsets = <int, int>{};
    void addObject(int number, String body) {
      offsets[number] = pdfBytes.length + append.length;
      append
        ..write('$number 0 obj\n')
        ..write(body)
        ..write('\nendobj\n');
    }

    addObject(sigNumber, sigDict.toString());
    addObject(fieldNumber, widgetDict);
    addObject(acroFormNumber, acroDict.toString());
    addObject(catalogNumber, catalogDict.toString());

    final xrefOffset = pdfBytes.length + append.length;
    final xref = StringBuffer('xref\n0 1\n0000000000 65535 f \n')
      ..write('${trailer.size} 4\n');
    for (final number in <int>[
      sigNumber,
      fieldNumber,
      acroFormNumber,
      catalogNumber,
    ]) {
      final offset = offsets[number]!;
      xref.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
    }
    final idRaw = trailer.idRaw ?? _generateDocumentId(pdfBytes);
    final trailerText = StringBuffer('trailer\n<<')
      ..write(' /Size $newSize')
      ..write(' /Root $catalogNumber 0 R')
      ..write(' /Prev ${trailer.lastXrefOffset}')
      ..write(' /ID $idRaw');
    if (trailer.infoRef != null) {
      trailerText.write(' /Info ${trailer.infoRef}');
    }
    trailerText
      ..write(' >>\n')
      ..write('startxref\n')
      ..write('$xrefOffset\n')
      ..write('%%EOF\n');
    final appended =
        append.toString() + xref.toString() + trailerText.toString();
    // Добавляемая секция целиком ASCII: все не-ASCII строки закодированы
    // как UTF-16BE hex, поэтому длина строки совпадает с длиной байтов.
    final fullText = originalText + appended;
    final bytes = Uint8List.fromList(latin1.encode(fullText));

    final contentsMarker = '/Contents <';
    final contentsMarkerIndex = fullText.indexOf(
      contentsMarker,
      pdfBytes.length,
    );
    if (contentsMarkerIndex < 0) {
      throw const PadesSignException(
        'Внутренняя ошибка: не найдено поле /Contents в подписи.',
      );
    }
    final contentsStart = contentsMarkerIndex + contentsMarker.length - 1;
    final contentsEnd = contentsStart + 2 * capacity + 2;
    if (contentsEnd > bytes.length || bytes[contentsEnd - 1] != 0x3E) {
      throw const PadesSignException(
        'Внутренняя ошибка: некорректная разметка /Contents.',
      );
    }
    final byteRangeMarker = '/ByteRange [0 ';
    final brIndex = fullText.indexOf(byteRangeMarker, pdfBytes.length);
    if (brIndex < 0) {
      throw const PadesSignException(
        'Внутренняя ошибка: не найдено поле /ByteRange в подписи.',
      );
    }
    final brValuesStart = brIndex + byteRangeMarker.length;
    final byteRange = <int>[
      0,
      contentsStart,
      contentsEnd,
      bytes.length - contentsEnd,
    ];
    _writeDigits(bytes, brValuesStart, byteRange[1], 10);
    _writeDigits(bytes, brValuesStart + 11, byteRange[2], 10);
    _writeDigits(bytes, brValuesStart + 22, byteRange[3], 10);

    final digest = _sha256Ranges(bytes, contentsStart, contentsEnd);
    return _IncrementalPreview(
      bytes: bytes,
      byteRange: byteRange,
      contentsStart: contentsStart,
      contentsEnd: contentsEnd,
      digest: digest,
      digestHex: Der.hex(digest),
    );
  }

  static Future<({Uint8List cms, TimestampToken? timestamp})> _buildCms({
    required Uint8List contentDigest,
    required PadesSigningIdentity identity,
    required DateTime signingTime,
    required Uri? timestampUri,
    required TimestampClient? timestampClient,
  }) async {
    final digestAlgorithm = Der.sequence(<List<int>>[
      Der.oid(digestOid),
      Der.nullValue(),
    ]);
    final contentTypeAttr = Der.sequence(<List<int>>[
      Der.oid(contentTypeAttrOid),
      Der.setOf(<List<int>>[Der.oid(dataOid)]),
    ]);
    final signingTimeAttr = Der.sequence(<List<int>>[
      Der.oid(signingTimeAttrOid),
      Der.setOf(<List<int>>[Der.time(signingTime)]),
    ]);
    final messageDigestAttr = Der.sequence(<List<int>>[
      Der.oid(messageDigestAttrOid),
      Der.setOf(<List<int>>[Der.octetString(contentDigest)]),
    ]);
    final attrs = <Uint8List>[
      Uint8List.fromList(contentTypeAttr),
      Uint8List.fromList(signingTimeAttr),
      Uint8List.fromList(messageDigestAttr),
    ]..sort(Der.compareBytes);
    final attrsBuilder = BytesBuilder(copy: false);
    for (final attr in attrs) {
      attrsBuilder.add(attr);
    }
    final attrsContent = attrsBuilder.takeBytes();
    final signedAttrsForSignature = Uint8List.fromList(
      Der.encodeTlv(Der.tagSet, attrsContent),
    );
    final Uint8List signature;
    try {
      signature = CryptoUtils.rsaSign(
        identity.privateKey,
        signedAttrsForSignature,
        algorithmName: 'SHA-256/RSA',
      );
    } on Object catch (error) {
      throw PadesSignException(
        'Не удалось вычислить подпись RSA: $error',
        cause: error,
      );
    }
    TimestampToken? timestamp;
    Uint8List? unsignedAttrsField;
    if (timestampUri != null) {
      final client = timestampClient ?? TimestampClient();
      try {
        timestamp = await client.request(timestampUri, data: signature);
      } finally {
        if (timestampClient == null) client.close();
      }
      final timestampAttr = Der.sequence(<List<int>>[
        Der.oid(signatureTimestampAttrOid),
        Der.setOf(<List<int>>[timestamp.tokenDer], sort: false),
      ]);
      unsignedAttrsField = Der.encodeTlv(0xA1, timestampAttr);
    }

    final certInfo = _parseCertificateForSigner(identity.certificateDer);
    final signerInfo = Der.sequence(<List<int>>[
      Der.integer(BigInt.one),
      Der.sequence(<List<int>>[certInfo.issuerRaw, certInfo.serialRaw]),
      digestAlgorithm,
      Der.encodeTlv(0xA0, attrsContent),
      Der.sequence(<List<int>>[Der.oid(rsaEncryptionOid), Der.nullValue()]),
      Der.octetString(signature),
      ?unsignedAttrsField,
    ]);

    final certificateDers = <Uint8List>[
      identity.certificateDer,
      ...identity.extraCertificates,
    ]..sort(Der.compareBytes);
    final dedupedCerts = <Uint8List>[];
    for (final cert in certificateDers) {
      if (dedupedCerts.isEmpty ||
          Der.compareBytes(dedupedCerts.last, cert) != 0) {
        dedupedCerts.add(cert);
      }
    }
    final certsBuilder = BytesBuilder(copy: false);
    for (final cert in dedupedCerts) {
      certsBuilder.add(cert);
    }
    final certificatesWrapper = Der.encodeTlv(0xA0, certsBuilder.takeBytes());
    final encapContentInfo = Der.sequence(<List<int>>[Der.oid(dataOid)]);
    final signedData = Der.sequence(<List<int>>[
      Der.integer(BigInt.one),
      Der.setOf(<List<int>>[digestAlgorithm]),
      encapContentInfo,
      certificatesWrapper,
      Der.setOf(<List<int>>[signerInfo]),
    ]);
    final contentInfo = Der.sequence(<List<int>>[
      Der.oid(signedDataOid),
      Der.explicitContext(0, signedData),
    ]);
    return (cms: contentInfo, timestamp: timestamp);
  }

  static ({Uint8List issuerRaw, Uint8List serialRaw})
  _parseCertificateForSigner(Uint8List certDer) {
    final root = Der.parse(certDer);
    if (root.tag != Der.tagSequence) {
      throw const PadesSignException('Сертификат подписанта повреждён.');
    }
    final certParts = root.children();
    if (certParts.length < 3 || certParts[0].tag != Der.tagSequence) {
      throw const PadesSignException('Сертификат подписанта повреждён.');
    }
    final tbs = certParts[0].children();
    var index = 0;
    if (tbs.isNotEmpty && tbs[0].tag == 0xA0) index = 1;
    if (tbs.length < index + 5 ||
        tbs[index].tag != Der.tagInteger ||
        tbs[index + 2].tag != Der.tagSequence) {
      throw const PadesSignException(
        'Не удалось извлечь issuer/serial из сертификата подписанта.',
      );
    }
    return (
      serialRaw: Uint8List.fromList(tbs[index].bytes),
      issuerRaw: Uint8List.fromList(tbs[index + 2].bytes),
    );
  }

  static void _writeHexContents(
    Uint8List bytes,
    int offset,
    Uint8List cms,
    int capacity,
  ) {
    final hexBytes = cms.length * 2;
    final expected = capacity * 2;
    if (hexBytes > expected) {
      throw const PadesSignException(
        'Внутренняя ошибка: CMS превышает зарезервированное поле /Contents.',
      );
    }
    for (var i = 0; i < cms.length; i++) {
      final byte = cms[i];
      bytes[offset + i * 2] = _hexDigit(byte >> 4);
      bytes[offset + i * 2 + 1] = _hexDigit(byte & 0x0F);
    }
    for (var i = hexBytes; i < expected; i++) {
      bytes[offset + i] = 0x30;
    }
  }

  static int _hexDigit(int value) =>
      value < 10 ? 0x30 + value : 0x61 + (value - 10);

  static void _writeDigits(Uint8List bytes, int offset, int value, int width) {
    final text = value.toString().padLeft(width, '0');
    if (text.length != width) {
      throw PadesSignException(
        'Значение $value не помещается в поле ByteRange шириной $width.',
      );
    }
    for (var i = 0; i < width; i++) {
      bytes[offset + i] = text.codeUnitAt(i);
    }
  }

  static Uint8List _sha256Ranges(
    Uint8List bytes,
    int contentsStart,
    int contentsEnd,
  ) {
    final accumulator = _DigestAccumulator();
    final input = crypto.sha256.startChunkedConversion(accumulator);
    input.add(Uint8List.sublistView(bytes, 0, contentsStart));
    input.add(Uint8List.sublistView(bytes, contentsEnd));
    input.close();
    final digest = accumulator.value;
    if (digest == null) {
      throw const PadesSignException(
        'Не удалось вычислить SHA-256 подписываемых данных.',
      );
    }
    return Uint8List.fromList(digest.bytes);
  }

  static String _generateDocumentId(Uint8List bytes) {
    final hash = crypto.sha256.convert(bytes).toString();
    return '[<$hash> <$hash>]';
  }

  /* ---------------------------------------------------- чтение PDF */

  static _PdfTrailerInfo _readTrailerInfo(Uint8List pdfBytes, String pdfText) {
    final startxrefIndex = pdfText.lastIndexOf('startxref');
    if (startxrefIndex < 0) {
      throw const PadesSignException(
        'В PDF отсутствует startxref — файл повреждён или не является PDF.',
      );
    }
    final match = RegExp(r'^\s*startxref\s+(\d+)')
        .firstMatch(pdfText.substring(startxrefIndex));
    if (match == null) {
      throw const PadesSignException(
        'Не удалось прочитать смещение startxref в PDF.',
      );
    }
    final lastXrefOffset = int.parse(match.group(1)!);
    int? offset = lastXrefOffset;
    int? size;
    String? rootRaw;
    String? infoRaw;
    String? idRaw;
    var encrypted = false;
    final visited = <int>{};
    var hops = 0;
    while (offset != null && hops < 32 && visited.add(offset)) {
      hops++;
      if (offset < 0 || offset >= pdfText.length) {
        throw PadesSignException(
          'Ссылка на таблицу xref (смещение $offset) выходит за границы PDF.',
        );
      }
      final String dictRaw;
      final scanner = _PdfTextScanner(pdfText, offset)..skipWhitespace();
      if (scanner.startsWith('xref')) {
        final trailerIndex = pdfText.indexOf('trailer', scanner.pos);
        if (trailerIndex < 0) {
          throw const PadesSignException('Повреждён trailer таблицы xref PDF.');
        }
        final trailerScanner = _PdfTextScanner(
          pdfText,
          trailerIndex + 'trailer'.length,
        );
        final raw = trailerScanner.readDictRaw();
        if (raw == null) {
          throw const PadesSignException(
            'Не удалось прочитать словарь trailer.',
          );
        }
        dictRaw = raw;
      } else {
        final header = RegExp(r'^\s*(\d+)\s+(\d+)\s+obj\b')
            .firstMatch(pdfText.substring(offset));
        if (header == null) {
          throw PadesSignException(
            'Повреждён объект xref-потока по смещению $offset.',
          );
        }
        final dictScanner = _PdfTextScanner(pdfText, offset + header.end);
        final raw = dictScanner.readDictRaw();
        if (raw == null || !RegExp(r'/Type\s*/XRef\b').hasMatch(raw)) {
          throw PadesSignException(
            'По смещению $offset не найдена таблица xref или поток /XRef.',
          );
        }
        dictRaw = raw;
      }
      final entries = _parsePdfDictEntries(dictRaw, 'trailer PDF');
      final map = <String, String>{
        for (final entry in entries) entry.key: entry.value,
      };
      if (size == null && map['Size'] != null) {
        size = int.tryParse(map['Size']!.trim());
      }
      if (rootRaw == null && map['Root'] != null) {
        rootRaw = map['Root']!.trim();
      }
      if (infoRaw == null && map['Info'] != null) {
        final info = map['Info']!.trim();
        if (_parsePdfRef(info) != null) infoRaw = info;
      }
      if (idRaw == null &&
          map['ID'] != null &&
          map['ID']!.trim().startsWith('[')) {
        idRaw = map['ID']!.trim();
      }
      if (map.containsKey('Encrypt')) encrypted = true;
      final prevText = map['Prev']?.trim();
      offset = prevText == null ? null : int.tryParse(prevText);
    }
    if (encrypted) {
      throw const PadesSignException(
        'Подписание зашифрованных PDF не поддерживается: сначала снимите '
        'защиту (pdf.decrypt).',
      );
    }
    if (size == null || size <= 0) {
      throw const PadesSignException('В trailer PDF отсутствует /Size.');
    }
    if (rootRaw == null) {
      throw const PadesSignException('В trailer PDF отсутствует ссылка /Root.');
    }
    final rootRef = _parsePdfRef(rootRaw);
    if (rootRef == null) {
      throw const PadesSignException('Некорректная ссылка /Root в PDF.');
    }
    return _PdfTrailerInfo(
      size: size,
      rootNumber: rootRef.number,
      rootGeneration: rootRef.generation,
      infoRef: infoRaw,
      idRaw: idRaw,
      lastXrefOffset: lastXrefOffset,
    );
  }

  static String? _readObjectValueRaw(
    String pdfText,
    int number,
    int generation,
  ) {
    final pattern = RegExp(
      '(?:^|[^0-9])${number.toString()}\\s+'
      '${generation.toString()}\\s+obj(?![A-Za-z0-9])',
    );
    final matches = pattern.allMatches(pdfText).toList(growable: false);
    for (final match in matches.reversed) {
      final scanner = _PdfTextScanner(pdfText, match.end);
      final raw = scanner.readValueRaw();
      if (raw == null) continue;
      if (!raw.startsWith('<<') && !raw.startsWith('[')) continue;
      scanner.skipWhitespace();
      if (scanner.startsWith('stream')) continue;
      return raw;
    }
    return _readObjectFromObjectStreams(pdfText, number);
  }

  static String? _readObjectFromObjectStreams(String pdfText, int number) {
    final objectPattern = RegExp(r'(?:^|[^0-9])(\d+)\s+(\d+)\s+obj\b');
    for (final match in objectPattern.allMatches(pdfText)) {
      final scanner = _PdfTextScanner(pdfText, match.end);
      final dictRaw = scanner.readDictRaw();
      if (dictRaw == null) continue;
      if (!RegExp(r'/Type\s*/ObjStm\b').hasMatch(dictRaw)) continue;
      scanner.skipWhitespace();
      if (!scanner.startsWith('stream')) continue;
      var streamStart = scanner.pos + 'stream'.length;
      if (streamStart < pdfText.length &&
          pdfText.codeUnitAt(streamStart) == 0x0D) {
        streamStart++;
      }
      if (streamStart < pdfText.length &&
          pdfText.codeUnitAt(streamStart) == 0x0A) {
        streamStart++;
      }
      final lengthMatch = RegExp(r'/Length\s+(\d+)').firstMatch(dictRaw);
      if (lengthMatch == null) continue;
      final length = int.parse(lengthMatch.group(1)!);
      if (length <= 0 || streamStart + length > pdfText.length) continue;
      final rawBytes = Uint8List.fromList(
        pdfText
            .substring(streamStart, streamStart + length)
            .codeUnits
            .map((code) => code & 0xFF)
            .toList(growable: false),
      );
      Uint8List decoded;
      if (RegExp(r'/Filter\s*(?:\[\s*)?/FlateDecode').hasMatch(dictRaw)) {
        try {
          decoded = Uint8List.fromList(ZLibDecoder().convert(rawBytes));
        } on Object {
          continue;
        }
      } else if (RegExp(r'/Filter\b').hasMatch(dictRaw)) {
        continue;
      } else {
        decoded = rawBytes;
      }
      final decodedText = latin1.decode(decoded, allowInvalid: true);
      final countMatch = RegExp(r'/N\s+(\d+)').firstMatch(dictRaw);
      final firstMatch = RegExp(r'/First\s+(\d+)').firstMatch(dictRaw);
      if (countMatch == null || firstMatch == null) continue;
      final count = int.parse(countMatch.group(1)!);
      final first = int.parse(firstMatch.group(1)!);
      if (first <= 0 || first >= decodedText.length) continue;
      final headerTokens = RegExp(r'\d+')
          .allMatches(decodedText.substring(0, first))
          .map((token) => int.tryParse(token.group(0)!))
          .whereType<int>()
          .toList(growable: false);
      for (var i = 0; i + 1 < headerTokens.length && i < count * 2; i += 2) {
        if (headerTokens[i] != number) continue;
        final start = first + headerTokens[i + 1];
        if (start < 0 || start >= decodedText.length) continue;
        final objectScanner = _PdfTextScanner(decodedText, start);
        final value = objectScanner.readValueRaw();
        if (value != null) return value;
      }
    }
    return null;
  }

  static List<_PdfDictEntry> _parsePdfDictEntries(String dictRaw, String what) {
    final trimmed = dictRaw.trim();
    if (!trimmed.startsWith('<<') || !trimmed.endsWith('>>')) {
      throw PadesSignException('Повреждён словарь: $what.');
    }
    final inner = trimmed.substring(2, trimmed.length - 2);
    final scanner = _PdfTextScanner(inner);
    final entries = <_PdfDictEntry>[];
    while (true) {
      scanner.skipWhitespace();
      if (scanner.atEnd) break;
      if (!scanner.startsWith('/')) {
        throw PadesSignException('Повреждён ключ словаря: $what.');
      }
      scanner.pos++;
      final keyStart = scanner.pos;
      while (!scanner.atEnd && _isPdfRegular(scanner.current)) {
        scanner.pos++;
      }
      final key = inner.substring(keyStart, scanner.pos);
      if (key.isEmpty) {
        throw PadesSignException('Пустой ключ словаря: $what.');
      }
      final value = scanner.readValueRaw();
      if (value == null) {
        throw PadesSignException('Отсутствует значение ключа «$key»: $what.');
      }
      entries.add(_PdfDictEntry(key, value));
    }
    return entries;
  }

  static ({int number, int generation})? _parsePdfRef(String raw) {
    final match = RegExp(r'^(\d+)\s+(\d+)\s+R$').firstMatch(raw.trim());
    if (match == null) return null;
    return (
      number: int.parse(match.group(1)!),
      generation: int.parse(match.group(2)!),
    );
  }
}

class _IncrementalPreview {
  const _IncrementalPreview({
    required this.bytes,
    required this.byteRange,
    required this.contentsStart,
    required this.contentsEnd,
    required this.digest,
    required this.digestHex,
  });

  final Uint8List bytes;
  final List<int> byteRange;
  final int contentsStart;
  final int contentsEnd;
  final Uint8List digest;
  final String digestHex;
}

class _PdfTrailerInfo {
  const _PdfTrailerInfo({
    required this.size,
    required this.rootNumber,
    required this.rootGeneration,
    required this.infoRef,
    required this.idRaw,
    required this.lastXrefOffset,
  });

  final int size;
  final int rootNumber;
  final int rootGeneration;
  final String? infoRef;
  final String? idRaw;
  final int lastXrefOffset;
}

class _PdfDictEntry {
  const _PdfDictEntry(this.key, this.value);

  final String key;
  final String value;
}

class _DigestAccumulator implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    value = data;
  }

  @override
  void close() {}
}

bool _isPdfWhitespace(int code) =>
    code == 0x00 ||
    code == 0x09 ||
    code == 0x0A ||
    code == 0x0C ||
    code == 0x0D ||
    code == 0x20;

bool _isPdfDelimiter(int code) =>
    code == 0x28 ||
    code == 0x29 ||
    code == 0x3C ||
    code == 0x3E ||
    code == 0x5B ||
    code == 0x5D ||
    code == 0x7B ||
    code == 0x7D ||
    code == 0x2F ||
    code == 0x25;

bool _isPdfRegular(int code) =>
    !_isPdfWhitespace(code) && !_isPdfDelimiter(code);

/// Потоковый сканер PDF-синтаксиса (словари, массивы, строки, ссылки).
class _PdfTextScanner {
  _PdfTextScanner(this.text, [this.pos = 0]);

  final String text;
  int pos;

  int get length => text.length;
  bool get atEnd => pos >= length;
  int get current => text.codeUnitAt(pos);

  void skipWhitespace() {
    while (pos < length) {
      final code = text.codeUnitAt(pos);
      if (_isPdfWhitespace(code)) {
        pos++;
        continue;
      }
      if (code == 0x25) {
        while (pos < length) {
          final next = text.codeUnitAt(pos);
          if (next == 0x0A || next == 0x0D) break;
          pos++;
        }
        continue;
      }
      break;
    }
  }

  bool startsWith(String pattern) => text.startsWith(pattern, pos);

  String? readValueRaw() {
    skipWhitespace();
    if (atEnd) return null;
    final code = current;
    if (code == 0x3C) {
      if (pos + 1 < length && text.codeUnitAt(pos + 1) == 0x3C) {
        return readDictRaw();
      }
      return _readHexStringRaw();
    }
    if (code == 0x5B) return _readArrayRaw();
    if (code == 0x28) return _readLiteralRaw();
    if (code == 0x2F) {
      final start = pos;
      pos++;
      while (!atEnd && _isPdfRegular(current)) {
        pos++;
      }
      return text.substring(start, pos);
    }
    if (code == 0x3E || code == 0x5D || code == 0x29 || code == 0x7B) {
      return null;
    }
    final start = pos;
    while (!atEnd && _isPdfRegular(current)) {
      pos++;
    }
    if (pos == start) return null;
    final token = text.substring(start, pos);
    final intValue = int.tryParse(token);
    if (intValue != null && intValue >= 0) {
      final saved = pos;
      skipWhitespace();
      final generationStart = pos;
      while (!atEnd && current >= 0x30 && current <= 0x39) {
        pos++;
      }
      if (pos > generationStart) {
        final generationToken = text.substring(generationStart, pos);
        skipWhitespace();
        if (!atEnd && current == 0x52) {
          final after = pos + 1;
          if (after >= length || !_isPdfRegular(text.codeUnitAt(after))) {
            pos = after;
            return '$token $generationToken R';
          }
        }
      }
      pos = saved;
    }
    if (token.isEmpty) return null;
    return token;
  }

  String? readDictRaw() {
    skipWhitespace();
    if (!(pos + 1 < length &&
        text.codeUnitAt(pos) == 0x3C &&
        text.codeUnitAt(pos + 1) == 0x3C)) {
      return null;
    }
    final start = pos;
    pos += 2;
    var depth = 1;
    while (pos < length) {
      final code = text.codeUnitAt(pos);
      if (code == 0x25) {
        while (pos < length) {
          final next = text.codeUnitAt(pos);
          if (next == 0x0A || next == 0x0D) break;
          pos++;
        }
        continue;
      }
      if (code == 0x28) {
        _skipLiteral();
        continue;
      }
      if (code == 0x3C) {
        if (pos + 1 < length && text.codeUnitAt(pos + 1) == 0x3C) {
          depth++;
          pos += 2;
          continue;
        }
        final end = text.indexOf('>', pos + 1);
        if (end < 0) return null;
        pos = end + 1;
        continue;
      }
      if (code == 0x3E &&
          pos + 1 < length &&
          text.codeUnitAt(pos + 1) == 0x3E) {
        depth--;
        pos += 2;
        if (depth == 0) return text.substring(start, pos);
        continue;
      }
      pos++;
    }
    return null;
  }

  String? _readArrayRaw() {
    final start = pos;
    pos++;
    var depth = 1;
    while (pos < length) {
      final code = current;
      if (code == 0x25) {
        while (pos < length) {
          final next = current;
          if (next == 0x0A || next == 0x0D) break;
          pos++;
        }
        continue;
      }
      if (code == 0x28) {
        _skipLiteral();
        continue;
      }
      if (code == 0x3C) {
        if (pos + 1 < length && text.codeUnitAt(pos + 1) == 0x3C) {
          final nested = _PdfTextScanner(text, pos).readDictRaw();
          if (nested == null) return null;
          pos += nested.length;
          continue;
        }
        final end = text.indexOf('>', pos + 1);
        if (end < 0) return null;
        pos = end + 1;
        continue;
      }
      if (code == 0x5B) {
        depth++;
        pos++;
        continue;
      }
      if (code == 0x5D) {
        depth--;
        pos++;
        if (depth == 0) return text.substring(start, pos);
        continue;
      }
      pos++;
    }
    return null;
  }

  String? _readHexStringRaw() {
    final start = pos;
    final end = text.indexOf('>', pos + 1);
    if (end < 0) return null;
    pos = end + 1;
    return text.substring(start, pos);
  }

  String? _readLiteralRaw() {
    final start = pos;
    if (!_skipLiteral()) return null;
    return text.substring(start, pos);
  }

  bool _skipLiteral() {
    if (atEnd || current != 0x28) return false;
    pos++;
    var depth = 1;
    while (pos < length) {
      final code = current;
      if (code == 0x5C) {
        pos += 2;
        continue;
      }
      if (code == 0x28) {
        depth++;
        pos++;
        continue;
      }
      if (code == 0x29) {
        depth--;
        pos++;
        if (depth == 0) return true;
        continue;
      }
      pos++;
    }
    return false;
  }
}
