import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;

import 'der_codec.dart';

/// Ошибка протокола RFC 3161 (сеть, статус TSA, некорректный ответ).
class TimestampException implements Exception {
  const TimestampException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Разобранный токен метки времени (TimeStampToken из TimeStampResp).
class TimestampToken {
  const TimestampToken({
    required this.tokenDer,
    required this.tstInfoDer,
    required this.genTime,
    required this.nonce,
    required this.policyOid,
    required this.hashAlgorithmOid,
    required this.messageImprint,
    required this.status,
    this.statusMessage,
  });

  /// DER ContentInfo SignedData токена TSA.
  final Uint8List tokenDer;

  /// DER TSTInfo (содержимое eContent токена).
  final Uint8List tstInfoDer;

  /// Время генерации метки (UTC).
  final DateTime genTime;

  /// Nonce, подтверждённый TSA.
  final BigInt nonce;

  /// Политика TSA (OID).
  final String policyOid;

  /// Алгоритм хеширования отпечатка сообщения (OID).
  final String hashAlgorithmOid;

  /// Отпечаток подписанных данных.
  final Uint8List messageImprint;

  /// Код статуса PKIStatusInfo (0 — granted, 1 — grantedWithMods).
  final int status;

  /// Текстовое пояснение статуса (statusString), если присутствует.
  final String? statusMessage;
}

/// Клиент службы меток времени RFC 3161 (Time-Stamp Protocol).
///
/// Сеть используется только при явном вызове [request] (задание `pdf.sign`
/// вызывает его лишь при заданном `timestampUrl`). Транспорт [http.Client]
/// внедряется для тестов (`MockClient`).
class TimestampClient {
  TimestampClient({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    math.Random? random,
    DateTime Function()? clock,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _random = random ?? math.Random.secure(),
       _clock = clock ?? DateTime.now;

  static const String hashSha256Oid = '2.16.840.1.101.3.4.2.1';
  static const String hashSha1Oid = '1.3.14.3.2.26';
  static const String hashSha224Oid = '2.16.840.1.101.3.4.2.4';
  static const String hashSha384Oid = '2.16.840.1.101.3.4.2.2';
  static const String hashSha512Oid = '2.16.840.1.101.3.4.2.3';
  static const String signedDataOid = '1.2.840.113549.1.7.2';
  static const String tstInfoOid = '1.2.840.113549.1.9.16.1.4';
  static const String contentType = 'application/timestamp-query';
  static const String acceptType = 'application/timestamp-reply';

  final Duration timeout;
  final http.Client _client;
  final bool _ownsClient;
  final math.Random _random;
  final DateTime Function() _clock;

  /// Строит DER TimeStampReq (version 1, messageImprint, nonce, certReq).
  static Uint8List buildRequestDer({
    required Uint8List messageImprint,
    required BigInt nonce,
    String hashAlgorithmOid = hashSha256Oid,
    bool certReq = true,
  }) {
    if (messageImprint.isEmpty) {
      throw ArgumentError.value(
        messageImprint,
        'messageImprint',
        'Пустой отпечаток.',
      );
    }
    if (nonce <= BigInt.zero) {
      throw ArgumentError.value(
        nonce,
        'nonce',
        'Nonce должен быть положительным.',
      );
    }
    final hashAlgorithm = Der.sequence(<List<int>>[
      Der.oid(hashAlgorithmOid),
      Der.nullValue(),
    ]);
    final imprint = Der.sequence(<List<int>>[
      hashAlgorithm,
      Der.octetString(messageImprint),
    ]);
    return Der.sequence(<List<int>>[
      Der.integer(BigInt.one),
      imprint,
      Der.integer(nonce),
      if (certReq) Der.boolean(true),
    ]);
  }

  /// Хеширует [data] алгоритмом SHA-256 и запрашивает метку времени по [url].
  Future<TimestampToken> request(
    Uri url, {
    required Uint8List data,
    BigInt? nonce,
  }) async {
    _validateUrl(url);
    if (data.isEmpty) {
      throw const TimestampException('Пустые данные для метки времени.');
    }
    final imprint = Uint8List.fromList(crypto.sha256.convert(data).bytes);
    final nonceValue = nonce ?? _randomNonce();
    final requestDer = buildRequestDer(
      messageImprint: imprint,
      nonce: nonceValue,
    );
    final http.Response response;
    try {
      response = await _client
          .post(
            url,
            headers: const <String, String>{
              'Content-Type': contentType,
              'Accept': acceptType,
            },
            body: requestDer,
          )
          .timeout(timeout);
    } on TimeoutException catch (error) {
      throw TimestampException(
        'Служба меток времени не ответила за ${timeout.inSeconds} с.',
        cause: error,
      );
    } on SocketException catch (error) {
      throw TimestampException(
        'Не удалось подключиться к службе меток времени: ${error.message}',
        cause: error,
      );
    } on http.ClientException catch (error) {
      throw TimestampException(
        'Не удалось отправить запрос метки времени: ${error.message}',
        cause: error,
      );
    }
    if (response.statusCode != 200) {
      throw TimestampException(
        'Служба меток времени вернула HTTP ${response.statusCode}.',
      );
    }
    final bytes = response.bodyBytes;
    if (bytes.isEmpty) {
      throw const TimestampException(
        'Служба меток времени вернула пустой ответ.',
      );
    }
    try {
      return parseResponse(
        bytes,
        expectedNonce: nonceValue,
        expectedMessageImprint: imprint,
        expectedHashAlgorithmOid: hashSha256Oid,
      );
    } on FormatException catch (error) {
      throw TimestampException(
        'Некорректный ответ службы меток времени: ${error.message}',
        cause: error,
      );
    }
  }

  /// Освобождает HTTP-клиент, если он создан самим [TimestampClient].
  void close() {
    if (_ownsClient) _client.close();
  }

  /// Разбирает DER TimeStampResp и проверяет nonce и messageImprint.
  static TimestampToken parseResponse(
    Uint8List responseBytes, {
    required BigInt expectedNonce,
    required Uint8List expectedMessageImprint,
    String? expectedHashAlgorithmOid,
  }) {
    final root = Der.parse(responseBytes);
    if (root.tag != Der.tagSequence) {
      throw const FormatException('TimeStampResp должен быть SEQUENCE.');
    }
    final parts = root.children();
    if (parts.isEmpty) {
      throw const FormatException('Пустой TimeStampResp.');
    }
    final statusInfo = parts.first;
    if (statusInfo.tag != Der.tagSequence) {
      throw const FormatException('PKIStatusInfo должен быть SEQUENCE.');
    }
    final statusParts = statusInfo.children();
    if (statusParts.isEmpty || statusParts.first.tag != Der.tagInteger) {
      throw const FormatException('В PKIStatusInfo отсутствует код статуса.');
    }
    final status = Der.readInteger(statusParts.first.value).toInt();
    final statusMessages = <String>[];
    String? failInfo;
    for (var i = 1; i < statusParts.length; i++) {
      final part = statusParts[i];
      if (part.tag == Der.tagSequence) {
        for (final line in part.children()) {
          if (part.tag == Der.tagSequence && line.tag == Der.tagUtf8String) {
            statusMessages.add(utf8.decode(line.value, allowMalformed: true));
          }
        }
      } else if (part.tag == Der.tagBitString) {
        failInfo = _describeFailInfo(part.value);
      }
    }
    if (status != 0 && status != 1) {
      final details = <String>[
        'статус $status',
        ?failInfo,
        if (statusMessages.isNotEmpty) statusMessages.join('; '),
      ];
      throw TimestampException(
        'Служба меток времени отклонила запрос (${details.join(', ')}).',
      );
    }
    if (parts.length < 2) {
      throw const FormatException(
        'TimeStampResp не содержит токена метки времени (TimeStampToken).',
      );
    }
    final tokenElement = parts[1];
    if (tokenElement.tag != Der.tagSequence) {
      throw const FormatException('TimeStampToken должен быть ContentInfo.');
    }
    final tokenParts = tokenElement.children();
    if (tokenParts.length < 2 || tokenParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException('Повреждён ContentInfo токена TSA.');
    }
    final contentType = Der.readOid(tokenParts[0].value);
    if (contentType != signedDataOid) {
      throw FormatException(
        'Токен TSA не является CMS SignedData (тип содержимого: $contentType).',
      );
    }
    final signedDataWrapper = tokenParts[1];
    if (signedDataWrapper.tag != 0xA0 || signedDataWrapper.value.isEmpty) {
      throw const FormatException('Повреждён контейнер SignedData токена TSA.');
    }
    final signedData = Der.parse(signedDataWrapper.value);
    if (signedData.tag != Der.tagSequence) {
      throw const FormatException(
        'SignedData токена TSA должен быть SEQUENCE.',
      );
    }
    final signedDataParts = signedData.children();
    if (signedDataParts.length < 3 ||
        signedDataParts[2].tag != Der.tagSequence) {
      throw const FormatException('Повреждён encapContentInfo токена TSA.');
    }
    final encapParts = signedDataParts[2].children();
    if (encapParts.length < 2 || encapParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException(
        'В токене TSA отсутствует содержимое TSTInfo.',
      );
    }
    final eContentType = Der.readOid(encapParts[0].value);
    if (eContentType != tstInfoOid) {
      throw FormatException(
        'Токен TSA не содержит TSTInfo (тип содержимого: $eContentType).',
      );
    }
    final wrapper = encapParts[1];
    if (wrapper.tag != 0xA0 || wrapper.value.isEmpty) {
      throw const FormatException('Повреждён контейнер eContent токена TSA.');
    }
    final inner = Der.parse(wrapper.value);
    final tstInfoDer = inner.octetStringValue();
    final tstInfo = Der.parse(tstInfoDer);
    if (tstInfo.tag != Der.tagSequence) {
      throw const FormatException('TSTInfo должен быть SEQUENCE.');
    }
    final infoParts = tstInfo.children();
    if (infoParts.length < 5) {
      throw const FormatException('TSTInfo содержит недостаточно полей.');
    }
    if (infoParts[0].tag != Der.tagInteger) {
      throw const FormatException('В TSTInfo отсутствует версия.');
    }
    final version = Der.readInteger(infoParts[0].value).toInt();
    if (version != 1) {
      throw FormatException('Неподдерживаемая версия TSTInfo: $version.');
    }
    if (infoParts[1].tag != Der.tagObjectIdentifier) {
      throw const FormatException('В TSTInfo отсутствует политика TSA.');
    }
    final policyOid = Der.readOid(infoParts[1].value);
    final imprintElement = infoParts[2];
    if (imprintElement.tag != Der.tagSequence) {
      throw const FormatException('В TSTInfo отсутствует messageImprint.');
    }
    final imprintParts = imprintElement.children();
    if (imprintParts.length < 2 ||
        imprintParts[0].tag != Der.tagSequence ||
        imprintParts[1].tag != Der.tagOctetString) {
      throw const FormatException('Повреждён messageImprint в TSTInfo.');
    }
    final algParts = imprintParts[0].children();
    if (algParts.isEmpty || algParts[0].tag != Der.tagObjectIdentifier) {
      throw const FormatException(
        'Повреждён алгоритм в messageImprint TSTInfo.',
      );
    }
    final hashAlgorithmOid = Der.readOid(algParts[0].value);
    final messageImprint = Uint8List.fromList(
      imprintParts[1].octetStringValue(),
    );
    if (expectedHashAlgorithmOid != null &&
        hashAlgorithmOid != expectedHashAlgorithmOid) {
      throw FormatException(
        'Алгоритм хеширования в ответе TSA ($hashAlgorithmOid) не совпадает '
        'с запрошенным ($expectedHashAlgorithmOid).',
      );
    }
    if (!_bytesEqual(messageImprint, expectedMessageImprint)) {
      throw const FormatException(
        'Отпечаток сообщения в ответе TSA не совпадает с запросом.',
      );
    }
    if (infoParts[3].tag != Der.tagInteger) {
      throw const FormatException('В TSTInfo отсутствует серийный номер.');
    }
    final genTimeElement = infoParts[4];
    if (genTimeElement.tag != Der.tagGeneralizedTime &&
        genTimeElement.tag != Der.tagUtcTime) {
      throw const FormatException('В TSTInfo отсутствует время генерации.');
    }
    final genTime = _parseTime(
      latin1.decode(genTimeElement.value, allowInvalid: false),
      generalized: genTimeElement.tag == Der.tagGeneralizedTime,
    );
    BigInt? nonce;
    for (var i = 5; i < infoParts.length; i++) {
      if (infoParts[i].tag == Der.tagInteger) {
        nonce = Der.readInteger(infoParts[i].value);
        break;
      }
    }
    if (nonce == null) {
      throw const FormatException('В ответе TSA отсутствует nonce.');
    }
    if (nonce != expectedNonce) {
      throw const FormatException(
        'Nonce в ответе TSA не совпадает с запросом.',
      );
    }
    return TimestampToken(
      tokenDer: Uint8List.fromList(tokenElement.bytes),
      tstInfoDer: Uint8List.fromList(tstInfoDer),
      genTime: genTime,
      nonce: nonce,
      policyOid: policyOid,
      hashAlgorithmOid: hashAlgorithmOid,
      messageImprint: messageImprint,
      status: status,
      statusMessage: statusMessages.isEmpty ? null : statusMessages.join('; '),
    );
  }

  /// Разбирает TSTInfo отдельно (например, для диагностики сохранённого токена).
  static ({
    String policyOid,
    DateTime genTime,
    BigInt? nonce,
    String hashAlgorithmOid,
    Uint8List messageImprint,
  })
  parseTstInfo(Uint8List tstInfoDer) {
    final root = Der.parse(tstInfoDer);
    if (root.tag != Der.tagSequence) {
      throw const FormatException('TSTInfo должен быть SEQUENCE.');
    }
    final parts = root.children();
    if (parts.length < 5) {
      throw const FormatException('TSTInfo содержит недостаточно полей.');
    }
    final policyOid = Der.readOid(parts[1].value);
    final imprintParts = parts[2].children();
    final hashAlgorithmOid = Der.readOid(imprintParts[0].children()[0].value);
    final messageImprint = Uint8List.fromList(
      imprintParts[1].octetStringValue(),
    );
    final genTime = _parseTime(
      latin1.decode(parts[4].value, allowInvalid: false),
      generalized: parts[4].tag == Der.tagGeneralizedTime,
    );
    BigInt? nonce;
    for (var i = 5; i < parts.length; i++) {
      if (parts[i].tag == Der.tagInteger) {
        nonce = Der.readInteger(parts[i].value);
        break;
      }
    }
    return (
      policyOid: policyOid,
      genTime: genTime,
      nonce: nonce,
      hashAlgorithmOid: hashAlgorithmOid,
      messageImprint: messageImprint,
    );
  }

  BigInt _randomNonce() {
    final bytes = List<int>.generate(9, (_) => _random.nextInt(256));
    // Старший байт гарантирует длину nonce 72 бита (не менее 64 бит).
    bytes[0] = 0x80 | (bytes[0] & 0x7F);
    var value = BigInt.zero;
    for (final byte in bytes) {
      value = (value << 8) | BigInt.from(byte);
    }
    return value;
  }

  void _validateUrl(Uri url) {
    final scheme = url.scheme.toLowerCase();
    if ((scheme != 'http' && scheme != 'https') || url.host.isEmpty) {
      throw TimestampException(
        'Некорректный адрес службы меток времени: $url '
        '(ожидается http:// или https://).',
      );
    }
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String? _describeFailInfo(Uint8List bitString) {
    if (bitString.length < 2) return null;
    final unused = bitString[0];
    final bits = bitString.sublist(1);
    if (bits.isEmpty) return null;
    final totalBits = bits.length * 8 - unused;
    const names = <String>[
      'неподдерживаемый алгоритм',
      'некорректный запрос',
      'недопустимое время',
      'неподдерживаемая политика',
      'неподдерживаемое расширение',
      'дополнительные сведения недоступны',
      'системная ошибка TSA',
    ];
    bool isSet(int index) {
      if (index >= totalBits) return false;
      return (bits[index ~/ 8] & (0x80 >> (index % 8))) != 0;
    }

    final reasons = <String>[];
    for (var i = 0; i < names.length; i++) {
      if (isSet(i)) reasons.add(names[i]);
    }
    return reasons.isEmpty ? null : reasons.join(', ');
  }

  static DateTime _parseTime(String text, {required bool generalized}) {
    final RegExp pattern = generalized
        ? RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\.(\d+))?Z$')
        : RegExp(r'^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$');
    final match = pattern.firstMatch(text);
    if (match == null) {
      throw FormatException('Некорректное время в TSTInfo: $text');
    }
    int year;
    int month;
    int day;
    int hour;
    int minute;
    int second;
    String? fraction;
    if (generalized) {
      year = int.parse(match.group(1)!);
      month = int.parse(match.group(2)!);
      day = int.parse(match.group(3)!);
      hour = int.parse(match.group(4)!);
      minute = int.parse(match.group(5)!);
      second = int.parse(match.group(6)!);
      fraction = match.group(7);
    } else {
      final twoDigitYear = int.parse(match.group(1)!);
      year = twoDigitYear >= 50 ? 1900 + twoDigitYear : 2000 + twoDigitYear;
      month = int.parse(match.group(2)!);
      day = int.parse(match.group(3)!);
      hour = int.parse(match.group(4)!);
      minute = int.parse(match.group(5)!);
      second = int.parse(match.group(6)!);
    }
    if (month < 1 || month > 12 || day < 1 || day > 31) {
      throw FormatException('Некорректная дата в TSTInfo: $text');
    }
    if (hour > 23 || minute > 59 || second > 60) {
      throw FormatException('Некорректное время в TSTInfo: $text');
    }
    final check = DateTime.utc(year, month, day);
    if (check.year != year || check.month != month || check.day != day) {
      throw FormatException('Несуществующая дата в TSTInfo: $text');
    }
    var millisecond = 0;
    if (fraction != null && fraction.isNotEmpty) {
      final padded = '${fraction}000'.substring(0, 3);
      millisecond = int.parse(padded);
    }
    final normalizedSecond = second == 60 ? 59 : second;
    return DateTime.utc(
      year,
      month,
      day,
      hour,
      minute,
      normalizedSecond,
      millisecond,
    );
  }

  /// Текущее время по часам клиента (для тестов и журналирования).
  DateTime now() => _clock().toUtc();
}
