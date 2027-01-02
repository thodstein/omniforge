import 'dart:io';

import 'package:omniforge/integration/cli/twctl.dart';

Future<void> main(List<String> args) async {
  exitCode = await runTwctl(args, stdout: stdout, stderr: stderr);
  await stdout.flush();
  await stderr.flush();
}
