import 'dart:convert';
import 'dart:typed_data';

import 'package:asn1lib/asn1lib.dart';
import 'package:basic_utils/basic_utils.dart' show CryptoUtils;
import 'package:crypto/crypto.dart' as crypto;

/// Разобранный X.509-сертификат подписанта (без проверки цепочки доверия и CRL/OCSP).
///
/// Поля `subject` и `issuer` — отображаемые имена атрибутов DN в списки значений в порядке
/// следования в сертификате. Используются ключи `CN`, `O`, `OU`, `C`, `ST`, `L`, `email`,
/// `INN`, `OGRN`, `SNILS`, `OGRNIP`, `SN`, `GN`, `T`, `street`, `DC`; неизвестные OID
/// сохраняются под ключом в виде строки OID.
class CmsCertificate {
  CmsCertificate({
    required this.subject,
    required this.issuer,
    required this.commonName,
    required this.organization,
    required this.inn,
    required this.ogrn,
    required this.snils,
    required this.email,
    required this.serialHex,
    required this.notBefore,
    required this.notAfter,
    required this.publicKeyDescription,
    required this.signatureAlgorithmOid,
    required this.sha256Thumbprint,
    required this.spkiDer,
    required this.certDer,
  });

  /// Атрибуты subject DN: имя атрибута → значения.
  final Map<String, List<String>> subject;

  /// Атрибуты issuer DN: имя атрибута → значения.
  final Map<String, List<String>> issuer;

  /// Общее имя (CN 2.5.4.3), первое значение.
  final String? commonName;

  /// Организация (O 2.5.4.10), первое значение.
  final String? organization;

  /// ИНН (1.2.643.3.131.1.1), первое значение.
  final String? inn;

  /// ОГРН (1.2.643.100.1), первое значение.
  final String? ogrn;

  /// СНИЛС (1.2.643.100.3), первое значение.
  final String? snils;

  /// Электронная почта (1.2.840.113549.1.9.1), первое значение.
  final String? email;

  /// Серийный номер в верхнем регистре hex без ведущих нулей.
  final String serialHex;

  /// Начало срока действия (UTC) или `null`, если время не разобрано.
  final DateTime? notBefore;

  /// Окончание срока действия (UTC) или `null`, если время не разобрано.
  final DateTime? notAfter;

  /// Описание открытого ключа: «RSA 2048 бит», «ECDSA P-256 (prime256v1)» и т. п.
  final String publicKeyDescription;

  /// OID алгоритма подписи сертификата (signatureAlgorithm).
  final String signatureAlgorithmOid;

  /// SHA-256 отпечаток сертификата (`certDer`) в нижнем регистре hex.
  final String sha256Thumbprint;

  /// DER SubjectPublicKeyInfo (для криптографической проверки подписи).
  final Uint8List spkiDer;

  /// DER-кодировка сертификата целиком.
  final Uint8List certDer;

  /// Проверяет попадание момента [moment] в интервал действия [notBefore]…[notAfter]
  /// (границы включительно, сравнение в UTC).
  bool isValidAt(DateTime moment) {
    final start = notBefore;
    final end = notAfter;
    if (start == null || end == null) {
      return false;
    }
    final t = moment.toUtc();
    return !t.isBefore(start.toUtc()) && !t.isAfter(end.toUtc());
  }
}

/// Результат проверки одного подписанта (SignerInfo) CMS SignedData.
///
/// Значения [status]:
/// - `valid` — хеш содержимого (при наличии signedAttrs) и подпись подтверждены сертификатом;
/// - `invalid` — подпись или хеш содержимого не совпадают либо нарушены подписанные атрибуты;
/// - `unsupported` — алгоритм хеширования/подписи не поддерживается (включая ГОСТ);
/// - `no-certificate` — сертификат подписанта не найден в CMS;
/// - `no-content` — подпись отсоединённая, а содержимое документа не передано;
/// - `error` — SignerInfo или его алгоритмы повреждены.
///
/// Срок действия сертификата на [status] не влияет: проверяйте его через
/// [CmsCertificate.isValidAt] / поля [notBefore], [notAfter].
class CmsSignerResult {
  const CmsSignerResult({
    required this.index,
    this.commonName,
    this.organization,
    this.inn,
    this.ogrn,
    this.snils,
    this.email,
    this.serialHex,
    this.notBefore,
    this.notAfter,
    this.digestAlgorithm = '',
    this.signatureAlgorithm = '',
    required this.status,
    this.contentDigestValid,
    this.signatureValid,
    this.error,
    this.certificateIndex,
  });

  /// Порядковый номер SignerInfo в наборе signerInfos (с 0).
  final int index;

  final String? commonName;
  final String? organization;
  final String? inn;
  final String? ogrn;
  final String? snils;
  final String? email;
  final String? serialHex;
  final DateTime? notBefore;
  final DateTime? notAfter;

  /// Отображаемое имя алгоритма хеширования: `SHA-256`, `ГОСТ Р 34.11-2012 (256 бит)`,
  /// `OID …`.
  final String digestAlgorithm;

  /// Отображаемое имя алгоритма подписи: `RSA PKCS#1 v1.5`, `RSA-PSS`, `ECDSA`,
  /// `ГОСТ Р 34.10-2012 (256 бит)`, `OID …`.
  final String signatureAlgorithm;

  /// Статус из перечня в описании класса.
  final String status;

  /// Совпадение вычисленного хеша содержимого с атрибутом `messageDigest`.
  /// `null`, если signedAttrs отсутствуют или проверка не выполнялась.
  final bool? contentDigestValid;

  /// Результат проверки подписи открытым ключом сертификата.
  /// `null`, если проверка не выполнялась.
  final bool? signatureValid;

  /// Человекочитаемая причина (на русском) для недействительного статуса.
  final String? error;

  /// Индекс сертификата в [CmsInspectionResult.certificates] или `null`.
  final int? certificateIndex;
}

/// Итог инспекции CMS SignedData (PKCS#7).
class CmsInspectionResult {
  const CmsInspectionResult({
    required this.detached,
    required this.contentTypeOid,
    required this.certificateCount,
    required this.certificates,
    required this.signers,
  });

  /// `true`, если eContent отсутствует в CMS (отсоединённая подпись).
  final bool detached;

  /// Для SignedData — OID типа подписанного содержимого (encapContentInfo.eContentType);
  /// для не-SignedData — OID из ContentInfo.
  final String contentTypeOid;

  /// Число разобранных сертификатов в CMS.
  final int certificateCount;

  /// Сертификаты, извлечённые из поля certificates.
  final List<CmsCertificate> certificates;

  /// Результаты по каждому подписанту.
  final List<CmsSignerResult> signers;

  /// Все подписанты действительны (и их хотя бы один).
  bool get allValid =>
      signers.isNotEmpty && signers.every((s) => s.status == 'valid');

  /// Хотя бы один подписант действителен.
  bool get anyValid => signers.any((s) => s.status == 'valid');
}

/// Инспектор CMS SignedData (PKCS#7) и X.509-сертификатов на чистом Dart.
///
/// Структурный разбор DER выполняется собственным строгим TLV-обходом, а примитивы
/// (OBJECT IDENTIFIER, INTEGER) декодируются через `asn1lib`. Такой подход сохраняет
/// устойчивость к российским сертификатам и CMS: `NumericString`, `BMPString`,
/// `TeletexString`, неизвестные OID, контекстные теги `[0]`/`[1]`/`[3]` и т. п.
/// Криптографическая проверка — через `basic_utils` (`CryptoUtils`/PointyCastle) и `crypto`.
///
/// Поддержаны:
/// - detached и attached CMS SignedData в DER и PEM;
/// - хвостовые нули после DER (PDF `/Contents`);
/// - подписанные атрибуты (`messageDigest`, `contentType`) и подпись по DER SET OF
///   signedAttrs с запасным вариантом по исходным байтам;
/// - подпись без signedAttrs (`-noattr`);
/// - идентификация подписанта по issuerAndSerialNumber и по subjectKeyIdentifier;
/// - RSA PKCS#1 v1.5 (SHA-1/224/256/384/512), RSA-PSS (параметры hashAlgorithm,
///   maskGenAlgorithm/mgf1, saltLength), ECDSA (P-256/P-384/P-521 и др. кривые
///   PointyCastle), SHA-1/224/256/384/512;
/// - несколько подписантов в одном CMS.
///
/// Не поддерживается (статус `unsupported`): ГОСТ-алгоритмы (1.2.643.*), неизвестные
/// алгоритмы, RSA-PSS с разными хешами для содержимого и MGF1, а также проверка цепочки
/// доверия, CRL/OCSP и меток времени.
abstract final class CmsInspector {
  static const String _signedDataOid = '1.2.840.113549.1.7.2';
  static const String _messageDigestAttrOid = '1.2.840.113549.1.9.4';
  static const String _contentTypeAttrOid = '1.2.840.113549.1.9.3';
  static const String _rsaEncryptionOid = '1.2.840.113549.1.1.1';
  static const String _rsaPssOid = '1.2.840.113549.1.1.10';
  static const String _mgf1Oid = '1.2.840.113549.1.1.8';
  static const String _ecPublicKeyOid = '1.2.840.10045.2.1';
  static const String _sha1Oid = '1.3.14.3.2.26';
  static const String _subjectKeyIdentifierExtOid = '2.5.29.14';

