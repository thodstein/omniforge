import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/security/api_tls.dart';
import 'package:omniforge/integration/lan_drop/lan_drop_service.dart';
import 'package:path/path.dart' as p;

class _HttpResult {
  _HttpResult({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
  });

  final int statusCode;
  final HttpHeaders headers;
  final Uint8List bodyBytes;

  String get body => utf8.decode(bodyBytes, allowMalformed: true);
}

Future<_HttpResult> _request(String url, {String method = 'GET'}) async {
  final client = HttpClient()
    ..findProxy = ((Uri _) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 5);
  try {
    final request = await client.openUrl(method, Uri.parse(url));
    final response = await request.close().timeout(const Duration(seconds: 10));
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 10))) {
      builder.add(chunk);
    }
    return _HttpResult(
      statusCode: response.statusCode,
      headers: response.headers,
      bodyBytes: builder.takeBytes(),
    );
  } finally {
    client.close(force: true);
  }
}

String _baseUrlOf(String downloadUrl) {
  final marker = downloadUrl.indexOf('/d/');
  return marker < 0 ? downloadUrl : downloadUrl.substring(0, marker);
}

void main() {
  test('один файл: ссылка, токен, скачивание, HEAD и исчерпание', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_test_',
    );
    final service = LanDropService(bindAddress: InternetAddress.loopbackIPv4);
    addTearDown(() async {
      await service.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final content = utf8.encode('Привет, LAN Drop!\n');
    final file = File(p.join(temp.path, 'Отчёт за декабрь.txt'));
    await file.writeAsBytes(content, flush: true);

    final session = await service.shareFiles(
      [file],
      title: 'Отчёт',
      ttl: const Duration(minutes: 5),
      maxDownloads: 1,
    );

    expect(service.isRunning, isTrue);
    expect(service.boundPort, isNotNull);
    expect(service.sessions, hasLength(1));
    expect(session.id, isNotEmpty);
    expect(session.token.length, greaterThanOrEqualTo(22));
    expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(session.token), isTrue);
    expect(session.title, 'Отчёт');
    expect(session.files, hasLength(1));
    expect(session.files.single.name, 'Отчёт за декабрь.txt');
    expect(session.files.single.size, content.length);
    expect(
      session.expiresAt.difference(session.createdAt),
      const Duration(minutes: 5),
    );
    expect(session.maxDownloads, 1);
    expect(session.downloads, 0);
    expect(session.remainingDownloads, 1);
    expect(session.isExpired, isFalse);
    expect(session.isExhausted, isFalse);
    expect(session.isActive, isTrue);
    expect(session.urls, hasLength(1));
    expect(session.urls.first, startsWith('http://127.0.0.1:'));
    expect(session.urls.first, endsWith('/d/${session.token}'));
    expect(session.landingUrl, endsWith('/s/${session.token}'));
    expect(session.qrPayload, session.urls.first);

    final landing = await _request(session.landingUrl);
    expect(landing.statusCode, 200);
    expect(
      landing.headers.value(HttpHeaders.contentTypeHeader),
      'text/html; charset=utf-8',
    );
    expect(landing.body, contains('Отчёт'));
    expect(landing.body, contains('Отчёт за декабрь.txt'));
    expect(landing.body, contains('/d/${session.token}'));
    expect(landing.body.toLowerCase(), isNot(contains('<script')));

    final url = session.urls.first;
    final head = await _request(url, method: 'HEAD');
    expect(head.statusCode, 200);
    expect(head.bodyBytes, isEmpty);
    expect(head.headers.contentLength, content.length);
    expect(head.headers.value('content-disposition'), contains('attachment'));
    expect(session.downloads, 0);
    expect(session.isExhausted, isFalse);

    final response = await _request(url);
    expect(response.statusCode, 200);
    expect(response.bodyBytes, content);
    expect(
      response.headers.value(HttpHeaders.contentTypeHeader),
      'text/plain; charset=utf-8',
    );
    expect(response.headers.contentLength, content.length);
    final disposition = response.headers.value('content-disposition');
    expect(disposition, contains('attachment'));
    expect(disposition, contains("filename*=UTF-8''"));
    expect(disposition, contains('%D0%9E'));
    expect(response.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
    expect(response.headers.value('x-content-type-options'), 'nosniff');
    expect(session.downloads, 1);
    expect(session.isExhausted, isTrue);
    expect(session.remainingDownloads, 0);

    final second = await _request(url);
    expect(second.statusCode, 410);
    expect(second.body, contains('исчерпан'));

    await session.cancel();
    await session.cancel();
    expect(session.isClosed, isTrue);
    expect(service.sessions, isEmpty);
    final afterCancel = await _request(url);
    expect(afterCancel.statusCode, 404);
  });

  test('несколько файлов: landing и ссылки /d/<token>/<index>', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_test_',
    );
    final service = LanDropService(bindAddress: InternetAddress.loopbackIPv4);
    addTearDown(() async {
      await service.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final firstBytes = utf8.encode('первый файл');
    final secondBytes = utf8.encode('второй файл');
    final first = File(p.join(temp.path, 'first.txt'));
    final second = File(p.join(temp.path, 'второй.bin'));
    await first.writeAsBytes(firstBytes, flush: true);
    await second.writeAsBytes(secondBytes, flush: true);

    final session = await service.shareFiles(
      [first, second],
      title: 'Пакет',
      maxDownloads: 2,
    );
    expect(session.files, hasLength(2));
    expect(session.files[0].name, 'first.txt');
    expect(session.files[1].name, 'второй.bin');
    expect(session.qrPayload, session.landingUrl);

    final landing = await _request(session.landingUrl);
    expect(landing.statusCode, 200);
    expect(
      landing.headers.value(HttpHeaders.contentTypeHeader),
      'text/html; charset=utf-8',
    );
    expect(landing.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
    expect(landing.headers.value('x-content-type-options'), 'nosniff');
    final html = landing.body;
    expect(html, contains('Пакет'));
    expect(html, contains('first.txt'));
    expect(html, contains('второй.bin'));
    expect(html, contains('/d/${session.token}/0'));
    expect(html, contains('/d/${session.token}/1'));
    expect(html.toLowerCase(), isNot(contains('<script')));
    expect(html, isNot(contains('http://')));
    expect(html, isNot(contains('https://')));

    final base = _baseUrlOf(session.urls.first);
    final multiRoot = await _request('$base/d/${session.token}');
    expect(multiRoot.statusCode, 200);
    expect(
      multiRoot.headers.value(HttpHeaders.contentTypeHeader),
      contains('text/html'),
    );
    expect(multiRoot.body, contains('/d/${session.token}/1'));

    final r0 = await _request('$base/d/${session.token}/0');
    expect(r0.statusCode, 200);
    expect(r0.bodyBytes, firstBytes);
    expect(session.downloads, 1);
    final r1 = await _request('$base/d/${session.token}/1');
    expect(r1.statusCode, 200);
    expect(r1.bodyBytes, secondBytes);
    expect(
      r1.headers.value(HttpHeaders.contentTypeHeader),
      'application/octet-stream',
    );
    expect(session.downloads, 2);
    expect(session.isExhausted, isTrue);

    final r2 = await _request('$base/d/${session.token}/0');
    expect(r2.statusCode, 410);
    expect(r2.body, contains('исчерпан'));
  });

  test('неизвестный токен, путь, индекс и метод', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_test_',
    );
    final service = LanDropService(bindAddress: InternetAddress.loopbackIPv4);
    addTearDown(() async {
      await service.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final file = File(p.join(temp.path, 'file.txt'));
    await file.writeAsString('данные', flush: true);
    final session = await service.shareFiles([file], maxDownloads: 5);

    final base = _baseUrlOf(session.urls.first);
    expect((await _request('$base/d/unknown-token')).statusCode, 404);
    expect((await _request('$base/s/unknown-token')).statusCode, 404);
    expect((await _request('$base/unknown')).statusCode, 404);
    expect((await _request('$base/d/${session.token}/99')).statusCode, 404);
    expect((await _request('$base/d/${session.token}/abc')).statusCode, 404);
    final post = await _request('$base/d/${session.token}', method: 'POST');
    expect(post.statusCode, 405);
  });

  test('TTL: истёкшая ссылка отвечает 410', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_test_',
    );
    var now = DateTime.utc(2026, 12, 27, 12);
    final service = LanDropService(
      bindAddress: InternetAddress.loopbackIPv4,
      clock: () => now,
    );
    addTearDown(() async {
      await service.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final file = File(p.join(temp.path, 'file.txt'));
    await file.writeAsString('данные', flush: true);
    final session = await service.shareFiles(
      [file],
      ttl: const Duration(minutes: 10),
      maxDownloads: 3,
    );
    expect(session.isExpired, isFalse);
    expect((await _request(session.urls.first)).statusCode, 200);

    now = now.add(const Duration(minutes: 11));
    expect(session.isExpired, isTrue);
    expect(session.isActive, isFalse);

    final expired = await _request(session.urls.first);
    expect(expired.statusCode, 410);
    expect(expired.body, contains('истёк'));
    final landing = await _request(session.landingUrl);
    expect(landing.statusCode, 410);
  });

  test('stop закрывает сервер, share после stop перезапускает, dispose идемпотентен', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_test_',
    );
    final service = LanDropService(bindAddress: InternetAddress.loopbackIPv4);
    addTearDown(() async {
      await service.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final file = File(p.join(temp.path, 'file.txt'));
    await file.writeAsString('данные', flush: true);
    final firstSession = await service.shareFiles([file], maxDownloads: 2);
    final firstUrl = firstSession.urls.first;
    expect((await _request(firstUrl)).statusCode, 200);

    await service.stop();
    expect(service.isRunning, isFalse);
    expect(service.boundPort, isNull);
    expect(firstSession.isClosed, isTrue);
    expect(service.sessions, isEmpty);
    await expectLater(_request(firstUrl), throwsA(anything));

    final secondSession = await service.shareFiles([file], maxDownloads: 1);
    expect(service.isRunning, isTrue);
    expect((await _request(secondSession.urls.first)).statusCode, 200);

    await service.dispose();
    await service.dispose();
    expect(service.isRunning, isFalse);
    expect(secondSession.isClosed, isTrue);

    final thirdSession = await service.shareFiles([file], maxDownloads: 1);
    expect(service.isRunning, isTrue);
    expect((await _request(thirdSession.urls.first)).statusCode, 200);
  });

  test(
    'валидация входа: пустой список, отсутствие, каталог, пустой файл, лимиты',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_lan_drop_test_',
      );
      final service = LanDropService(bindAddress: InternetAddress.loopbackIPv4);
      addTearDown(() async {
        await service.dispose();
        if (await temp.exists()) await temp.delete(recursive: true);
      });

      final file = File(p.join(temp.path, 'ok.txt'));
      await file.writeAsString('ok', flush: true);
      final directory = Directory(p.join(temp.path, 'folder'));
      await directory.create();
      final emptyFile = File(p.join(temp.path, 'empty.txt'));
      await emptyFile.writeAsBytes(const <int>[], flush: true);

      await expectLater(
        service.shareFiles(const <File>[]),
        throwsA(isA<LanDropException>()),
      );
      await expectLater(
        service.shareFiles([File(p.join(temp.path, 'missing.txt'))]),
        throwsA(isA<LanDropException>()),
      );
      await expectLater(
        service.shareFiles([File(directory.path)]),
        throwsA(isA<LanDropException>()),
      );
      await expectLater(
        service.shareFiles([emptyFile]),
        throwsA(isA<LanDropException>()),
      );
      await expectLater(
        service.shareFiles([file], maxDownloads: 0),
        throwsA(isA<LanDropException>()),
      );
      await expectLater(
        service.shareFiles([file], ttl: Duration.zero),
        throwsA(isA<LanDropException>()),
      );
      expect(service.isRunning, isFalse);
    },
  );

  test('занятый порт приводит к LanDropException', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_test_',
    );
    final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final service = LanDropService(
      port: blocker.port,
      bindAddress: InternetAddress.loopbackIPv4,
    );
    addTearDown(() async {
      await service.dispose();
      await blocker.close();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final file = File(p.join(temp.path, 'file.txt'));
    await file.writeAsString('данные', flush: true);
    await expectLater(
      service.shareFiles([file]),
      throwsA(isA<LanDropException>()),
    );
    expect(service.isRunning, isFalse);
  });

  test('токены и идентификаторы сессий уникальны и непредсказуемы', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_test_',
    );
    final service = LanDropService(bindAddress: InternetAddress.loopbackIPv4);
    addTearDown(() async {
      await service.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    final file = File(p.join(temp.path, 'file.txt'));
    await file.writeAsString('данные', flush: true);
    final first = await service.shareFiles([file], maxDownloads: 1);
    final second = await service.shareFiles([file], maxDownloads: 1);

    expect(first.token, isNot(second.token));
    expect(first.id, isNot(second.id));
    expect(first.token.length, greaterThanOrEqualTo(22));
    expect(first.qrPayload, isNotEmpty);
    expect(first.urls, hasLength(1));
    expect((await _request(first.urls.first)).statusCode, 200);
    expect((await _request(second.urls.first)).statusCode, 200);
  });

  test(
    'HTTPS: TLS-контекст, https-ссылки, скачивание и переключение',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_lan_drop_tls_test_',
      );
      final cert = await generateApiTlsCertificate();
      var tlsEnabled = true;
      final service = LanDropService(
        bindAddress: InternetAddress.loopbackIPv4,
        tlsContextLoader: () async =>
            tlsEnabled ? cert.toServerContext() : null,
      );
      addTearDown(() async {
        await service.dispose();
        if (await temp.exists()) await temp.delete(recursive: true);
      });

      final content = utf8.encode('Секретный файл по HTTPS\n');
      final file = File(p.join(temp.path, 'secret.txt'));
      await file.writeAsBytes(content, flush: true);

      final session = await service.shareFiles([file], maxDownloads: 1);
      expect(service.isTls, isTrue);
      expect(session.urls, hasLength(1));
      expect(session.urls.single, startsWith('https://127.0.0.1:'));
      expect(session.landingUrl, startsWith('https://127.0.0.1:'));
      final trusted = HttpClient(context: cert.toClientTrustContext())
        ..connectionTimeout = const Duration(seconds: 5);
      try {
        final request = await trusted.getUrl(Uri.parse(session.urls.single));
        final response = await request.close();
        expect(response.statusCode, 200);
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response) {
          builder.add(chunk);
        }
        expect(builder.takeBytes(), content);
      } finally {
        trusted.close(force: true);
      }

      // Переключение на HTTP по invalidation (например, отключение HTTPS API).
      tlsEnabled = false;
      service.invalidateTls();
      final plain = await service.shareFiles([file], maxDownloads: 1);
      expect(service.isTls, isFalse);
      expect(plain.urls.single, startsWith('http://127.0.0.1:'));
      expect((await _request(plain.urls.single)).statusCode, 200);
    },
  );

  test(
    'HTTPS: недоступный/истёкший контекст — явная ошибка без отката на HTTP',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_lan_drop_tls_fail_',
      );
      final file = File(p.join(temp.path, 'secret.txt'));
      await file.writeAsBytes(utf8.encode('секрет'), flush: true);

      final expired = LanDropService(
        bindAddress: InternetAddress.loopbackIPv4,
        tlsRequired: true,
        tlsContextLoader: () async =>
            throw const LanDropTlsUnavailableException(
              'HTTPS для LAN Drop включён, но срок действия сертификата истёк. '
              'Обновите сертификат в настройках HTTPS.',
            ),
      );
      final noLoader = LanDropService(
        bindAddress: InternetAddress.loopbackIPv4,
        tlsRequired: true,
      );
      final nullContext = LanDropService(
        bindAddress: InternetAddress.loopbackIPv4,
        tlsRequired: true,
        tlsContextLoader: () async => null,
      );
      final loaderError = LanDropService(
        bindAddress: InternetAddress.loopbackIPv4,
        tlsRequired: true,
        tlsContextLoader: () async => throw StateError('битый PEM'),
      );
      addTearDown(() async {
        await expired.dispose();
        await noLoader.dispose();
        await nullContext.dispose();
        await loaderError.dispose();
        if (await temp.exists()) await temp.delete(recursive: true);
      });

      await expectLater(
        expired.shareFiles([file]),
        throwsA(
          isA<LanDropException>().having(
            (error) => error.message,
            'message',
            allOf(contains('сертификат'), contains('истёк')),
          ),
        ),
      );
      expect(expired.isRunning, isFalse);
      expect(expired.sessions, isEmpty);

      await expectLater(
        noLoader.shareFiles([file]),
        throwsA(
          isA<LanDropException>().having(
            (error) => error.message,
            'message',
            allOf(contains('HTTPS'), contains('не настроен')),
          ),
        ),
      );
      expect(noLoader.isRunning, isFalse);

      await expectLater(
        nullContext.shareFiles([file]),
        throwsA(
          isA<LanDropException>().having(
            (error) => error.message,
            'message',
            allOf(contains('HTTPS'), contains('недоступен или истёк')),
          ),
        ),
      );
      expect(nullContext.isRunning, isFalse);
      expect(nullContext.sessions, isEmpty);

      await expectLater(
        loaderError.shareFiles([file]),
        throwsA(
          isA<LanDropException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('Не удалось подготовить HTTPS'),
              contains('битый PEM'),
            ),
          ),
        ),
      );
      expect(loaderError.isRunning, isFalse);
    },
  );

  test('HTTPS: ошибка обновления сертификата не создаёт HTTP-сессию и не ломает TLS-сервер', () async {
    final temp = await Directory.systemTemp.createTemp(
      'omniforge_lan_drop_tls_switch_fail_',
    );
    final cert = await generateApiTlsCertificate();
    var tlsBroken = false;
    final service = LanDropService(
      bindAddress: InternetAddress.loopbackIPv4,
      tlsContextLoader: () async {
        if (tlsBroken) {
          throw const LanDropTlsUnavailableException(
            'HTTPS для LAN Drop включён, но TLS-сертификат недоступен или '
            'истёк. Переход на HTTP без шифрования не выполняется.',
          );
        }
        return cert.toServerContext();
      },
    );
    addTearDown(() async {
      await service.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final file = File(p.join(temp.path, 'secret.txt'));
    await file.writeAsBytes(utf8.encode('секрет'), flush: true);

    final session = await service.shareFiles([file], maxDownloads: 2);
    expect(service.isTls, isTrue);
    expect(session.urls.single, startsWith('https://127.0.0.1:'));

    tlsBroken = true;
    service.invalidateTls();
    await expectLater(
      service.shareFiles([file], maxDownloads: 2),
      throwsA(
        isA<LanDropException>().having(
          (error) => error.message,
          'message',
          contains('Переход на HTTP без шифрования не выполняется'),
        ),
      ),
    );
    // Новых сессий нет, сервер не переключился на HTTP.
    expect(service.sessions, hasLength(1));
    expect(service.sessions.single.token, session.token);
    expect(service.isTls, isTrue);
    expect(
      service.sessions.single.urls.single,
      startsWith('https://127.0.0.1:'),
    );
  });
}
