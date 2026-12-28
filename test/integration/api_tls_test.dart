import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/api_tls.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:omniforge/integration/cli/omniforge_cli.dart';
import 'package:path/path.dart' as p;

void main() {
  group('ApiTlsCertificate', () {
    test('генерация самоподписанного сертификата и сериализация', () async {
      final cert = await generateApiTlsCertificate(
        dnsNames: const <String>['localhost'],
        ipAddresses: const <String>['127.0.0.1', '::1'],
      );
      expect(cert.certificatePem, contains('BEGIN CERTIFICATE'));
      expect(cert.privateKeyPem, contains('PRIVATE KEY'));
      expect(cert.fingerprintSha256, hasLength(64));
      expect(
        RegExp(r'^[0-9a-f]{64}$').hasMatch(cert.fingerprintSha256),
        isTrue,
      );
      expect(cert.fingerprintColon, contains(':'));
      expect(cert.subjectAltNames, <String>[
        'DNS:localhost',
        'IP:127.0.0.1',
        'IP:::1',
      ]);
      expect(cert.isExpired, isFalse);
      expect(
        cert.notAfter.difference(cert.notBefore).inDays,
        greaterThanOrEqualTo(820),
      );

      final restored = ApiTlsCertificate.fromStorageJson(cert.toStorageJson());
      expect(restored, isNotNull);
      expect(restored!.fingerprintSha256, cert.fingerprintSha256);
      expect(restored.subjectAltNames, cert.subjectAltNames);
      expect(restored.toServerContext(), isA<SecurityContext>());
      expect(restored.toClientTrustContext(), isA<SecurityContext>());

      expect(ApiTlsCertificate.fromStorageJson('not json'), isNull);
      expect(
        ApiTlsCertificate.fromStorageJson('{"certificate_pem":"x"}'),
        isNull,
      );
    });

    test('валидация параметров генерации и истёкший сертификат', () async {
      await expectLater(
        generateApiTlsCertificate(validityDays: 0),
        throwsArgumentError,
      );
      await expectLater(
        generateApiTlsCertificate(validityDays: 5000),
        throwsArgumentError,
      );
      await expectLater(
        generateApiTlsCertificate(ipAddresses: const <String>['999.1.1.1']),
        throwsArgumentError,
      );
      await expectLater(
        generateApiTlsCertificate(dnsNames: const <String>['bad host!']),
        throwsArgumentError,
      );
      await expectLater(
        generateApiTlsCertificate(
          dnsNames: const <String>[],
          ipAddresses: const <String>[],
        ),
        throwsArgumentError,
      );
      await expectLater(
        generateApiTlsCertificate(commonName: ''),
        throwsArgumentError,
      );

      final expired = await generateApiTlsCertificate(
        validityDays: 1,
        notBefore: DateTime.now().subtract(const Duration(days: 3)),
      );
      expect(expired.isExpired, isTrue);
    });
  });

  test('LocalApiServer с HTTPS: handshake, авторизация и URL', () async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_tls_');
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(database: db, tempFileManager: tempManager);
    final cert = await generateApiTlsCertificate();
    const token = 'tls-test-token';
    final server = LocalApiServer(
      database: db,
      queue: queue,
      config: ApiConfig(
        port: 0,
        token: token,
        securityContext: cert.toServerContext(),
      ),
      allowedRoots: <String>[sandbox.path],
    );
    final client = HttpClient(context: cert.toClientTrustContext())
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      await server.start();
      expect(server.isTls, isTrue);
      expect(server.loopbackUrl, startsWith('https://127.0.0.1:'));
      final port = server.port!;

      final healthReq = await client.getUrl(
        Uri.parse('https://127.0.0.1:$port/api/v1/health'),
      );
      final healthResp = await healthReq.close();
      expect(healthResp.statusCode, 200);
      final healthJson = jsonDecode(await utf8.decodeStream(healthResp)) as Map;
      expect(healthJson['status'], 'ready');

      final unauthReq = await client.getUrl(
        Uri.parse('https://127.0.0.1:$port/api/v1/presets'),
      );
      final unauthResp = await unauthReq.close();
      await unauthResp.drain<void>();
      expect(unauthResp.statusCode, 401);

      final authReq = await client.getUrl(
        Uri.parse('https://127.0.0.1:$port/api/v1/presets'),
      );
      authReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final authResp = await authReq.close();
      expect(authResp.statusCode, 200);
      await authResp.drain<void>();

      // Обычный HTTP-клиент не сможет установить доверие к self-signed.
      final strictClient = HttpClient()
        ..connectionTimeout = const Duration(seconds: 5);
      try {
        await expectLater(() async {
          final req = await strictClient.getUrl(
            Uri.parse('https://127.0.0.1:$port/api/v1/health'),
          );
          final resp = await req.close();
          await resp.drain<void>();
        }(), throwsA(isA<HandshakeException>()));
      } finally {
        strictClient.close(force: true);
      }
    } finally {
      client.close(force: true);
      await server.stop();
      queue.dispose();
      await db.close();
      await sandbox.delete(recursive: true);
    }
  });

  test('CLI --ca-cert и --insecure работают с локальным HTTPS API', () async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_tls_cli_');
    final cert = await generateApiTlsCertificate();
    final certFile = File(p.join(sandbox.path, 'api-cert.pem'))
      ..writeAsStringSync(cert.certificatePem);
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      cert.toServerContext(),
    );
    final sub = server.listen((request) async {
      if (request.uri.path == '/api/v1/health') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'status': 'ready',
            'version': '0.1.0',
            'host_platform': 'test',
            'engines': <String, Object?>{},
            'max_concurrent_jobs': 1,
          }),
        );
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    try {
      final baseUrl = 'https://127.0.0.1:${server.port}';
      Future<({int code, String out, String err})> run(
        List<String> args,
      ) async {
        final out = StringBuffer();
        final err = StringBuffer();
        final code = await runOmniforgeCli(
          args,
          stdout: out,
          stderr: err,
          pollInterval: const Duration(milliseconds: 10),
        );
        return (code: code, out: out.toString(), err: err.toString());
      }

      final trusted = await run(<String>[
        '--api-url',
        baseUrl,
        '--ca-cert',
        certFile.path,
        'health',
        '--json',
      ]);
      expect(trusted.code, CliExitCode.ok, reason: trusted.err);
      expect(trusted.out, contains('"status":"ready"'));

      final viaEnv = await runWithEnv(baseUrl, certFile.path);
      expect(viaEnv, CliExitCode.ok);

      final insecure = await run(<String>[
        '--api-url',
        baseUrl,
        '--insecure',
        'health',
        '--json',
      ]);
      expect(insecure.code, CliExitCode.ok, reason: insecure.err);

      final untrusted = await run(<String>['--api-url', baseUrl, 'health']);
      expect(untrusted.code, CliExitCode.ioOrNetwork);
      expect(untrusted.err, contains('TLS'));

      final missingCert = await run(<String>[
        '--api-url',
        baseUrl,
        '--ca-cert',
        p.join(sandbox.path, 'missing.pem'),
        'health',
      ]);
      expect(missingCert.code, CliExitCode.usage);
      expect(missingCert.err, contains('--ca-cert'));
    } finally {
      await sub.cancel();
      await server.close(force: true);
      await sandbox.delete(recursive: true);
    }
  });
}

Future<int> runWithEnv(String baseUrl, String certPath) async {
  final out = StringBuffer();
  final err = StringBuffer();
  return runOmniforgeCli(
    const <String>['health', '--json'],
    stdout: out,
    stderr: err,
    environment: <String, String>{
      'OMNIFORGE_API_URL': baseUrl,
      'OMNIFORGE_API_CA_CERT': certPath,
    },
  );
}
