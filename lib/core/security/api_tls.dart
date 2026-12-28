import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:pointycastle/asn1.dart' as asn1;

/// Ключи настройки/хранилища для локального самоподписанного TLS.
///
/// Используются и локальным API, и Instant LAN Drop (общий сертификат).
abstract final class ApiTlsKeys {
  /// Настройка в `app_settings`: `'true'` — включён HTTPS.
  static const String enabledSetting = 'api.tlsEnabled';

  /// Ключ в `KeyStore`: JSON сертификата и приватного ключа.
  static const String certificateKey = 'omniforge.api.tlsCertificate';
}

/// Ошибка локального TLS API (генерация/загрузка самоподписанного
/// сертификата, сообщение на русском).
class ApiTlsException implements Exception {
  const ApiTlsException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Локальный самоподписанный сертификат TLS для LAN-режима API.
///
/// Приватный ключ хранится только в защищённом хранилище ОС (`KeyStore`) и
/// никогда не логируется/не экспортируется профилем. Сертификат содержит
/// SAN для DNS-имён (`localhost`) и IP-адресов (loopback + локальные
/// интерфейсы), чтобы мобильные клиенты могли проверить хост.
class ApiTlsCertificate {
  const ApiTlsCertificate({
    required this.certificatePem,
    required this.privateKeyPem,
    required this.fingerprintSha256,
    required this.subjectAltNames,
    required this.notBefore,
    required this.notAfter,
  });

  final String certificatePem;
  final String privateKeyPem;

  /// SHA-256 отпечаток DER-сертификата (hex в нижнем регистре).
  final String fingerprintSha256;

  /// Список SAN в человекочитаемом виде (`DNS:localhost`, `IP:127.0.0.1`).
  final List<String> subjectAltNames;
  final DateTime notBefore;
  final DateTime notAfter;

  bool get isExpired => DateTime.now().toUtc().isAfter(notAfter);

  /// Отпечаток в формате `AA:BB:…` для отображения в UI.
  String get fingerprintColon {
    final hex = fingerprintSha256.toUpperCase();
    final buffer = StringBuffer();
    for (var i = 0; i < hex.length; i += 2) {
      if (i > 0) buffer.write(':');
      buffer.write(hex.substring(i, min(i + 2, hex.length)));
    }
    return buffer.toString();
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'certificate_pem': certificatePem,
    'private_key_pem': privateKeyPem,
    'fingerprint_sha256': fingerprintSha256,
    'subject_alt_names': subjectAltNames,
    'not_before': notBefore.toUtc().toIso8601String(),
    'not_after': notAfter.toUtc().toIso8601String(),
  };

  String toStorageJson() => jsonEncode(toJson());

  static ApiTlsCertificate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final cert = '${raw['certificate_pem'] ?? ''}'.trim();
    final key = '${raw['private_key_pem'] ?? ''}'.trim();
    if (cert.isEmpty || key.isEmpty) return null;
    if (!cert.contains('BEGIN CERTIFICATE') || !key.contains('PRIVATE KEY')) {
      return null;
    }
    final sansRaw = raw['subject_alt_names'];
    final sans = <String>[
      if (sansRaw is List)
        for (final item in sansRaw)
          if ('$item'.trim().isNotEmpty) '$item'.trim(),
    ];
    final notBefore =
        DateTime.tryParse('${raw['not_before'] ?? ''}')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    var notAfter =
        DateTime.tryParse('${raw['not_after'] ?? ''}')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    if (notAfter.isBefore(notBefore)) notAfter = notBefore;
    var fingerprint = '${raw['fingerprint_sha256'] ?? ''}'.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(fingerprint)) {
      final derived = _fingerprintFromPem(cert);
      if (derived == null) return null;
      fingerprint = derived;
    }
    return ApiTlsCertificate(
      certificatePem: cert,
      privateKeyPem: key,
      fingerprintSha256: fingerprint,
      subjectAltNames: List<String>.unmodifiable(sans),
      notBefore: notBefore,
      notAfter: notAfter,
    );
  }

  static ApiTlsCertificate? fromStorageJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    return fromJson(decoded);
  }

  /// Создаёт серверный [SecurityContext] с сертификатом и ключом.
  SecurityContext toServerContext() {
    try {
      return SecurityContext()
        ..useCertificateChainBytes(utf8.encode(certificatePem))
        ..usePrivateKeyBytes(utf8.encode(privateKeyPem));
    } on Object catch (error) {
      throw ApiTlsException(
        'Не удалось загрузить локальный TLS-сертификат: $error',
        cause: error,
      );
    }
  }

  /// Контекст доверия для клиента (проверяет только этот сертификат).
  SecurityContext toClientTrustContext() {
    try {
      return SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificatesBytes(utf8.encode(certificatePem));
    } on Object catch (error) {
      throw ApiTlsException(
        'Не удалось загрузить сертификат доверия: $error',
        cause: error,
      );
    }
  }
}

