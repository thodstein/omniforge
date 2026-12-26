import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/security/auth_service.dart';
import 'package:omniforge/core/security/secure_cards_service.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/key_store.dart';

class _NoBiometrics implements BiometricAuthenticator {
  const _NoBiometrics();

  @override
  Future<BiometricAvailability> availability() async =>
      const BiometricAvailability.unsupported();

  @override
  Future<bool> authenticate(String reason) async => false;
}

void main() {
  late AppDatabase db;
  late InMemoryKeyStore keyStore;
  late AuthService auth;
  late SecureCardsService service;

  setUp(() {
    db = AppDatabase.memory();
    keyStore = InMemoryKeyStore();
    auth = AuthService(keyStore: keyStore, biometrics: const _NoBiometrics());
    service = SecureCardsService(database: db, authService: auth);
  });

  tearDown(() async {
    await db.close();
  });

  test('сохраняет, расшифровывает и обновляет карточку реквизитов', () async {
    final saved = await service.saveCard(
      title: 'Паспорт РФ',
      kind: 'passport',
      fields: const <String, String>{
        'series': '4508',
        'number': '123456',
        'issued': 'ОВД района',
      },
    );
    expect(saved.id, isNotEmpty);
    expect(saved.fields['series'], '4508');

    final row = await db.secureCardById(saved.id);
    expect(row, isNotNull);
    expect(row!.title, 'Паспорт РФ');
    expect(row.kind, 'passport');
    expect(
      utf8.decode(row.fieldsEnc, allowMalformed: true).contains('4508'),
      isFalse,
      reason: 'Поля карточки не должны храниться в открытом виде',
    );

    final list = await service.listCards();
    expect(list, hasLength(1));
    expect(list.single.fields['number'], '123456');

    final updated = await service.saveCard(
      id: saved.id,
      title: 'Паспорт (новый)',
      kind: 'passport',
      fields: const <String, String>{'series': '4509', 'number': '654321'},
    );
    expect(updated.id, saved.id);
    final after = await service.listCards();
    expect(after, hasLength(1));
    expect(after.single.title, 'Паспорт (новый)');
    expect(after.single.fields['series'], '4509');
    expect(after.single.fields.containsKey('issued'), isFalse);
  });

  test('обнаруживает повреждение шифротекста и неверный ключ', () async {
    final saved = await service.saveCard(
      title: 'Банк',
      kind: 'bank',
      fields: const <String, String>{'bik': '044525225'},
    );
    final row = (await db.secureCardById(saved.id))!;
    final tampered = Uint8List.fromList(row.fieldsEnc);
    tampered[tampered.length - 1] ^= 0x01;
    await db.upsertSecureCard(
      SecureCardsCompanion(
        id: Value<String>(row.id),
        title: Value<String>(row.title),
        kind: Value<String>(row.kind),
        fieldsEnc: Value<Uint8List>(tampered),
        createdAt: Value<int>(row.createdAt),
        updatedAt: Value<int>(row.updatedAt),
      ),
    );
    await expectLater(service.listCards(), throwsA(isA<AuthException>()));

    final otherKeyStore = InMemoryKeyStore();
    final otherService = SecureCardsService(
      database: db,
      authService: AuthService(
        keyStore: otherKeyStore,
        biometrics: const _NoBiometrics(),
      ),
    );
    await expectLater(otherService.listCards(), throwsA(isA<AuthException>()));
  });

  test('валидирует название и удаляет карточку', () async {
    await expectLater(
      service.saveCard(title: '   ', kind: 'custom', fields: const {}),
      throwsA(isA<AuthException>()),
    );
    final saved = await service.saveCard(
      title: 'ИНН',
      kind: 'tax',
      fields: const <String, String>{'inn': '7707083893'},
    );
    expect(await service.getCard(saved.id), isNotNull);
    expect(await service.deleteCard(saved.id), 1);
    expect(await service.getCard(saved.id), isNull);
    expect(await service.listCards(), isEmpty);
  });
}
