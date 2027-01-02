import '../bin/twctl.dart' as cli;

/// Точка входа для `dart compile exe`: каталог `tool/` не активирует build hooks
/// Flutter-пакета (sqlite3/objective_c), а `twctl` использует только `dart:*`,
/// `package:image` и `package:path`.
Future<void> main(List<String> args) async {
  await cli.main(args);
}
