@TestOn('windows')
@Tags(['windows'])
library;

import 'dart:io';

import 'package:omnyshell/omnyshell_client.dart';
import 'package:omnyshell/omnyshell_node.dart';
import 'package:test/test.dart';

/// Runs the system `:` commands' PowerShell scripts on a real Windows shell,
/// the way `omnyshell local` does (`nodeExec` = [localExec]), with the home
/// and `OMNYSHELL_HOME` pointed at a temp directory so profile writes stay
/// inside it. The POSIX counterpart is `system_commands_local_test.dart`.
void main() {
  late Directory home;
  late ProcessShellBackend backend;

  setUp(() {
    home = Directory.systemTemp.createTempSync('omnyshell-system-cmds');
    backend = ProcessShellBackend(
      baseEnvironment: {'OMNYSHELL_HOME': home.path},
    );
  });

  tearDown(() {
    try {
      home.deleteSync(recursive: true);
    } on FileSystemException {
      // A just-killed process may still hold a handle briefly; leave it.
    }
  });

  Future<List<String>> run(String line, {String? cwd}) async {
    final out = <String>[];
    final context = LocalCommandContext(
      node: NodeDescriptor(
        id: NodeId('local'),
        displayName: 'local',
        platform: PlatformInfo(
          os: 'windows',
          arch: 'x64',
          agentVersion: '0',
          hostname: 'local',
        ),
        online: true,
      ),
      startedAt: DateTime.now(),
      writeLine: out.add,
      shellFamily: ShellFamily.powershell,
      currentRemoteCwd: cwd == null ? null : () => cwd,
      nodeExec: (command, {shellFamily, cwd}) =>
          localExec(backend, command, shellFamily: shellFamily, cwd: cwd),
    );
    await LocalCommandRegistry.withLocalDefaults().handle(line, context);
    return out;
  }

  test(':find filters by extension and skips dot-directories', () async {
    final root = '${home.path}\\tree';
    for (final f in ['a.cs', 'b.txt', 'src\\c.cs', '.hidden\\d.cs']) {
      File('$root\\$f').createSync(recursive: true);
    }
    final out = await run(':find --ext cs', cwd: root);
    expect(out, unorderedEquals(['a.cs', 'src\\c.cs']));
    final limited = await run(':find --ext cs --limit 1', cwd: root);
    expect(limited.last, contains('more than 1 matches'));
  });

  test(':ps lists a process and :kill stops it by PID', () async {
    final sleeper = await Process.start('powershell.exe', [
      '-NoProfile',
      '-Command',
      'Start-Sleep -Seconds 300',
    ]);
    addTearDown(sleeper.kill);
    final ps = await run(':ps --pid ${sleeper.pid} --full');
    expect(ps.any((l) => l.contains('${sleeper.pid}')), isTrue, reason: '$ps');
    expect(await run(':kill ${sleeper.pid}'), ['Stopped ${sleeper.pid}']);
    await sleeper.exitCode.timeout(const Duration(seconds: 10));
  });

  test(':ps --mine looks owners up', () async {
    final out = await run(':ps --mine -n 5');
    expect(out.last, contains('matching'));
  });

  test(':ips --local --all lists the loopback address', () async {
    final out = await run(':ips --local --all');
    expect(out.first, 'Local addresses:');
    expect(out.any((l) => l.contains('127.0.0.1')), isTrue, reason: '$out');
  });

  test(':env --permanent writes and reads the profile', () async {
    expect(await run(':env set GREETING "hi there" --permanent'), [
      'Set GREETING in ${home.path}\\.omnyshell\\profile.yaml (new sessions)',
    ]);
    expect(await run(':env get GREETING --permanent'), ['hi there']);
    await run(':path add C:\\tools --permanent');
    expect(
      NodeProfile.readRaw('${home.path}\\.omnyshell\\profile.yaml')['PATH'],
      r'C:\tools;${PATH}',
    );
  });

  test(':pkg which finds winget, scoop or choco when present', () async {
    final out = await run(':pkg which');
    expect(
      out.single,
      anyOf(
        startsWith('winget'),
        startsWith('scoop'),
        startsWith('choco'),
        contains('no package manager found'),
      ),
    );
  });
}
