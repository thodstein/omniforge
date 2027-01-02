import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

List<File> _sources(String root, List<String> extensions) {
  if (!Directory(root).existsSync()) return const <File>[];
  return Directory(root)
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((file) => extensions.any(file.path.endsWith))
      .toList();
}

String _rel(File file) =>
    p.relative(file.path, from: Directory.current.path).replaceAll('\\', '/');

/// Аудит Этапа 7 (SPEC §7): Offline-First / Zero Telemetry / Clean Trace.
///
/// Тест статически фиксирует инварианты, которые легко случайно нарушить:
/// * в зависимостях и разрешённых пакетах нет SDK телеметрии/аналитики;
/// * сетевые клиенты Dart ограничены явной проверкой обновлений, локальным
///   API/LAN Drop (серверы) и CLI (клиент к локальному API);
/// * внешние хосты в `lib/` — только зеркала обновлений и XML-неймспейсы;
/// * в манифесте Android удалены телеметрия ONNX Runtime и лишнее разрешение,
///   а экспортируемые компоненты ограничены и защищены permission.
void main() {
  group('Аудит Этапа 7: Zero Telemetry (Offline-First)', () {
    test('в зависимостях pubspec и pubspec.lock нет SDK телеметрии', () {
      final pubspec = File('pubspec.yaml').readAsStringSync().toLowerCase();
      final lock = File('pubspec.lock').readAsStringSync();
      const bannedFragments = <String>[
        'firebase',
        'sentry',
        'amplitude',
        'mixpanel',
        'segment',
        'appsflyer',
        'onesignal',
        'bugsnag',
        'datadog',
        'newrelic',
        'google_analytics',
        'posthog',
        'crashlytics',
        'instabug',
        'countly',
        'matomo',
        'umami',
        'plausible',
        'logrocket',
        'smartlook',
        'hotjar',
        'appmetrica',
        'branch_metadata',
        'adjust',
        'telemetry',
        'analytics',
      ];
      for (final fragment in bannedFragments) {
        expect(
          pubspec.contains(fragment),
          isFalse,
          reason: 'pubspec.yaml содержит запрещённый фрагмент «$fragment»',
        );
      }
      final packageNames = RegExp(
        r'^  ([a-z0-9_]+):',
        multiLine: true,
      ).allMatches(lock).map((match) => match.group(1)!).toSet();
      expect(packageNames, isNotEmpty);
      for (final name in packageNames) {
        for (final fragment in bannedFragments) {
          expect(
            name.contains(fragment),
            isFalse,
            reason:
                'pubspec.lock содержит пакет «$name» (фрагмент «$fragment»)',
          );
        }
      }
    });

    test('сетевые клиенты Dart строго ограничены', () {
      final httpImporters = <String>{};
      final rawHttpClients = <String>{};
      final socketClients = <String>{};
      final serverBinders = <String>{};
      for (final file in _sources('lib', const <String>['.dart'])) {
        final rel = _rel(file);
        final source = file.readAsStringSync();
        if (RegExp(r'''import\s+['"]package:http/''').hasMatch(source)) {
          httpImporters.add(rel);
        }
        if (source.contains('HttpClient(')) rawHttpClients.add(rel);
        if (RegExp(r'\b(?:Raw)?Socket\.connect\(').hasMatch(source) ||
            source.contains('WebSocket.connect(')) {
          socketClients.add(rel);
        }
        if (RegExp(r'\b(?:HttpServer|ServerSocket)\.bind\(').hasMatch(source)) {
          serverBinders.add(rel);
        }
      }
      expect(httpImporters, <String>{
        'lib/core/providers.dart',
        'lib/features/updates/update_service.dart',
        // Установка компонентов — только по явной кнопке и только с доменов
        // нашего репозитория (DependencyInstaller.allowedHosts).
        'lib/core/deps/dependency_installer.dart',
        // RFC 3161 метка времени: запрос только на явно указанный пользователем
        // timestampUrl (по умолчанию сеть не используется).
        'lib/core/pdf/pdf_timestamp.dart',
      });
      expect(rawHttpClients, <String>{
        // CLI — HTTP-клиент к локальному API.
        'lib/integration/cli/omniforge_cli.dart',
        // Локальные webhooks — POST только на loopback (validateWebhookUrl),
        // редиректы запрещены (followRedirects = false).
        'lib/integration/api/webhooks.dart',
      });
      expect(socketClients, isEmpty);
      expect(serverBinders, <String>{
        'lib/integration/api/local_api_server.dart',
        'lib/integration/lan_drop/lan_drop_service.dart',
      });
    });

    test('внешние URL в lib ограничены зеркалами обновлений и XML', () {
      const allowedHosts = <String>{
        // Локальные адреса API/LAN Drop/CLI.
        '127.0.0.1',
        'localhost',
        'host',
        '<ip>',
        '<ipv4>',
        // Зеркала обновлений (только по кнопке «Проверить обновления»).
        'raw.githack.com',
        'raw.githubusercontent.com',
        'cdn.jsdelivr.net',
        'github.com',
        'gh-proxy.com',
        'ghproxy.net',
        'gh-proxy.org',
        'ghfile.geekertao.top',
        // XML-неймспейсы и схемы (не сетевые запросы).
        'ns.adobe.com',
        'omniforge.local',
        'purl.org',
        'schemas.openxmlformats.org',
        'www.aiim.org',
        'www.color.org',
        'www.gribuser.ru',
        'www.idpf.org',
        'www.w3.org',
      };
      final urlPattern = RegExp(r'https?://([A-Za-z0-9._<>-]+)');
      final found = <String, Set<String>>{};
      for (final file in _sources('lib', const <String>['.dart'])) {
        final source = file.readAsStringSync();
        for (final match in urlPattern.allMatches(source)) {
          final host = match.group(1)!.toLowerCase();
          found.putIfAbsent(host, () => <String>{}).add(_rel(file));
        }
      }
      for (final entry in found.entries) {
        expect(
          allowedHosts.contains(entry.key),
          isTrue,
          reason:
              'Недопустимый внешний хост «${entry.key}» в ${entry.value.join(', ')}',
        );
      }
      // Ключевые зеркала обновлений действительно находятся в app_config.
      expect(found['raw.githubusercontent.com'], <String>{
        'lib/core/app_config.dart',
      });
    });

    test('в lib, android и windows нет доменов/пакетов телеметрии', () {
      const forbidden = <String>[
        'google-analytics',
        'googletagmanager',
        'firebaseio',
        'sentry.io',
        'amplitude.com',
        'mixpanel.com',
        'segment.io',
        'appsflyer.com',
        'onesignal.com',
        'bugsnag.com',
        'datadoghq',
        'newrelic',
        'mc.yandex',
        'metrica.yandex',
        'appmetrica',
        'doubleclick',
        'facebook.com/tr',
        'app-measurement',
        'crashlytics.com',
      ];
      final files = <File>[
        ..._sources('lib', const <String>['.dart']),
        ..._sources('android/app/src/main', const <String>[
          '.kt',
          '.java',
          '.xml',
        ]),
        ..._sources('windows/runner', const <String>[
          '.cpp',
          '.h',
          '.rc',
          '.cmake',
        ]),
      ];
      expect(files, isNotEmpty);
      for (final file in files) {
        final lower = file.readAsStringSync().toLowerCase();
        for (final marker in forbidden) {
          expect(
            lower.contains(marker),
            isFalse,
            reason: '${_rel(file)} содержит «$marker»',
          );
        }
      }
    });

    test('AndroidManifest удаляет телеметрию ORT и ограничивает экспорт', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(
        manifest,
        matches(
          RegExp(
            r'<provider\s+android:name="ai\.onnxruntime\.TelemetryInitializer"\s+tools:node="remove"',
          ),
        ),
      );
      expect(
        manifest,
        matches(
          RegExp(
            r'<uses-permission\s+android:name="android\.permission\.ACCESS_NETWORK_STATE"\s+tools:node="remove"',
          ),
        ),
      );
      expect(
        manifest,
        matches(
          RegExp(
            r'<provider\s+android:name="androidx\.core\.content\.FileProvider"[\s\S]*?android:exported="false"[\s\S]*?android:grantUriPermissions="true"',
          ),
        ),
      );
      expect(
        manifest,
        matches(
          RegExp(
            r'<provider\s+android:name="\.OmniForgeContentProvider"[\s\S]*?android:exported="true"[\s\S]*?android:readPermission="com\.thodstein\.omniforge\.permission\.READ_RESULTS"[\s\S]*?android:grantUriPermissions="false"',
          ),
        ),
      );
      expect(
        manifest,
        matches(
          RegExp(
            r'<service\s+android:name="\.ScannerTileService"\s+android:exported="true"[\s\S]*?android:permission="android\.permission\.BIND_QUICK_SETTINGS_TILE"',
          ),
        ),
      );
      expect(
        manifest,
        matches(
          RegExp(
            r'<service\s+android:name="\.ForegroundService"\s+android:exported="false"',
          ),
        ),
      );
    });
  });
}