/// Генерирует самоподписанный X.509 v3 сертификат RSA-2048 с SAN
/// (`DNS`/`IP`) для локального API OmniForge.
///
/// Генерация выполняется в отдельном изоляте, чтобы не блокировать UI.
Future<ApiTlsCertificate> generateApiTlsCertificate({
  List<String> dnsNames = const <String>['localhost'],
  List<String> ipAddresses = const <String>['127.0.0.1', '::1'],
  int validityDays = 825,
  DateTime? notBefore,
  String commonName = 'OmniForge Local API',
  String organization = 'OmniForge',
}) async {
  if (validityDays < 1 || validityDays > 3650) {
    throw ArgumentError.value(
      validityDays,
      'validityDays',
      'Срок действия сертификата должен быть от 1 до 3650 дней.',
    );
  }
  final cleanedDns = <String>[];
  for (final raw in dnsNames) {
    final value = raw.trim();
    if (value.isEmpty) continue;
    if (value.length > 253 || !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(value)) {
      throw ArgumentError.value(raw, 'dnsNames', 'Некорректное DNS-имя SAN.');
    }
    if (!cleanedDns.contains(value)) cleanedDns.add(value);
  }
  final cleanedIps = <String>[];
  for (final raw in ipAddresses) {
    final value = raw.trim();
    if (value.isEmpty) continue;
    final parsed = InternetAddress.tryParse(value);
    if (parsed == null) {
      throw ArgumentError.value(
        raw,
        'ipAddresses',
        'Некорректный IP-адрес для SAN.',
      );
    }
    final normalized = parsed.address;
    if (!cleanedIps.contains(normalized)) cleanedIps.add(normalized);
  }
  if (cleanedDns.isEmpty && cleanedIps.isEmpty) {
    throw ArgumentError(
      'Сертификат должен содержать хотя бы один SAN (DNS или IP).',
    );
  }
  final cn = commonName.trim();
  final org = organization.trim();
  if (cn.isEmpty ||
      cn.length > 64 ||
      !RegExp(r'^[A-Za-z0-9 ._:-]+$').hasMatch(cn)) {
    throw ArgumentError.value(
      commonName,
      'commonName',
      'Некорректное имя сертификата (CN).',
    );
  }
  if (org.isEmpty ||
      org.length > 64 ||
      !RegExp(r'^[A-Za-z0-9 ._:-]+$').hasMatch(org)) {
    throw ArgumentError.value(
      organization,
      'organization',
      'Некорректная организация сертификата (O).',
    );
  }
  final start = (notBefore ?? DateTime.now()).toUtc().subtract(
    const Duration(minutes: 5),
  );
  return Isolate.run(
    () => _generateSync(
      dnsNames: cleanedDns,
      ipAddresses: cleanedIps,
      validityDays: validityDays,
      notBefore: start,
      commonName: cn,
      organization: org,
    ),
  );
}

