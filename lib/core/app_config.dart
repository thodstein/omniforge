/// Конфигурация приложения: репозиторий, источники обновлений, зеркала, порт локального API.
///
/// Значения по умолчанию соответствуют `docs/08_UPDATES.md` и `INTEGRATION_API.md`.
/// Переопределяются во время сборки через `--dart-define`.
class AppConfig {
  AppConfig._();

  static const String appName = 'OmniForge';
  static const String repoSlug = 'thodstein/omniforge';
  static const String repoUrl = 'https://github.com/$repoSlug';
  static const String updateManifestName = 'omniforge_update.json';
  static const String updateMirrorBranch = 'updates';

  /// Ветка-зеркало CDN: целые файлы ≤ 19 МиБ и части больших файлов (jsDelivr/raw.githack/raw).
  static const String cdnBranch = 'dist';

  /// CDN-кандидаты для файла/части из ветки [cdnBranch]:
  /// raw.githack → raw.githubusercontent → jsDelivr.
  ///
  /// raw.githack отдаёт свежее содержимое ветки сразу, а jsDelivr может некоторое
  /// время отдавать закэшированный branch alias (устаревший файл отсеивается по
  /// SHA-256, и клиент переходит к следующему кандидату).
  static List<String> cdnUrlsFor(String fileName) {
    final encoded = Uri.encodeComponent(fileName);
    return <String>[
      'https://raw.githack.com/$repoSlug/$cdnBranch/$encoded',
      'https://raw.githubusercontent.com/$repoSlug/$cdnBranch/$encoded',
      'https://cdn.jsdelivr.net/gh/$repoSlug@$cdnBranch/$encoded',
    ];
  }

  /// Порт локального REST/WebSocket API по умолчанию (INTEGRATION_API.md).
  static const int localApiPort = 48920;

  /// Идентификатор MethodChannel для установки APK-обновления на Android.
  static const String updaterChannel = 'com.thodstein.omniforge/updater';

  /// Идентификатор MethodChannel для Share Intent на Android.
  static const String shareChannel = 'com.thodstein.omniforge/share';

  static const String _manifestUrlsDefine = String.fromEnvironment(
    'OMNIFORGE_UPDATE_MANIFEST_URLS',
  );
  static const String _mirrorTemplatesDefine = String.fromEnvironment(
    'OMNIFORGE_UPDATE_MIRROR_TEMPLATES',
  );
  static const String _versionDefine = String.fromEnvironment('APP_VERSION');
  static const String _buildDefine = String.fromEnvironment('APP_BUILD');

  /// Источники манифеста обновлений в порядке приоритета (опрашиваются параллельно).
  static List<String> get manifestUrls {
    if (_manifestUrlsDefine.trim().isNotEmpty) {
      return _splitList(_manifestUrlsDefine);
    }
    return [
      // raw.githack (Cloudflare) отдаёт свежий контент ветки сразу; jsDelivr кэширует
      // branch-alias дольше, поэтому оставлен дополнительным источником (клиент выбирает
      // самый свежий манифест из всех ответивших).
      'https://raw.githack.com/$repoSlug/$updateMirrorBranch/$updateManifestName',
      'https://raw.githubusercontent.com/$repoSlug/$updateMirrorBranch/$updateManifestName',
      'https://cdn.jsdelivr.net/gh/$repoSlug@$updateMirrorBranch/$updateManifestName',
      'https://github.com/$repoSlug/releases/download/auto-latest/$updateManifestName',
      'https://github.com/$repoSlug/releases/latest/download/$updateManifestName',
    ];
  }

  /// Ветка и манифест компонентов (установка по явной кнопке из нашего репозитория).
  static const String depsBranch = 'deps';
  static const String depsManifestName = 'dependencies.json';
  static const String depsReleaseTag = 'deps-latest';

  /// Источники манифеста компонентов в порядке приоритета.
  static List<String> get dependencyManifestUrls => <String>[
    'https://raw.githack.com/$repoSlug/$depsBranch/$depsManifestName',
    'https://raw.githubusercontent.com/$repoSlug/$depsBranch/$depsManifestName',
    'https://cdn.jsdelivr.net/gh/$repoSlug@$depsBranch/$depsManifestName',
    'https://github.com/$repoSlug/releases/download/$depsReleaseTag/$depsManifestName',
  ];

  /// Шаблоны зеркал для скачивания файлов (`{url}` подставляется как есть).
  static List<String> get mirrorTemplates {
    if (_mirrorTemplatesDefine.trim().isNotEmpty) {
      return _splitList(_mirrorTemplatesDefine);
    }
    return const [
      'https://gh-proxy.com/{url}',
      'https://ghproxy.net/{url}',
      'https://gh-proxy.org/{url}',
      'https://ghfile.geekertao.top/{url}',
    ];
  }

  /// Версия, переданная при сборке (пустая строка, если не задана).
  static String get buildVersion => _versionDefine.trim();

  /// Номер сборки, переданный при сборке (0, если не задан).
  static int get buildNumber => int.tryParse(_buildDefine.trim()) ?? 0;

  static List<String> _splitList(String raw) {
    return raw
        .split(RegExp(r'[,\n]'))
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }
}