  static final Map<String, _DigestSpec> _digests = <String, _DigestSpec>{
    '1.3.14.3.2.26': _DigestSpec('SHA-1', crypto.sha1),
    '2.16.840.1.101.3.4.2.4': _DigestSpec('SHA-224', crypto.sha224),
    '2.16.840.1.101.3.4.2.1': _DigestSpec('SHA-256', crypto.sha256),
    '2.16.840.1.101.3.4.2.2': _DigestSpec('SHA-384', crypto.sha384),
    '2.16.840.1.101.3.4.2.3': _DigestSpec('SHA-512', crypto.sha512),
  };

  static const Set<String> _supportedEcCurves = <String>{
    '1.2.840.10045.3.1.7', // prime256v1 / P-256
    '1.3.132.0.33', // secp224r1 / P-224
    '1.3.132.0.34', // secp384r1 / P-384
    '1.3.132.0.35', // secp521r1 / P-521
    '1.3.132.0.10', // secp256k1
  };

  static const Map<String, String> _ecCurveNames = <String, String>{
    '1.2.840.10045.3.1.7': 'P-256 (prime256v1)',
    '1.3.132.0.33': 'P-224 (secp224r1)',
    '1.3.132.0.34': 'P-384 (secp384r1)',
    '1.3.132.0.35': 'P-521 (secp521r1)',
    '1.3.132.0.10': 'secp256k1',
  };

  static const Map<String, String> _dnKeys = <String, String>{
    '2.5.4.3': 'CN',
    '2.5.4.6': 'C',
    '2.5.4.7': 'L',
    '2.5.4.8': 'ST',
    '2.5.4.9': 'street',
    '2.5.4.10': 'O',
    '2.5.4.11': 'OU',
    '2.5.4.12': 'T',
    '2.5.4.4': 'SN',
    '2.5.4.42': 'GN',
    '1.2.840.113549.1.9.1': 'email',
    '1.2.643.3.131.1.1': 'INN',
    '1.2.643.100.1': 'OGRN',
    '1.2.643.100.3': 'SNILS',
    '1.2.643.100.5': 'OGRNIP',
    '0.9.2342.19200300.100.1.25': 'DC',
  };