ApiTlsCertificate _generateSync({
  required List<String> dnsNames,
  required List<String> ipAddresses,
  required int validityDays,
  required DateTime notBefore,
  required String commonName,
  required String organization,
}) {
  try {
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
    final privateKey = pair.privateKey as RSAPrivateKey;
    final publicKey = pair.publicKey as RSAPublicKey;
    final notAfter = notBefore.add(Duration(days: validityDays));

    // Случайный положительный серийный номер (128 бит).
    final random = Random.secure();
    final serialBytes = List<int>.generate(16, (_) => random.nextInt(256));
    serialBytes[0] &= 0x7F;
    var serial = BigInt.zero;
    for (final byte in serialBytes) {
      serial = (serial << 8) | BigInt.from(byte);
    }
    if (serial == BigInt.zero) serial = BigInt.one;

    final sha256WithRsa = asn1.ASN1Sequence(
      elements: <asn1.ASN1Object>[
        asn1.ASN1ObjectIdentifier(<int>[1, 2, 840, 113549, 1, 1, 11]),
        asn1.ASN1Null(),
      ],
    );
    final issuer = _buildName(commonName, organization);
    final subject = _buildName(commonName, organization);
    final validity = asn1.ASN1Sequence(
      elements: <asn1.ASN1Object>[
        asn1.ASN1UtcTime(notBefore.toUtc()),
        asn1.ASN1UtcTime(notAfter.toUtc()),
      ],
    );
    final publicKeyInfo = _buildSpki(publicKey);
    final extensions = _buildExtensions(dnsNames, ipAddresses);

    final tbs = asn1.ASN1Sequence();
    final version = asn1.ASN1Object(tag: 0xA0)
      ..valueBytes = asn1.ASN1Integer(BigInt.from(2)).encode();
    tbs.add(version);
    tbs.add(asn1.ASN1Integer(serial));
    tbs.add(sha256WithRsa);
    tbs.add(issuer);
    tbs.add(validity);
    tbs.add(subject);
    tbs.add(publicKeyInfo);
    tbs.add(extensions);
    final tbsBytes = tbs.encode();
    final signature = CryptoUtils.rsaSign(
      privateKey,
      tbsBytes,
      algorithmName: 'SHA-256/RSA',
    );
    final cert = asn1.ASN1Sequence(
      elements: <asn1.ASN1Object>[
        tbs,
        asn1.ASN1Sequence(
          elements: <asn1.ASN1Object>[
            asn1.ASN1ObjectIdentifier(<int>[1, 2, 840, 113549, 1, 1, 11]),
            asn1.ASN1Null(),
          ],
        ),
        asn1.ASN1BitString(stringValues: Uint8List.fromList(signature)),
      ],
    );
    final der = cert.encode();
    final certPem = _pem('CERTIFICATE', der);
    final keyPem = CryptoUtils.encodeRSAPrivateKeyToPem(privateKey);
    final sans = <String>[
      for (final dns in dnsNames) 'DNS:$dns',
      for (final ip in ipAddresses) 'IP:$ip',
    ];
    return ApiTlsCertificate(
      certificatePem: certPem,
      privateKeyPem: keyPem,
      fingerprintSha256: sha256.convert(der).toString(),
      subjectAltNames: List<String>.unmodifiable(sans),
      notBefore: notBefore,
      notAfter: notAfter,
    );
  } on Object catch (error) {
    throw ApiTlsException(
      'Не удалось сгенерировать локальный TLS-сертификат: $error',
      cause: error,
    );
  }
}

asn1.ASN1Sequence _buildName(String commonName, String organization) {
  final seq = asn1.ASN1Sequence();
  seq.add(
    asn1.ASN1Set(
      elements: <asn1.ASN1Object>[
        asn1.ASN1Sequence(
          elements: <asn1.ASN1Object>[
            asn1.ASN1ObjectIdentifier(<int>[2, 5, 4, 3]),
            asn1.ASN1PrintableString(stringValue: commonName),
          ],
        ),
      ],
    ),
  );
  seq.add(
    asn1.ASN1Set(
      elements: <asn1.ASN1Object>[
        asn1.ASN1Sequence(
          elements: <asn1.ASN1Object>[
            asn1.ASN1ObjectIdentifier(<int>[2, 5, 4, 10]),
            asn1.ASN1PrintableString(stringValue: organization),
          ],
        ),
      ],
    ),
  );
  return seq;
}

asn1.ASN1Sequence _buildSpki(RSAPublicKey publicKey) {
  final algorithm = asn1.ASN1Sequence(
    elements: <asn1.ASN1Object>[
      asn1.ASN1ObjectIdentifier(<int>[1, 2, 840, 113549, 1, 1, 1]),
      asn1.ASN1Null(),
    ],
  );
  final keySeq = asn1.ASN1Sequence(
    elements: <asn1.ASN1Object>[
      asn1.ASN1Integer(publicKey.modulus!),
      asn1.ASN1Integer(publicKey.exponent!),
    ],
  );
  return asn1.ASN1Sequence(
    elements: <asn1.ASN1Object>[
      algorithm,
      asn1.ASN1BitString(stringValues: keySeq.encode()),
    ],
  );
}

