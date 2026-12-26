import 'dart:io';

import 'package:omniforge/integration/cli/omniforge_cli.dart';

Future<void> main(List<String> args) async {
  exitCode = await runOmniforgeCli(args, stdout: stdout, stderr: stderr);
  await stdout.flush();
  await stderr.flush();
}