  /// Декодирует PEM-блок (любой метки `-----BEGIN …-----`) в DER или возвращает DER копией.
  ///
  /// Бросает [FormatException], если PEM-разметка повреждена или base64 не декодируется.
  static Uint8List decodePemOrDer(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const FormatException('Пустые данные: ожидался DER или PEM.');
    }
    var data = bytes;
    if (data.length >= 3 &&
        data[0] == 0xEF &&
        data[1] == 0xBB &&
        data[2] == 0xBF) {
      data = Uint8List.sublistView(data, 3);
    }
    var start = 0;
    while (start < data.length && _isWhitespace(data[start])) {
      start++;
    }
    if (start >= data.length || data[start] != 0x2D) {
      // Не начинается с '-' — это не PEM, возвращаем DER без изменений.
      return Uint8List.fromList(data);
    }
    final text = latin1.decode(data, allowInvalid: true);
    final beginIndex = text.indexOf('-----BEGIN ');
    if (beginIndex < 0) {
      return Uint8List.fromList(data);
    }
    final beginLineEnd = text.indexOf('\n', beginIndex);
    if (beginLineEnd < 0) {
      throw const FormatException(
        'Некорректный PEM: отсутствует перевод строки после заголовка.',
      );
    }
    final beginLine = text.substring(beginIndex, beginLineEnd).trim();
    if (!beginLine.endsWith('-----')) {
      throw const FormatException(
        'Некорректный PEM: повреждён заголовок блока.',
      );
    }
    final label = beginLine.substring(
      '-----BEGIN '.length,
      beginLine.length - 5,
    );
    final endMarker = '-----END $label-----';
    final endIndex = text.indexOf(endMarker, beginLineEnd);
    if (endIndex < 0) {
      throw const FormatException(
        'Некорректный PEM: отсутствует завершающий маркер блока.',
      );
    }
    final body = text.substring(beginLineEnd + 1, endIndex);
    final cleaned = body.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) {
      throw const FormatException('Некорректный PEM: пустое содержимое блока.');
    }
    try {
      return Uint8List.fromList(base64Decode(cleaned));
    } on FormatException catch (error) {
      throw FormatException('Некорректный PEM: ${error.message}');
    }
  }

  /// Разбирает X.509-сертификат из DER или PEM.
  ///
  /// Бросает [FormatException], если данные не являются корректным сертификатом.
  static CmsCertificate parseCertificate(Uint8List certDerOrPem) {
    final decoded = decodePemOrDer(certDerOrPem);
    return _withFormatGuard('сертификат X.509', () {
      final der = _prepareDer(decoded, what: 'сертификат X.509');
      return _parseCertificateDer(der).certificate;
    });
  }

  /// Инспектирует CMS SignedData (PKCS#7) и проверяет подписи.
  ///
  /// [cmsBytes] — DER или PEM CMS (хвостовые нули после DER допускаются).
  /// [detachedContent] — содержимое документа для отсоединённой подписи; для attached CMS
  /// игнорируется, так как используется встроенный eContent.
  ///
  /// Если входные данные не являются ASN.1-структурой ContentInfo (мусор, усечение),
  /// бросается [FormatException]. Если ContentInfo корректен, но тип содержимого не
  /// SignedData, возвращается результат с одним подписантом в статусе `error`
  /// (`Файл не является CMS SignedData…`). Ошибки внутри отдельных SignerInfo не
  /// прерывают инспекцию: соответствующий подписант получает статус `error`/`unsupported`.
  static CmsInspectionResult inspect({
    required Uint8List cmsBytes,
    Uint8List? detachedContent,
  }) {
    final decoded = decodePemOrDer(cmsBytes);
    return _withFormatGuard('CMS/PKCS#7', () {
      final raw = _prepareDer(decoded, what: 'CMS/PKCS#7');
      return _inspectDer(raw, detachedContent);
    });
  }

  /// Инспектирует подпись, встроенную в PDF: содержимое собирается из диапазонов
  /// `/ByteRange` файла [fullFile], CMS берётся из `/Contents` ([cmsContents], хвостовые
  /// нули допускаются). Просто вызывает [inspect] с отсоединённым содержимым.
  static CmsInspectionResult inspectDetachedRanges({
    required Uint8List fullFile,
    required List<int> byteRanges,
    required Uint8List cmsContents,
  }) {
    if (byteRanges.isEmpty || byteRanges.length.isOdd) {
      throw const FormatException(
        'Некорректный список диапазонов ByteRange: ожидается чётное число элементов '
        '(смещение, длина).',
      );
    }
    final builder = BytesBuilder(copy: false);
    for (var i = 0; i < byteRanges.length; i += 2) {
      final offset = byteRanges[i];
      final length = byteRanges[i + 1];
      if (offset < 0 ||
          length < 0 ||
          offset > fullFile.length ||
          length > fullFile.length - offset) {
        throw FormatException(
          'Диапазон ByteRange [$offset, $length] выходит за границы файла '
          '(${fullFile.length} байт).',
        );
      }
      builder.add(Uint8List.sublistView(fullFile, offset, offset + length));
    }
    return inspect(cmsBytes: cmsContents, detachedContent: builder.takeBytes());
  }

  static CmsInspectionResult _inspectDer(
    Uint8List raw,
    Uint8List? detachedContent,
  ) {
    final root = _readElement(raw, 'ContentInfo');
    if (root.tag != 0x30) {
      throw const FormatException(
        'CMS/PKCS#7: ContentInfo должен быть последовательностью.',
      );
    }
    final rootElements = _splitDerElements(root.value, what: 'ContentInfo');
    if (rootElements.length < 2) {
      throw const FormatException(
        'CMS/PKCS#7: ContentInfo содержит менее двух полей.',
      );
    }
    final contentTypeOid = _readOidSlice(
      rootElements[0],
      'ContentInfo.contentType',
    );
    if (contentTypeOid != _signedDataOid) {
      return CmsInspectionResult(
        detached: false,
        contentTypeOid: contentTypeOid,
        certificateCount: 0,
        certificates: const <CmsCertificate>[],
        signers: <CmsSignerResult>[
          CmsSignerResult(
            index: 0,
            status: 'error',
            error:
                'Файл не является CMS SignedData (тип содержимого: $contentTypeOid).',
          ),
        ],
      );
    }
    final wrapper = _readElement(
      rootElements[1],
      'CMS/PKCS#7: контейнер SignedData',
    );
    if (wrapper.tag != 0xA0) {
      throw const FormatException(
        'CMS/PKCS#7: ожидался явный контейнер [0] с SignedData.',
      );
    }
    final signedDataElement = _readElement(wrapper.value, 'SignedData');
    if (signedDataElement.tag != 0x30) {
      throw const FormatException(
        'CMS/PKCS#7: SignedData должен быть последовательностью.',
      );
    }
    final signedData = _splitDerElements(
      signedDataElement.value,
      what: 'SignedData',
    );
    if (signedData.length < 4) {
      throw const FormatException(
        'CMS/PKCS#7: SignedData повреждён (недостаточно полей).',
      );
    }
    if (_readElement(signedData[0], 'SignedData.version').tag != 0x02) {
      throw const FormatException('CMS/PKCS#7: отсутствует версия SignedData.');
    }
    if (_readElement(signedData[1], 'SignedData.digestAlgorithms').tag !=
        0x31) {
      throw const FormatException(
        'CMS/PKCS#7: digestAlgorithms должен быть SET.',
      );
    }
    final encap = _readElement(signedData[2], 'encapContentInfo');
    if (encap.tag != 0x30) {
      throw const FormatException('CMS/PKCS#7: encapContentInfo повреждён.');
    }
    final encapElements = _splitDerElements(
      encap.value,
      what: 'encapContentInfo',
    );
    if (encapElements.isEmpty) {
      throw const FormatException('CMS/PKCS#7: encapContentInfo пуст.');
    }
    final eContentTypeOid = _readOidSlice(encapElements[0], 'eContentType');
    Uint8List? eContent;
    if (encapElements.length > 1) {
      final eContentWrapper = _readElement(
        encapElements[1],
        'eContent wrapper',
      );
      if (eContentWrapper.tag != 0xA0) {
        throw const FormatException(
          'CMS/PKCS#7: eContent должен находиться в [0] EXPLICIT.',
        );
      }
      final inner = _readElement(eContentWrapper.value, 'eContent');
      eContent = _extractOctetString(inner, what: 'CMS/PKCS#7: eContent');
    }

    _DerElement? certificatesObj;
    _DerElement? signerInfosObj;
    for (var i = 3; i < signedData.length; i++) {
      final element = _readElement(signedData[i], 'SignedData');
      if (element.tag == 0xA0) {
        certificatesObj ??= element;
      } else if (element.tag == 0xA1) {
        // CRLs не используются при проверке подписи.
        continue;
      } else if (element.tag == 0x31) {
        signerInfosObj = element;
      }
    }

    var parsedCertificates = const <_ParsedCertificate>[];
    if (certificatesObj != null) {
      parsedCertificates = _parseCertificateSet(certificatesObj.value);
    }
    final certificates = List<CmsCertificate>.unmodifiable(
      parsedCertificates.map((entry) => entry.certificate),
    );

    final signers = <CmsSignerResult>[];
    if (signerInfosObj == null) {
      signers.add(
        const CmsSignerResult(
          index: 0,
          status: 'error',
          error: 'CMS/PKCS#7: отсутствует поле signerInfos.',
        ),
      );
    } else {
      var signerSlices = const <Uint8List>[];
      try {
        signerSlices = _splitDerElements(
          signerInfosObj.value,
          what: 'signerInfos',
        );
      } on FormatException catch (error) {
        signers.add(
          CmsSignerResult(
            index: 0,
            status: 'error',
            error:
                'CMS/PKCS#7: повреждён набор signerInfos (${error.message}).',
          ),
        );
      }
      for (var i = 0; i < signerSlices.length; i++) {
        signers.add(
          _inspectSigner(
            index: i,
            signerDer: signerSlices[i],
            certificates: parsedCertificates,
            eContent: eContent,
            detachedContent: detachedContent,
            eContentTypeOid: eContentTypeOid,
          ),
        );
      }
    }

    return CmsInspectionResult(
      detached: eContent == null,
      contentTypeOid: eContentTypeOid,
      certificateCount: certificates.length,
      certificates: certificates,
      signers: List<CmsSignerResult>.unmodifiable(signers),
    );
  }

  static CmsSignerResult _inspectSigner({
    required int index,
    required Uint8List signerDer,
    required List<_ParsedCertificate> certificates,
    required Uint8List? eContent,
    required Uint8List? detachedContent,
    required String eContentTypeOid,
  }) {
    try {
      return _inspectSignerImpl(
        index: index,
        signerDer: signerDer,
        certificates: certificates,
        eContent: eContent,
        detachedContent: detachedContent,
        eContentTypeOid: eContentTypeOid,
      );
    } on FormatException catch (error) {
      return CmsSignerResult(
        index: index,
        status: 'error',
        error: error.message,
      );
    } catch (error) {
      return CmsSignerResult(
        index: index,
        status: 'error',
        error: 'Ошибка разбора SignerInfo: $error',
      );
    }
  }

  static CmsSignerResult _inspectSignerImpl({
    required int index,
    required Uint8List signerDer,
    required List<_ParsedCertificate> certificates,
    required Uint8List? eContent,
    required Uint8List? detachedContent,
    required String eContentTypeOid,
  }) {
    final root = _readElement(signerDer, 'SignerInfo');
    if (root.tag != 0x30) {
      throw const FormatException('SignerInfo: ожидалась последовательность.');
    }
    final elements = _splitDerElements(root.value, what: 'SignerInfo');
    if (elements.length < 5) {
      throw const FormatException('SignerInfo: недостаточно полей.');
    }
    var cursor = 0;
    _readIntegerSlice(elements[cursor++], 'SignerInfo.version');
    final sidElement = _readElement(elements[cursor++], 'SignerInfo.sid');

    Uint8List? sidIssuerDer;
    Map<String, List<String>>? sidIssuerName;
    BigInt? sidSerial;
    Uint8List? sidSki;
    if (sidElement.tag == 0x30) {
      final sidElements = _splitDerElements(
        sidElement.value,
        what: 'issuerAndSerialNumber',
      );
      if (sidElements.length != 2) {
        throw const FormatException(
          'SignerInfo: некорректный issuerAndSerialNumber.',
        );
      }
      final issuerElement = _readElement(
        sidElements[0],
        'issuerAndSerialNumber.issuer',
      );
      if (issuerElement.tag != 0x30) {
        throw const FormatException(
          'SignerInfo: issuer в issuerAndSerialNumber повреждён.',
        );
      }
      sidIssuerDer = Uint8List.fromList(issuerElement.encoded);
      sidIssuerName = _parseName(issuerElement, 'issuerAndSerialNumber.issuer');
      sidSerial = _readIntegerSlice(
        sidElements[1],
        'issuerAndSerialNumber.serialNumber',
      );
    } else if (sidElement.tag == 0x80) {
      sidSki = Uint8List.fromList(sidElement.value);
    } else {
      throw FormatException(
        'SignerInfo: неподдерживаемый идентификатор подписанта '
        '(тег 0x${sidElement.tag.toRadixString(16)}).',
      );
    }

    final digestAlgorithm = _parseAlgorithmIdentifier(
      elements[cursor++],
      'digestAlgorithm',
    );
    _DerElement? signedAttrsElement;
    if (cursor < elements.length && elements[cursor][0] == 0xA0) {
      signedAttrsElement = _readElement(elements[cursor++], 'signedAttrs');
    }
    final signatureAlgorithm = _parseAlgorithmIdentifier(
      elements[cursor++],
      'signatureAlgorithm',
    );
    if (cursor >= elements.length) {
      throw const FormatException('SignerInfo: отсутствует значение подписи.');
    }
    final signatureElement = _readElement(
      elements[cursor++],
      'SignerInfo.signature',
    );
    final signature = _extractOctetString(
      signatureElement,
      what: 'SignerInfo.signature',
    );
    // Необязательные unsignedAttrs [1] (метки времени и т. п.) не влияют на проверку.

    final digestSpec = _digests[digestAlgorithm.oid];
    final digestName = _digestDisplayName(digestAlgorithm.oid);
    final signatureResolution = _resolveSignatureAlgorithm(
      signatureAlgorithm,
      digestSpec,
    );
    final signatureName = signatureResolution.displayName;

    final lookup = _findCertificate(
      certificates: certificates,
      sidIssuerDer: sidIssuerDer,
      sidIssuerName: sidIssuerName,
      sidSerial: sidSerial,
      sidSki: sidSki,
    );
    final matched = lookup.certificate;
    final certificateIndex = lookup.index;

    CmsSignerResult buildResult({
      required String status,
      bool? contentDigestValid,
      bool? signatureValid,
      String? error,
    }) {
      final certificate = matched?.certificate;
      return CmsSignerResult(
        index: index,
        commonName: certificate?.commonName,
        organization: certificate?.organization,
        inn: certificate?.inn,
        ogrn: certificate?.ogrn,
        snils: certificate?.snils,
        email: certificate?.email,
        serialHex: certificate?.serialHex,
        notBefore: certificate?.notBefore,
        notAfter: certificate?.notAfter,
        digestAlgorithm: digestName,
        signatureAlgorithm: signatureName,
        status: status,
        contentDigestValid: contentDigestValid,
        signatureValid: signatureValid,
        error: error,
        certificateIndex: certificateIndex,
      );
    }

    if (digestSpec == null || signatureResolution.spec == null) {
      final reason = digestSpec == null
          ? 'Неподдерживаемый алгоритм хеширования: $digestName.'
          : signatureResolution.unsupportedReason ??
                'Неподдерживаемый алгоритм подписи: $signatureName.';
      return buildResult(status: 'unsupported', error: reason);
    }
    if (matched == null) {
      return buildResult(
        status: 'no-certificate',
        error: 'Сертификат подписанта не найден в CMS (issuer/serial или subjectKeyIdentifier).',
      );
    }

    Uint8List? content;
    if (eContent != null) {
      content = eContent;
    } else if (detachedContent != null) {
      content = detachedContent;
    }
    if (content == null) {
      return buildResult(
        status: 'no-content',
        error: 'Не передано содержимое документа для проверки отсоединённой подписи.',
      );
    }

    Uint8List? signedAttrsSorted;
    Uint8List? signedAttrsRaw;
    Uint8List? messageDigest;
    var contentTypeValid = true;
    if (signedAttrsElement != null) {
      final attributeSlices = _splitDerElements(
        signedAttrsElement.value,
        what: 'signedAttrs',
      );
      final encodings = <Uint8List>[];
      for (final slice in attributeSlices) {
        final attribute = _readElement(slice, 'атрибут signedAttrs');
        if (attribute.tag != 0x30) {
          throw const FormatException(
            'Атрибут signedAttrs: ожидалась последовательность.',
          );
        }
        final fields = _splitDerElements(
          attribute.value,
          what: 'атрибут signedAttrs',
        );
        if (fields.length < 2) {
          throw const FormatException(
            'Атрибут signedAttrs: недостаточно полей.',
          );
        }
        final typeOid = _readOidSlice(fields[0], 'атрибут signedAttrs.type');
        final valuesElement = _readElement(
          fields[1],
          'значения атрибута signedAttrs',
        );
        if (valuesElement.tag != 0x31) {
          throw const FormatException(
            'Атрибут signedAttrs: значения должны быть SET.',
          );
        }
        final valueSlices = _splitDerElements(
          valuesElement.value,
          what: 'значения атрибута signedAttrs',
        );
        if (typeOid == _messageDigestAttrOid) {
          if (valueSlices.length != 1) {
            throw const FormatException(
              'Атрибут messageDigest должен содержать ровно один OCTET STRING.',
            );
          }
          messageDigest = _extractOctetString(
            _readElement(valueSlices.first, 'messageDigest'),
            what: 'messageDigest',
          );
        } else if (typeOid == _contentTypeAttrOid) {
          if (valueSlices.isEmpty) {
            throw const FormatException(
              'Атрибут contentType не содержит значения.',
            );
          }
          if (_readOidSlice(valueSlices.first, 'contentType') !=
              eContentTypeOid) {
            contentTypeValid = false;
          }
        }
        encodings.add(Uint8List.fromList(slice));
      }
      signedAttrsSorted = _encodeSetOf(encodings);
      signedAttrsRaw = _encodeTlv(0x31, signedAttrsElement.value);
    }

    final computedDigest = Uint8List.fromList(
      digestSpec.hash.convert(content).bytes,
    );
    bool? contentDigestValid;
    if (signedAttrsElement != null) {
      contentDigestValid =
          messageDigest != null && _bytesEqual(messageDigest, computedDigest);
    }

    final sigSpec = signatureResolution.spec!;
    final verificationVariants = <Uint8List>[];
    if (signedAttrsElement != null) {
      verificationVariants.add(signedAttrsSorted!);
      if (!_bytesEqual(signedAttrsSorted, signedAttrsRaw!)) {
        verificationVariants.add(signedAttrsRaw);
      }
    } else {
      verificationVariants.add(content);
    }

    var signatureValid = false;
    String? verificationError;
    for (final variant in verificationVariants) {
      final outcome = _verifySignature(
        certificate: matched,
        spec: sigSpec,
        data: variant,
        signature: signature,
      );
      if (outcome.ok) {
        signatureValid = true;
        verificationError = null;
        break;
      }
      verificationError ??= outcome.error;
    }

    final problems = <String>[];
    if (!contentTypeValid) {
      problems.add('атрибут contentType не совпадает с типом содержимого');
    }
    if (signedAttrsElement != null) {
      if (messageDigest == null) {
        problems.add('отсутствует атрибут messageDigest');
      } else if (contentDigestValid == false) {
        problems.add('хеш содержимого не совпадает с messageDigest');
      }
    }
    if (!signatureValid) {
      problems.add(
        verificationError == null
            ? 'подпись не соответствует сертификату подписанта'
            : 'подпись не соответствует сертификату подписанта ($verificationError)',
      );
    }
    if (problems.isEmpty) {
      return buildResult(
        status: 'valid',
        contentDigestValid: contentDigestValid,
        signatureValid: true,
      );
    }
    return buildResult(
      status: 'invalid',
      contentDigestValid: contentDigestValid,
      signatureValid: signatureValid,
      error: 'Проверка ЭП не пройдена: ${problems.join('; ')}.',
    );
  }

  static _CertificateLookup _findCertificate({
    required List<_ParsedCertificate> certificates,
    required Uint8List? sidIssuerDer,
    required Map<String, List<String>>? sidIssuerName,
    required BigInt? sidSerial,
    required Uint8List? sidSki,
  }) {
    if (sidSki != null) {
      for (var i = 0; i < certificates.length; i++) {
        final candidate = certificates[i];
        final ski = candidate.subjectKeyIdentifier;
        if (ski != null && _bytesEqual(ski, sidSki)) {
          return _CertificateLookup(i, candidate);
        }
      }
      for (var i = 0; i < certificates.length; i++) {
        final candidate = certificates[i];
        if (_bytesEqual(candidate.computedSubjectKeyIdentifier, sidSki)) {
          return _CertificateLookup(i, candidate);
        }
      }
      return const _CertificateLookup(null, null);
    }
    if (sidIssuerDer != null && sidSerial != null) {
      for (var i = 0; i < certificates.length; i++) {
        final candidate = certificates[i];
        if (candidate.serial == sidSerial &&
            _bytesEqual(candidate.issuerDer, sidIssuerDer)) {
          return _CertificateLookup(i, candidate);
        }
      }
      if (sidIssuerName != null) {
        for (var i = 0; i < certificates.length; i++) {
          final candidate = certificates[i];
          if (candidate.serial == sidSerial &&
              _dnEquals(candidate.certificate.issuer, sidIssuerName)) {
            return _CertificateLookup(i, candidate);
          }
        }
      }
    }
    return const _CertificateLookup(null, null);
  }

  static ({bool ok, String? error}) _verifySignature({
    required _ParsedCertificate certificate,
    required _SignatureSpec spec,
    required Uint8List data,
    required Uint8List signature,
  }) {
    try {
      switch (spec.kind) {
        case _SignatureKind.rsaPkcs1:
          if (certificate.keyAlgorithmOid != _rsaEncryptionOid &&
              certificate.keyAlgorithmOid != _rsaPssOid) {
            return (
              ok: false,
              error: 'сертификат содержит ключ, отличный от RSA',
            );
          }
          final publicKey = CryptoUtils.rsaPublicKeyFromDERBytes(
            certificate.certificate.spkiDer,
          );
          final ok = CryptoUtils.rsaVerify(
            publicKey,
            data,
            signature,
            algorithm: '${spec.digest.name}/RSA',
          );
          return (
            ok: ok,
            error: ok ? null : 'проверка RSA PKCS#1 v1.5 не пройдена',
          );
        case _SignatureKind.rsaPss:
          if (certificate.keyAlgorithmOid != _rsaEncryptionOid &&
              certificate.keyAlgorithmOid != _rsaPssOid) {
            return (
              ok: false,
              error: 'сертификат содержит ключ, отличный от RSA',
            );
          }
          final publicKey = CryptoUtils.rsaPublicKeyFromDERBytes(
            certificate.certificate.spkiDer,
          );
          final ok = CryptoUtils.rsaPssVerify(
            publicKey,
            data,
            signature,
            spec.pssSaltLength ?? 20,
            algorithm: '${spec.digest.name}/PSS',
          );
          return (ok: ok, error: ok ? null : 'проверка RSA-PSS не пройдена');
        case _SignatureKind.ecdsa:
          if (certificate.keyAlgorithmOid != _ecPublicKeyOid) {
            return (
              ok: false,
              error: 'сертификат содержит ключ, отличный от ECDSA',
            );
          }
          final curveOid = certificate.keyParameterOid;
          if (curveOid == null || !_supportedEcCurves.contains(curveOid)) {
            return (
              ok: false,
              error:
                  'кривая открытого ключа не поддерживается (${curveOid ?? 'не задана'})',
            );
          }
          final publicKey = CryptoUtils.ecPublicKeyFromDerBytes(
            certificate.certificate.spkiDer,
          );
          final ecSignature = CryptoUtils.ecSignatureFromDerBytes(signature);
          final ok = CryptoUtils.ecVerify(
            publicKey,
            data,
            ecSignature,
            algorithm: '${spec.digest.name}/ECDSA',
          );
          return (ok: ok, error: ok ? null : 'проверка ECDSA не пройдена');
      }
    } catch (error) {
      return (ok: false, error: 'ошибка криптопроверки ($error)');
    }
  }

  static _SignatureResolution _resolveSignatureAlgorithm(
    _AlgorithmIdentifier algorithm,
    _DigestSpec? signerDigest,
  ) {
    final oid = algorithm.oid;
    final displayName = _signatureDisplayName(oid);
    switch (oid) {
      case _rsaEncryptionOid:
        return _resolveKeyBoundSignature(
          kind: _SignatureKind.rsaPkcs1,
          name: displayName,
          digest: signerDigest,
        );
      case '1.2.840.113549.1.1.5':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.rsaPkcs1,
          name: displayName,
          digestOid: _sha1Oid,
        );
      case '1.2.840.113549.1.1.14':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.rsaPkcs1,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.4',
        );
      case '1.2.840.113549.1.1.11':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.rsaPkcs1,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.1',
        );
      case '1.2.840.113549.1.1.12':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.rsaPkcs1,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.2',
        );
      case '1.2.840.113549.1.1.13':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.rsaPkcs1,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.3',
        );
      case _rsaPssOid:
        return _resolveRsaPss(algorithm, displayName);
      case _ecPublicKeyOid:
        return _resolveKeyBoundSignature(
          kind: _SignatureKind.ecdsa,
          name: displayName,
          digest: signerDigest,
        );
      case '1.2.840.10045.4.1':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.ecdsa,
          name: displayName,
          digestOid: _sha1Oid,
        );
      case '1.2.840.10045.4.3.1':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.ecdsa,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.4',
        );
      case '1.2.840.10045.4.3.2':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.ecdsa,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.1',
        );
      case '1.2.840.10045.4.3.3':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.ecdsa,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.2',
        );
      case '1.2.840.10045.4.3.4':
        return _resolveFixedDigestSignature(
          kind: _SignatureKind.ecdsa,
          name: displayName,
          digestOid: '2.16.840.1.101.3.4.2.3',
        );
      default:
        return _SignatureResolution.unsupported(
          displayName: displayName,
          reason: 'Неподдерживаемый алгоритм подписи: $displayName.',
        );
    }
  }

  static _SignatureResolution _resolveFixedDigestSignature({
    required _SignatureKind kind,
    required String name,
    required String digestOid,
  }) {
    final digest = _digests[digestOid];
    if (digest == null) {
      return _SignatureResolution.unsupported(
        displayName: name,
        reason:
            'Неподдерживаемый алгоритм хеширования: ${_digestDisplayName(digestOid)}.',
      );
    }
    return _SignatureResolution(
      spec: _SignatureSpec(kind: kind, digest: digest, name: name),
      displayName: name,
    );
  }

  static _SignatureResolution _resolveKeyBoundSignature({
    required _SignatureKind kind,
    required String name,
    required _DigestSpec? digest,
  }) {
    if (digest == null) {
      return _SignatureResolution.unsupported(
        displayName: name,
        reason: 'Неподдерживаемый алгоритм хеширования подписанта.',
      );
    }
    return _SignatureResolution(
      spec: _SignatureSpec(kind: kind, digest: digest, name: name),
      displayName: name,
    );
  }

  static _SignatureResolution _resolveRsaPss(
    _AlgorithmIdentifier algorithm,
    String displayName,
  ) {
    var hashOid = _sha1Oid;
    var mgfOid = _mgf1Oid;
    var mgfHashOid = _sha1Oid;
    var saltLength = 20;
    var trailerField = 1;
    final params = algorithm.parameters;
    if (params != null) {
      final paramsElement = _readElement(params, 'RSA-PSS параметры');
      if (paramsElement.tag != 0x05) {
        if (paramsElement.tag != 0x30) {
          return _SignatureResolution.unsupported(
            displayName: displayName,
            reason: 'RSA-PSS: некорректные параметры алгоритма.',
          );
        }
        for (final fieldSlice in _splitDerElements(
          paramsElement.value,
          what: 'RSA-PSS параметры',
        )) {
          final field = _readElement(fieldSlice, 'RSA-PSS параметр');
          switch (field.tag) {
            case 0xA0:
              hashOid = _parseAlgorithmIdentifier(
                field.value,
                'RSA-PSS hashAlgorithm',
              ).oid;
              break;
            case 0xA1:
              final mgfAlgorithm = _parseAlgorithmIdentifier(
                field.value,
                'RSA-PSS maskGenAlgorithm',
              );
              mgfOid = mgfAlgorithm.oid;
              final mgfParams = mgfAlgorithm.parameters;
              if (mgfParams != null) {
                final mgfParamsElement = _readElement(
                  mgfParams,
                  'RSA-PSS MGF1 параметры',
                );
                if (mgfParamsElement.tag != 0x30) {
                  return _SignatureResolution.unsupported(
                    displayName: displayName,
                    reason: 'RSA-PSS: некорректные параметры MGF1.',
                  );
                }
                final mgfParts = _splitDerElements(
                  mgfParamsElement.value,
                  what: 'RSA-PSS MGF1 параметры',
                );
                if (mgfParts.isEmpty) {
                  return _SignatureResolution.unsupported(
                    displayName: displayName,
                    reason: 'RSA-PSS: пустые параметры MGF1.',
                  );
                }
                mgfHashOid = _readOidSlice(mgfParts[0], 'RSA-PSS MGF1 hash');
              }
              break;
            case 0xA2:
              final saltValue = _readIntegerSlice(
                field.value,
                'RSA-PSS saltLength',
              );
              if (saltValue.isNegative || saltValue > BigInt.from(4096)) {
                return _SignatureResolution.unsupported(
                  displayName: displayName,
                  reason: 'RSA-PSS: недопустимая длина соли.',
                );
              }
              saltLength = saltValue.toInt();
              break;
            case 0xA3:
              final trailerValue = _readIntegerSlice(
                field.value,
                'RSA-PSS trailerField',
              );
              if (trailerValue.isNegative || trailerValue > BigInt.from(255)) {
                return _SignatureResolution.unsupported(
                  displayName: displayName,
                  reason: 'RSA-PSS: недопустимое значение trailerField.',
                );
              }
              trailerField = trailerValue.toInt();
              break;
            default:
              break;
          }
        }
      }
    }
    if (trailerField != 1) {
      return _SignatureResolution.unsupported(
        displayName: displayName,
        reason: 'RSA-PSS: trailerField $trailerField не поддерживается.',
      );
    }
    if (mgfOid != _mgf1Oid) {
      return _SignatureResolution.unsupported(
        displayName: displayName,
        reason: 'RSA-PSS: маскирующая функция $mgfOid не поддерживается.',
      );
    }
    final digest = _digests[hashOid];
    if (digest == null) {
      return _SignatureResolution.unsupported(
        displayName: displayName,
        reason:
            'RSA-PSS: неподдерживаемый алгоритм хеширования ${_digestDisplayName(hashOid)}.',
      );
    }
    if (mgfHashOid != hashOid) {
      return _SignatureResolution.unsupported(
        displayName: displayName,
        reason:
            'RSA-PSS: разные хеши для содержимого и MGF1 не поддерживаются.',
      );
    }
    return _SignatureResolution(
      spec: _SignatureSpec(
        kind: _SignatureKind.rsaPss,
        digest: digest,
        name: displayName,
        pssSaltLength: saltLength,
      ),
      displayName: displayName,
    );
  }

  static String _digestDisplayName(String oid) {
    final spec = _digests[oid];
    if (spec != null) {
      return spec.name;
    }
    switch (oid) {
      case '1.2.643.7.1.1.2.2':
        return 'ГОСТ Р 34.11-2012 (256 бит)';
      case '1.2.643.7.1.1.2.3':
        return 'ГОСТ Р 34.11-2012 (512 бит)';
      case '1.2.643.2.2.9':
        return 'ГОСТ Р 34.11-94';
      default:
        return 'OID $oid';
    }
  }

  static String _signatureDisplayName(String oid) {
    switch (oid) {
      case _rsaEncryptionOid:
      case '1.2.840.113549.1.1.5':
      case '1.2.840.113549.1.1.14':
      case '1.2.840.113549.1.1.11':
      case '1.2.840.113549.1.1.12':
      case '1.2.840.113549.1.1.13':
        return 'RSA PKCS#1 v1.5';
      case _rsaPssOid:
        return 'RSA-PSS';
      case _ecPublicKeyOid:
      case '1.2.840.10045.4.1':
      case '1.2.840.10045.4.3.1':
      case '1.2.840.10045.4.3.2':
      case '1.2.840.10045.4.3.3':
      case '1.2.840.10045.4.3.4':
        return 'ECDSA';
      case '1.2.643.7.1.1.1.1':
      case '1.2.643.2.2.19':
        return 'ГОСТ Р 34.10-2012 (256 бит)';
      case '1.2.643.7.1.1.1.2':
        return 'ГОСТ Р 34.10-2012 (512 бит)';
      default:
        return 'OID $oid';
    }
  }

  static List<_ParsedCertificate> _parseCertificateSet(Uint8List content) {
    List<Uint8List> slices;
    try {
      slices = _splitDerElements(content, what: 'certificates');
    } on FormatException {
      return const <_ParsedCertificate>[];
    }
    final result = <_ParsedCertificate>[];
    for (final slice in slices) {
      try {
        result.add(_parseCertificateDer(slice));
      } on FormatException {
        // Повреждённый или не-X.509 элемент CertificateChoices пропускаем.
        continue;
      }
    }
    return result;
  }

  static _ParsedCertificate _parseCertificateDer(Uint8List certDer) {
    final root = _readElement(certDer, 'сертификат X.509');
    if (root.tag != 0x30) {
      throw const FormatException(
        'Сертификат X.509: ожидалась последовательность.',
      );
    }
    final certificateElements = _splitDerElements(
      root.value,
      what: 'сертификат X.509',
    );
    if (certificateElements.length < 3) {
      throw const FormatException('Сертификат X.509: недостаточно полей.');
    }
    final tbsElement = _readElement(certificateElements[0], 'tbsCertificate');
    if (tbsElement.tag != 0x30) {
      throw const FormatException(
        'Сертификат X.509: tbsCertificate повреждён.',
      );
    }
    final signatureAlgorithm = _parseAlgorithmIdentifier(
      certificateElements[1],
      'Алгоритм подписи сертификата',
    );
    final signatureValue = _readElement(
      certificateElements[2],
      'signatureValue',
    );
    if (signatureValue.tag != 0x03) {
      throw const FormatException(
        'Сертификат X.509: signatureValue должен быть BIT STRING.',
      );
    }

    final tbs = _splitDerElements(tbsElement.value, what: 'tbsCertificate');
    var cursor = 0;
    if (cursor < tbs.length &&
        _readElement(tbs[cursor], 'tbsCertificate').tag == 0xA0) {
      cursor++; // version [0] EXPLICIT (v3)
    }
    if (cursor + 5 >= tbs.length) {
      throw const FormatException('Сертификат X.509: tbsCertificate обрезан.');
    }
    final serial = _readIntegerSlice(tbs[cursor++], 'serialNumber');
    if (serial.isNegative) {
      throw const FormatException(
        'Сертификат X.509: отрицательный серийный номер.',
      );
    }
    _parseAlgorithmIdentifier(tbs[cursor++], 'Алгоритм подписи tbsCertificate');
    final issuerElement = _readElement(tbs[cursor++], 'issuer');
    if (issuerElement.tag != 0x30) {
      throw const FormatException('Сертификат X.509: issuer повреждён.');
    }
    final issuerDer = Uint8List.fromList(issuerElement.encoded);
    final issuer = _parseName(issuerElement, 'issuer');

    final validityElement = _readElement(tbs[cursor++], 'validity');
    if (validityElement.tag != 0x30) {
      throw const FormatException('Сертификат X.509: validity повреждён.');
    }
    final validityElements = _splitDerElements(
      validityElement.value,
      what: 'validity',
    );
    if (validityElements.length < 2) {
      throw const FormatException(
        'Сертификат X.509: validity не содержит двух дат.',
      );
    }
    final notBefore = _parseTime(
      _readElement(validityElements[0], 'notBefore'),
    );
    final notAfter = _parseTime(_readElement(validityElements[1], 'notAfter'));

    final subjectElement = _readElement(tbs[cursor++], 'subject');
    if (subjectElement.tag != 0x30) {
      throw const FormatException('Сертификат X.509: subject повреждён.');
    }
    final subject = _parseName(subjectElement, 'subject');

    final spkiElement = _readElement(tbs[cursor++], 'subjectPublicKeyInfo');
    if (spkiElement.tag != 0x30) {
      throw const FormatException(
        'Сертификат X.509: subjectPublicKeyInfo повреждён.',
      );
    }
    final spkiElements = _splitDerElements(
      spkiElement.value,
      what: 'subjectPublicKeyInfo',
    );
    if (spkiElements.length < 2) {
      throw const FormatException(
        'Сертификат X.509: subjectPublicKeyInfo обрезан.',
      );
    }
    final keyAlgorithm = _parseAlgorithmIdentifier(
      spkiElements[0],
      'Алгоритм открытого ключа',
    );
    final publicKeyBitsElement = _readElement(
      spkiElements[1],
      'subjectPublicKey',
    );
    if (publicKeyBitsElement.tag != 0x03 ||
        publicKeyBitsElement.value.isEmpty) {
      throw const FormatException(
        'Сертификат X.509: subjectPublicKey должен быть BIT STRING.',
      );
    }
    if (publicKeyBitsElement.value[0] > 7) {
      throw const FormatException(
        'Сертификат X.509: некорректное число неиспользуемых бит ключа.',
      );
    }
    final publicKeyBytes = Uint8List.fromList(
      Uint8List.sublistView(publicKeyBitsElement.value, 1),
    );
    final spkiDer = Uint8List.fromList(spkiElement.encoded);
    final computedSki = Uint8List.fromList(
      crypto.sha1.convert(publicKeyBytes).bytes,
    );

    String? keyParameterOid;
    final keyParams = keyAlgorithm.parameters;
    if (keyParams != null) {
      final paramsElement = _readElement(
        keyParams,
        'Параметры открытого ключа',
      );
      if (paramsElement.tag == 0x06) {
        keyParameterOid = _readOidSlice(keyParams, 'curve OID');
      }
    }
    final publicKeyDescription = _describePublicKey(
      algorithmOid: keyAlgorithm.oid,
      parameterOid: keyParameterOid,
      publicKeyBytes: publicKeyBytes,
    );

    Uint8List? subjectKeyIdentifier;
    for (var i = cursor; i < tbs.length; i++) {
      final element = _readElement(tbs[i], 'tbsCertificate');
      if (element.tag == 0xA3) {
        subjectKeyIdentifier = _extractSubjectKeyIdentifier(element.value);
        break;
      }
    }

    final certDerCopy = Uint8List.fromList(certDer);
    final thumbprint = _hexLower(crypto.sha256.convert(certDerCopy).bytes);
    final certificate = CmsCertificate(
      subject: subject,
      issuer: issuer,
      commonName: _firstValue(subject, 'CN'),
      organization: _firstValue(subject, 'O'),
      inn: _firstValue(subject, 'INN'),
      ogrn: _firstValue(subject, 'OGRN'),
      snils: _firstValue(subject, 'SNILS'),
      email: _firstValue(subject, 'email'),
      serialHex: serial.toRadixString(16).toUpperCase(),
      notBefore: notBefore,
      notAfter: notAfter,
      publicKeyDescription: publicKeyDescription,
      signatureAlgorithmOid: signatureAlgorithm.oid,
      sha256Thumbprint: thumbprint,
      spkiDer: spkiDer,
      certDer: certDerCopy,
    );
    return _ParsedCertificate(
      certificate: certificate,
      issuerDer: issuerDer,
      serial: serial,
      subjectKeyIdentifier: subjectKeyIdentifier,
      computedSubjectKeyIdentifier: computedSki,
      keyAlgorithmOid: keyAlgorithm.oid,
      keyParameterOid: keyParameterOid,
    );
  }

  static Uint8List? _extractSubjectKeyIdentifier(Uint8List explicitExtensions) {
    try {
      final extensionsElement = _readElement(explicitExtensions, 'extensions');
      if (extensionsElement.tag != 0x30) {
        return null;
      }
      for (final extensionSlice in _splitDerElements(
        extensionsElement.value,
        what: 'extensions',
      )) {
        final extension = _readElement(extensionSlice, 'extension');
        if (extension.tag != 0x30) {
          continue;
        }
        final fields = _splitDerElements(extension.value, what: 'extension');
        if (fields.length < 2) {
          continue;
        }
        if (_readOidSlice(fields[0], 'extension.oid') !=
            _subjectKeyIdentifierExtOid) {
          continue;
        }
        final valueElement = _readElement(fields.last, 'extension.value');
        if (valueElement.tag != 0x04) {
          return null;
        }
        final inner = _readElement(valueElement.value, 'subjectKeyIdentifier');
        if (inner.tag != 0x04) {
          return null;
        }
        return Uint8List.fromList(inner.value);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static String _describePublicKey({
    required String algorithmOid,
    required String? parameterOid,
    required Uint8List publicKeyBytes,
  }) {
    if (algorithmOid == _rsaEncryptionOid || algorithmOid == _rsaPssOid) {
      try {
        final rsaSequence = _readElement(publicKeyBytes, 'RSA public key');
        if (rsaSequence.tag == 0x30) {
          final fields = _splitDerElements(
            rsaSequence.value,
            what: 'RSA public key',
          );
          if (fields.length >= 2) {
            final modulus = _readIntegerSlice(fields[0], 'RSA modulus');
            return 'RSA ${modulus.bitLength} бит';
          }
        }
      } on FormatException {
        return 'RSA';
      }
      return 'RSA';
    }
    if (algorithmOid == _ecPublicKeyOid) {
      final curveName = parameterOid == null
          ? 'неизвестная кривая'
          : (_ecCurveNames[parameterOid] ?? 'OID $parameterOid');
      return 'ECDSA $curveName';
    }
    if (algorithmOid == '1.2.643.7.1.1.1.1' ||
        algorithmOid == '1.2.643.2.2.19') {
      return 'ГОСТ Р 34.10-2012 (256 бит)';
    }
    if (algorithmOid == '1.2.643.7.1.1.1.2') {
      return 'ГОСТ Р 34.10-2012 (512 бит)';
    }
    return 'OID $algorithmOid';
  }

  static Map<String, List<String>> _parseName(_DerElement name, String what) {
    if (name.tag != 0x30) {
      throw FormatException('$what: ожидалась последовательность Name.');
    }
    final result = <String, List<String>>{};
    for (final rdnSlice in _splitDerElements(name.value, what: what)) {
      final rdn = _readElement(rdnSlice, what);
      if (rdn.tag != 0x31) {
        continue;
      }
      for (final attributeSlice in _splitDerElements(rdn.value, what: what)) {
        final attribute = _readElement(attributeSlice, what);
        if (attribute.tag != 0x30) {
          continue;
        }
        final fields = _splitDerElements(attribute.value, what: what);
        if (fields.length < 2) {
          continue;
        }
        final oid = _readOidSlice(fields[0], '$what.type');
        final valueElement = _readElement(fields[1], '$what.value');
        final value = _decodeDirectoryString(
          valueElement.tag,
          valueElement.value,
        );
        if (value == null) {
          continue;
        }
        final key = _dnKeys[oid] ?? oid;
        result.putIfAbsent(key, () => <String>[]).add(value);
      }
    }
    return Map<String, List<String>>.unmodifiable(
      result.map(
        (key, values) => MapEntry(key, List<String>.unmodifiable(values)),
      ),
    );
  }

  static String? _firstValue(Map<String, List<String>> name, String key) {
    final values = name[key];
    if (values == null || values.isEmpty) {
      return null;
    }
    return values.first;
  }

  static String? _decodeDirectoryString(int tag, Uint8List bytes) {
    switch (tag) {
      case 0x0C: // UTF8String
      case 0x14: // TeletexString (T61String)
      case 0x1B: // GeneralString
        return _decodeUtf8OrLatin1(bytes);
      case 0x12: // NumericString
      case 0x13: // PrintableString
      case 0x16: // IA5String
      case 0x1A: // VisibleString
        return latin1.decode(bytes, allowInvalid: true);
      case 0x1E: // BMPString
        if (bytes.length.isOdd) {
          return null;
        }
        final units = <int>[];
        for (var i = 0; i < bytes.length; i += 2) {
          units.add((bytes[i] << 8) | bytes[i + 1]);
        }
        return String.fromCharCodes(units);
      case 0x1C: // UniversalString
        if (bytes.length % 4 != 0) {
          return null;
        }
        final runes = <int>[];
        for (var i = 0; i < bytes.length; i += 4) {
          runes.add(
            (bytes[i] << 24) |
                (bytes[i + 1] << 16) |
                (bytes[i + 2] << 8) |
                bytes[i + 3],
          );
        }
        return String.fromCharCodes(runes);
      default:
        return null;
    }
  }

  static String _decodeUtf8OrLatin1(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes, allowInvalid: true);
    }
  }

  static DateTime? _parseTime(_DerElement element) {
    final text = latin1.decode(element.value, allowInvalid: true).trim();
    try {
      if (element.tag == 0x17) {
        // UTCTime: YYMMDDHHMM[SS](Z|±hhmm)?
        final match = RegExp(
          r'^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?(Z|[+-]\d{4})?$',
        ).firstMatch(text);
        if (match == null) {
          return null;
        }
        final yy = int.parse(match.group(1)!);
        final year = yy >= 50 ? 1900 + yy : 2000 + yy;
        return _buildUtcDateTime(
          year: year,
          month: int.parse(match.group(2)!),
          day: int.parse(match.group(3)!),
          hour: int.parse(match.group(4)!),
          minute: int.parse(match.group(5)!),
          second: match.group(6) == null ? 0 : int.parse(match.group(6)!),
          fraction: null,
          zone: match.group(7),
        );
      }
      if (element.tag == 0x18) {
        // GeneralizedTime: YYYYMMDDHHMMSS[.fff](Z|±hhmm)?
        final match = RegExp(
          r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:[.,](\d+))?(Z|[+-]\d{2,4})?$',
        ).firstMatch(text);
        if (match == null) {
          return null;
        }
        return _buildUtcDateTime(
          year: int.parse(match.group(1)!),
          month: int.parse(match.group(2)!),
          day: int.parse(match.group(3)!),
          hour: int.parse(match.group(4)!),
          minute: int.parse(match.group(5)!),
          second: int.parse(match.group(6)!),
          fraction: match.group(7),
          zone: match.group(8),
        );
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static DateTime? _buildUtcDateTime({
    required int year,
    required int month,
    required int day,
    required int hour,
    required int minute,
    required int second,
    required String? fraction,
    required String? zone,
  }) {
    if (year < 1950 ||
        year > 9999 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour > 23 ||
        minute > 59 ||
        second > 60) {
      return null;
    }
    var milliseconds = 0;
    if (fraction != null && fraction.isNotEmpty) {
      final normalized = fraction.length > 3
          ? fraction.substring(0, 3)
          : fraction.padRight(3, '0');
      milliseconds = int.tryParse(normalized) ?? 0;
    }
    final base = DateTime.utc(
      year,
      month,
      day,
      hour,
      minute,
      second,
      milliseconds,
    );
    if (base.year != year || base.month != month || base.day != day) {
      return null;
    }
    if (zone == null || zone == 'Z') {
      return base;
    }
    if (zone.length < 3) {
      return null;
    }
    final sign = zone.startsWith('-') ? -1 : 1;
    final digits = zone.substring(1);
    int offsetHours;
    int offsetMinutes;
    if (digits.length == 4) {
      offsetHours = int.parse(digits.substring(0, 2));
      offsetMinutes = int.parse(digits.substring(2, 4));
    } else if (digits.length == 2) {
      offsetHours = int.parse(digits);
      offsetMinutes = 0;
    } else {
      return null;
    }
    final offset = Duration(hours: offsetHours, minutes: offsetMinutes);
    return base.subtract(offset * sign);
  }

  static _AlgorithmIdentifier _parseAlgorithmIdentifier(
    Uint8List slice,
    String what,
  ) {
    final element = _readElement(slice, what);
    if (element.tag != 0x30) {
      throw FormatException(
        '$what: ожидалась последовательность AlgorithmIdentifier.',
      );
    }
    final parts = _splitDerElements(element.value, what: what);
    if (parts.isEmpty) {
      throw FormatException('$what: AlgorithmIdentifier пуст.');
    }
    final oid = _readOidSlice(parts[0], '$what.algorithm');
    return _AlgorithmIdentifier(oid, parts.length > 1 ? parts[1] : null);
  }

  static BigInt _readIntegerSlice(Uint8List slice, String what) {
    final element = _readElement(slice, what);
    if (element.tag != 0x02) {
      throw FormatException('$what: ожидался INTEGER.');
    }
    final object = _parsePrimitive(slice, what);
    if (object is! ASN1Integer) {
      throw FormatException('$what: ожидался INTEGER.');
    }
    return object.valueAsBigInteger;
  }

  static String _readOidSlice(Uint8List slice, String what) {
    final element = _readElement(slice, what);
    if (element.tag != 0x06) {
      throw FormatException('$what: ожидался OBJECT IDENTIFIER.');
    }
    if (element.headerLength != 2) {
      throw FormatException(
        '$what: OID с длинной формой длины не поддерживается.',
      );
    }
    final object = _parsePrimitive(slice, what);
    if (object is! ASN1ObjectIdentifier) {
      throw FormatException('$what: ожидался OBJECT IDENTIFIER.');
    }
    final identifier = object.identifier;
    if (identifier == null || identifier.isEmpty) {
      throw FormatException('$what: некорректный OBJECT IDENTIFIER.');
    }
    return identifier;
  }

  static ASN1Object _parsePrimitive(Uint8List slice, String what) {
    try {
      final parser = ASN1Parser(slice, relaxedParsing: true);
      final object = parser.nextObject();
      if (parser.hasNext()) {
        throw FormatException('$what: лишние данные после ASN.1-объекта.');
      }
      return object;
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('$what: повреждённая ASN.1-структура ($error).');
    }
  }

  static Uint8List _extractOctetString(
    _DerElement element, {
    required String what,
    int depth = 0,
  }) {
    if (depth > 32) {
      throw FormatException(
        '$what: слишком глубокая вложенность OCTET STRING.',
      );
    }
    if (element.tag == 0x04) {
      return Uint8List.fromList(element.value);
    }
    if (element.tag == 0x24) {
      final builder = BytesBuilder(copy: false);
      for (final slice in _splitDerElements(element.value, what: what)) {
        builder.add(
          _extractOctetString(
            _readElement(slice, what),
            what: what,
            depth: depth + 1,
          ),
        );
      }
      return builder.takeBytes();
    }
    throw FormatException(
      '$what: ожидался OCTET STRING (тег 0x${element.tag.toRadixString(16)}).',
    );
  }

  static _DerElement _readElement(Uint8List bytes, String what) {
    if (bytes.isEmpty) {
      throw FormatException('$what: пустые данные.');
    }
    final (headerLength, contentLength) = _decodeTlvHeader(bytes, 0);
    final end = headerLength + contentLength;
    if (end != bytes.length) {
      throw FormatException(
        '$what: неожиданная длина ASN.1-объекта (ожидалось $end байт, доступно ${bytes.length}).',
      );
    }
    return _DerElement(bytes[0], headerLength, bytes);
  }

  static Uint8List _prepareDer(Uint8List bytes, {required String what}) {
    if (bytes.isEmpty) {
      throw FormatException('$what: пустые данные.');
    }
    final (headerLength, contentLength) = _decodeTlvHeader(bytes, 0);
    final end = headerLength + contentLength;
    if (end < bytes.length) {
      for (var i = end; i < bytes.length; i++) {
        if (bytes[i] != 0) {
          throw FormatException('$what: лишние данные после DER-объекта.');
        }
      }
      return Uint8List.sublistView(bytes, 0, end);
    }
    return bytes;
  }

  static (int headerLength, int contentLength) _decodeTlvHeader(
    Uint8List bytes,
    int offset,
  ) {
    if (offset < 0 || offset >= bytes.length) {
      throw const FormatException('Повреждённые данные DER: отсутствует тег.');
    }
    var position = offset;
    final first = bytes[position++];
    if ((first & 0x1F) == 0x1F) {
      var count = 0;
      while (true) {
        if (position >= bytes.length) {
          throw const FormatException(
            'Повреждённые данные DER: обрезан расширенный тег.',
          );
        }
        final next = bytes[position++];
        count++;
        if (count > 4) {
          throw const FormatException(
            'Повреждённые данные DER: слишком длинный тег.',
          );
        }
        if ((next & 0x80) == 0) {
          break;
        }
      }
    }
    if (position >= bytes.length) {
      throw const FormatException(
        'Повреждённые данные DER: отсутствует длина.',
      );
    }
    final lengthByte = bytes[position++];
    int contentLength;
    if (lengthByte == 0x80) {
      throw const FormatException(
        'BER с неопределённой длиной не поддерживается.',
      );
    }
    if ((lengthByte & 0x80) == 0) {
      contentLength = lengthByte;
    } else {
      final lengthBytes = lengthByte & 0x7F;
      if (lengthBytes > 4) {
        throw const FormatException(
          'Повреждённые данные DER: слишком большая длина.',
        );
      }
      if (position + lengthBytes > bytes.length) {
        throw const FormatException(
          'Повреждённые данные DER: обрезанное поле длины.',
        );
      }
      contentLength = 0;
      for (var i = 0; i < lengthBytes; i++) {
        contentLength = (contentLength << 8) | bytes[position++];
      }
    }
    if (contentLength > bytes.length - position) {
      throw const FormatException(
        'Повреждённые данные DER: длина выходит за границы буфера.',
      );
    }
    return (position - offset, contentLength);
  }

  static List<Uint8List> _splitDerElements(
    Uint8List content, {
    required String what,
  }) {
    final result = <Uint8List>[];
    var offset = 0;
    while (offset < content.length) {
      final (headerLength, contentLength) = _decodeTlvHeader(content, offset);
      final end = offset + headerLength + contentLength;
      result.add(Uint8List.sublistView(content, offset, end));
      offset = end;
    }
    if (offset != content.length) {
      throw FormatException('$what: повреждённое содержимое DER.');
    }
    return result;
  }

  static Uint8List _encodeSetOf(List<Uint8List> encodings) {
    final sorted = List<Uint8List>.from(encodings)..sort(_compareBytes);
    final builder = BytesBuilder(copy: false);
    for (final encoding in sorted) {
      builder.add(encoding);
    }
    return _encodeTlv(0x31, builder.takeBytes());
  }

  static Uint8List _encodeTlv(int tag, List<int> content) {
    final lengthBytes = _encodeDerLength(content.length);
    final result = Uint8List(1 + lengthBytes.length + content.length);
    result[0] = tag;
    result.setRange(1, 1 + lengthBytes.length, lengthBytes);
    result.setRange(1 + lengthBytes.length, result.length, content);
    return result;
  }

  static Uint8List _encodeDerLength(int length) {
    if (length < 0x80) {
      return Uint8List.fromList(<int>[length]);
    }
    final bytes = <int>[];
    var value = length;
    while (value > 0) {
      bytes.insert(0, value & 0xFF);
      value >>= 8;
    }
    return Uint8List.fromList(<int>[0x80 | bytes.length, ...bytes]);
  }

  static int _compareBytes(Uint8List a, Uint8List b) {
    final common = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < common; i++) {
      final diff = a[i] - b[i];
      if (diff != 0) {
        return diff;
      }
    }
    return a.length - b.length;
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  static bool _dnEquals(
    Map<String, List<String>> a,
    Map<String, List<String>> b,
  ) {
    if (a.length != b.length) {
      return false;
    }
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null || other.length != entry.value.length) {
        return false;
      }
      for (var i = 0; i < entry.value.length; i++) {
        if (entry.value[i] != other[i]) {
          return false;
        }
      }
    }
    return true;
  }

  static String _hexLower(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static bool _isWhitespace(int byte) =>
      byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D;

  static T _withFormatGuard<T>(String what, T Function() action) {
    try {
      return action();
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('Не удалось разобрать $what: $error');
    }
  }
}

class _DigestSpec {
  const _DigestSpec(this.name, this.hash);

  final String name;
  final crypto.Hash hash;
}

enum _SignatureKind { rsaPkcs1, rsaPss, ecdsa }

class _SignatureSpec {
  const _SignatureSpec({
    required this.kind,
    required this.digest,
    required this.name,
    this.pssSaltLength,
  });

  final _SignatureKind kind;
  final _DigestSpec digest;
  final String name;
  final int? pssSaltLength;
}

class _SignatureResolution {
  const _SignatureResolution({required this.spec, required this.displayName})
    : unsupportedReason = null;

  const _SignatureResolution.unsupported({
    required this.displayName,
    required String reason,
  }) : spec = null,
       unsupportedReason = reason;

  final _SignatureSpec? spec;
  final String displayName;
  final String? unsupportedReason;
}

class _AlgorithmIdentifier {
  const _AlgorithmIdentifier(this.oid, this.parameters);

  final String oid;

  /// DER-кодировка объекта параметров AlgorithmIdentifier (целиком, с тегом и длиной)
  /// или `null`.
  final Uint8List? parameters;
}

class _ParsedCertificate {
  const _ParsedCertificate({
    required this.certificate,
    required this.issuerDer,
    required this.serial,
    required this.subjectKeyIdentifier,
    required this.computedSubjectKeyIdentifier,
    required this.keyAlgorithmOid,
    required this.keyParameterOid,
  });

  final CmsCertificate certificate;
  final Uint8List issuerDer;
  final BigInt serial;
  final Uint8List? subjectKeyIdentifier;
  final Uint8List computedSubjectKeyIdentifier;
  final String keyAlgorithmOid;
  final String? keyParameterOid;
}

class _CertificateLookup {
  const _CertificateLookup(this.index, this.certificate);

  final int? index;
  final _ParsedCertificate? certificate;
}

class _DerElement {
  _DerElement(this.tag, this.headerLength, this.encoded)
    : value = Uint8List.sublistView(encoded, headerLength);

  /// Первый байт тега (для используемых тегов достаточно 1 байта).
  final int tag;
  final int headerLength;
  final Uint8List encoded;
  final Uint8List value;
}
