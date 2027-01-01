import '../../core/deps/dependency_catalog.dart';
import '../../engines/base_engine.dart';
import 'tool_catalog.dart';

/// Готовность инструмента к работе: все ли нужные компоненты доступны.
enum ToolReadiness {
  /// Все требуемые компоненты установлены (или инструменту они не нужны).
  ready,

  /// Не хватает хотя бы одного компонента из `kDependencyPackages`.
  missing,
}

/// Сопоставляет инструмент с пакетами компонентов, которые ему нужны.
///
/// Связь берётся из [DependencyPackage.applicationPaths] — там перечислены
/// ключи заголовков инструментов, для которых предназначен пакет. Пакеты
/// без привязки к инструменту (например, чисто настольные) игнорируются.
List<DependencyPackage> requiredPackagesForTool(ToolEntry tool) {
  return <DependencyPackage>[
    for (final package in kDependencyPackages)
      if (package.applicationPaths.contains(tool.titleKey)) package,
  ];
}

/// Карта «пакет → идентификаторы движков Android-сборки», которые заменяют
/// настольные sidecar-компоненты.
const Map<String, List<String>> _androidNativeEngineOverrides =
    <String, List<String>>{
      'pdf': <String>['android_pdfbox'],
      'graphics': <String>['android_image_codecs'],
      'ocr': <String>['onnxruntime_android'],
    };

/// Определяет готовность инструментов по результатам health-check движков.
class ToolReadinessResolver {
  ToolReadinessResolver({
    required List<EngineHealth> healths,
    this.isAndroid = false,
  }) : _availableEngineIds = <String>{
         for (final health in healths)
           if (health.available) health.engineId,
       };

  /// Идентификаторы движков, доступных по результатам проверки.
  final Set<String> _availableEngineIds;

  /// На Android часть настольных компонентов заменена встроенными движками.
  final bool isAndroid;

  /// Установлен ли пакет компонента.
  bool isPackageReady(DependencyPackage package) {
    if (_allAvailable(package.engineIds)) return true;
    if (!isAndroid) return false;
    final nativeIds = _androidNativeEngineOverrides[package.id];
    if (nativeIds == null) return false;
    return _allAvailable(nativeIds);
  }

  /// Готовность конкретного инструмента.
  ToolReadiness readinessFor(ToolEntry tool) {
    for (final package in requiredPackagesForTool(tool)) {
      if (!isPackageReady(package)) return ToolReadiness.missing;
    }
    return ToolReadiness.ready;
  }

  /// Готовность всех инструментов каталога.
  Map<String, ToolReadiness> readinessForAll(Iterable<ToolEntry> tools) {
    return <String, ToolReadiness>{
      for (final tool in tools) tool.id: readinessFor(tool),
    };
  }

  bool _allAvailable(List<String> engineIds) {
    if (engineIds.isEmpty) return true;
    for (final id in engineIds) {
      if (!_availableEngineIds.contains(id)) return false;
    }
    return true;
  }
}
