import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import '../storage/app_database.dart';
import 'auth_service.dart';
import 'pbkdf2.dart';

/// Расшифрованная карточка реквизитов (паспорт, ИНН, СНИЛС, адрес, банк).
class SecureCardData {
  const SecureCardData({
    required this.id,
    required this.title,
    required this.kind,
    required this.fields,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String kind;
  final Map<String, String> fields;
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'kind': kind,
    'fields': fields,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };
}

/// Защищённое хранилище часто используемых реквизитов (Модуль 7, этап 3).
///
/// Поля карточки шифруются AES-256-GCM, ключ выводится HMAC-SHA256 из ключа
/// зашифрованной БД (SQLCipher + защищённое хранилище ОС). В БД (`secure_cards`)
/// попадает только шифротекст с nonce и MAC; AAD привязан к id карточки.
class SecureCardsService {
  SecureCardsService({
    required this.database,
    required this.authService,
    this.uuid = const Uuid(),
  });

  static const int _blobVersion = 1;
  static const List<int> _keyContext = <int>[
    0x6F, 0x6D, 0x6E, 0x69, 0x66, 0x6F, 0x72, 0x67, 0x65, 0x2E, // omniforge.
    0x73,
    0x65,
    0x63,
    0x75,
    0x72,
    0x65,
    0x2D,
    0x63,
    0x61,
    0x72,
    0x64,
    0x73, // secure-cards
    0x2E, 0x76, 0x31, // .v1
  ];

  final AppDatabase database;
  final AuthService authService;
  final Uuid uuid;
  final AesGcm _aes = AesGcm.with256bits();

  Future<SecretKey> _deriveKey() async {
    final dbKeyHex = await authService.databaseKeyHex();
    final dbKeyBytes = fromHex(dbKeyHex);
    if (dbKeyBytes == null || dbKeyBytes.length != 32) {
      throw const AuthException(
        'Ключ базы данных недоступен для шифрования карточек реквизитов.',
      );
    }
    final hmac = Hmac.sha256();
    final mac = await hmac.calculateMac(
      _keyContext,
      secretKey: SecretKey(dbKeyBytes),
    );
    return SecretKey(mac.bytes);
  }

  List<int> _aad(String id) => utf8.encode('omniforge.secure-card:$id');

  Future<Uint8List> _encryptFields(
    String id,
    Map<String, String> fields,
  ) async {
    final key = await _deriveKey();
    final nonce = _randomBytes(12);
    final clear = utf8.encode(jsonEncode(fields));
    final box = await _aes.encrypt(
      clear,
      secretKey: key,
      nonce: nonce,
      aad: _aad(id),
    );
    final macBytes = box.mac.bytes;
    final out = BytesBuilder(copy: false)
      ..addByte(_blobVersion)
      ..addByte(nonce.length)
      ..add(nonce)
      ..add(macBytes)
      ..add(box.cipherText);
    return out.toBytes();
  }

  Future<Map<String, String>> _decryptFields(String id, List<int> blob) async {
    if (blob.length < 2) {
      throw const AuthException('Повреждённые данные карточки реквизитов.');
    }
    final data = Uint8List.fromList(blob);
    final version = data[0];
    final nonceLength = data[1];
    if (version != _blobVersion || nonceLength < 8 || nonceLength > 32) {
      throw const AuthException('Неподдерживаемый формат карточки реквизитов.');
    }
    final macLength = 16;
    final header = 2 + nonceLength + macLength;
    if (data.length <= header) {
      throw const AuthException('Повреждённые данные карточки реквизитов.');
    }
    final nonce = data.sublist(2, 2 + nonceLength);
    final mac = data.sublist(2 + nonceLength, header);
    final cipherText = data.sublist(header);
    final key = await _deriveKey();
    try {
      final clear = await _aes.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: _aad(id),
      );
      final decoded = jsonDecode(utf8.decode(clear));
      if (decoded is! Map) {
        throw const AuthException('Повреждённые поля карточки реквизитов.');
      }
      return decoded.map(
        (key, value) => MapEntry('$key', value == null ? '' : '$value'),
      );
    } on SecretBoxAuthenticationError catch (error) {
      AppLogger.warn('security', 'MAC карточки реквизитов не совпал: $error');
      throw const AuthException(
        'Не удалось расшифровать карточку реквизитов: неверный ключ или повреждённые данные.',
      );
    } on AppException {
      rethrow;
    } on Object catch (error) {
      throw AuthException(
        'Повреждённые данные карточки реквизитов: $error',
        cause: error,
      );
    }
  }

  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    final random = Random.secure();
    for (var i = 0; i < length; i++) {
      bytes[i] = random.nextInt(256);
    }
    return bytes;
  }

  Future<SecureCardData> saveCard({
    String? id,
    required String title,
    required String kind,
    required Map<String, String> fields,
  }) async {
    final trimmedTitle = title.trim();
    if (trimmedTitle.isEmpty) {
      throw const AuthException('Укажите название карточки реквизитов.');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final cardId = id?.trim().isNotEmpty == true ? id!.trim() : uuid.v4();
    final existing = await database.secureCardById(cardId);
    final cleanFields = <String, String>{
      for (final entry in fields.entries)
        if (entry.key.trim().isNotEmpty) entry.key.trim(): entry.value.trim(),
    };
    final blob = await _encryptFields(cardId, cleanFields);
    await database.upsertSecureCard(
      SecureCardsCompanion(
        id: Value<String>(cardId),
        title: Value<String>(trimmedTitle),
        kind: Value<String>(kind.trim().isEmpty ? 'custom' : kind.trim()),
        fieldsEnc: Value<Uint8List>(blob),
        createdAt: Value<int>(existing?.createdAt ?? now),
        updatedAt: Value<int>(now),
      ),
    );
    return SecureCardData(
      id: cardId,
      title: trimmedTitle,
      kind: kind.trim().isEmpty ? 'custom' : kind.trim(),
      fields: cleanFields,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        existing?.createdAt ?? now,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(now),
    );
  }

  Future<List<SecureCardData>> listCards() async {
    final rows = await database.listSecureCards();
    final result = <SecureCardData>[];
    for (final row in rows) {
      result.add(
        SecureCardData(
          id: row.id,
          title: row.title,
          kind: row.kind,
          fields: await _decryptFields(row.id, row.fieldsEnc),
          createdAt: DateTime.fromMillisecondsSinceEpoch(row.createdAt),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(row.updatedAt),
        ),
      );
    }
    result.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return result;
  }

  Future<SecureCardData?> getCard(String id) async {
    final row = await database.secureCardById(id);
    if (row == null) return null;
    return SecureCardData(
      id: row.id,
      title: row.title,
      kind: row.kind,
      fields: await _decryptFields(row.id, row.fieldsEnc),
      createdAt: DateTime.fromMillisecondsSinceEpoch(row.createdAt),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(row.updatedAt),
    );
  }

  Future<int> deleteCard(String id) => database.deleteSecureCard(id);
}