asn1.ASN1Object _buildExtensions(
  List<String> dnsNames,
  List<String> ipAddresses,
) {
  final extensions = asn1.ASN1Sequence();

  // Key Usage: digitalSignature + keyEncipherment (биты 0 и 2).
  final keyUsageBits = asn1.ASN1BitString(
    stringValues: Uint8List.fromList(<int>[0xA0]),
  )..unusedbits = 5;
  extensions.add(
    _extension(<int>[2, 5, 29, 15], keyUsageBits.encode(), critical: true),
  );

  // Extended Key Usage: serverAuth.
  final eku = asn1.ASN1Sequence(
    elements: <asn1.ASN1Object>[
      asn1.ASN1ObjectIdentifier(<int>[1, 3, 6, 1, 5, 5, 7, 3, 1]),
    ],
  );
  extensions.add(_extension(<int>[2, 5, 29, 37], eku.encode()));

  // Basic Constraints: CA=false.
  extensions.add(
    _extension(
      <int>[2, 5, 29, 19],
      asn1.ASN1Sequence().encode(),
      critical: true,
    ),
  );

  // Subject Alternative Name: DNS (context 2) и IP (context 7).
  final san = asn1.ASN1Sequence();
  for (final dns in dnsNames) {
    san.add(asn1.ASN1IA5String(stringValue: dns, tag: 0x82));
  }
  for (final ip in ipAddresses) {
    final address = InternetAddress(ip);
    final entry = asn1.ASN1Object(tag: 0x87)
      ..valueBytes = Uint8List.fromList(address.rawAddress);
    san.add(entry);
  }
  extensions.add(_extension(<int>[2, 5, 29, 17], san.encode()));

  final wrapper = asn1.ASN1Object(tag: 0xA3)..valueBytes = extensions.encode();
  return wrapper;
}

asn1.ASN1Sequence _extension(
  List<int> oid,
  Uint8List encodedValue, {
  bool critical = false,
}) {
  final seq = asn1.ASN1Sequence();
  seq.add(asn1.ASN1ObjectIdentifier(oid));
  if (critical) seq.add(asn1.ASN1Boolean(true));
  seq.add(asn1.ASN1OctetString(octets: encodedValue));
  return seq;
}

String _pem(String label, List<int> der) {
  final b64 = base64.encode(der);
  final buffer = StringBuffer('-----BEGIN $label-----\n');
  for (var i = 0; i < b64.length; i += 64) {
    final end = min(i + 64, b64.length);
    buffer.writeln(b64.substring(i, end));
  }
  buffer.write('-----END $label-----');
  return buffer.toString();
}

String? _fingerprintFromPem(String pem) {
  try {
    final match = RegExp(
      r'-----BEGIN CERTIFICATE-----([\s\S]+?)-----END CERTIFICATE-----',
    ).firstMatch(pem);
    if (match == null) return null;
    final der = base64.decode(match.group(1)!.replaceAll(RegExp(r'\s+'), ''));
    return sha256.convert(der).toString();
  } on Object {
    return null;
  }
}

/// Собирает список SAN для сертификата по локальным адресам интерфейсов.
///
/// Всегда включает `localhost`, `127.0.0.1` и `::1`; при наличии
/// дополнительных IPv4-адресов (LAN) добавляет и их.
Future<({List<String> dnsNames, List<String> ipAddresses})>
collectLocalTlsSubjectNames({InternetAddress? bindAddress}) async {
  final dns = <String>['localhost'];
  final ips = <String>['127.0.0.1', '::1'];
  void addIp(InternetAddress address) {
    if (address.type == InternetAddressType.IPv4) {
      if (!ips.contains(address.address)) ips.add(address.address);
    } else if (address.type == InternetAddressType.IPv6) {
      if (!ips.contains(address.address)) ips.add(address.address);
    }
  }

  final isAny =
      bindAddress != null &&
      (bindAddress.address == '0.0.0.0' || bindAddress.address == '::');
  if (bindAddress != null && !isAny) addIp(bindAddress);
  if (bindAddress == null || !bindAddress.isLoopback) {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.any,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          addIp(address);
        }
      }
    } on Object catch (_) {
      // Список интерфейсов может быть недоступен (права/платформа):
      // сертификат всё равно остаётся валидным для localhost/loopback.
    }
  }
  return (
    dnsNames: List<String>.unmodifiable(dns),
    ipAddresses: List<String>.unmodifiable(ips),
  );
}
