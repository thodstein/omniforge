import '../bin/omniforge_cli.dart' as cli;

/// Точка входа для `dart compile exe`: в отличие от `bin/`, каталог `tool/`
/// не активирует build hooks Flutter-пакета (sqlite3/objective_c), а CLI
/// использует только `dart:*` и не требует нативных ассетов.
Future<void> main(List<String> args) async {
  await cli.main(args);
}
