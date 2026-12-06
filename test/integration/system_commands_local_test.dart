@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:omnyshell/omnyshell_client.dart';
import 'package:omnyshell/omnyshell_node.dart';
import 'package:test/test.dart';

/// Runs the system `:` commands against this machine's real shell, the way
/// `omnyshell local` does (`nodeExec` = [localExec]), with `HOME` and
/// `OMNYSHELL_HOME` pointed at a temp directory so profile and rc-file writes
/// stay inside it.
/// Numbers the `sleep` copies the `:ps`/`:kill` tests start (see setUp).
var _sleeperCount = 0;

void main() {
  late Directory home;
  late ProcessShellBackend backend;

  setUp(() {
    home = Directory.systemTemp.createTempSync('omnyshell-system-cmds');
    backend = ProcessShellBackend(
      defaultShell: '/bin/sh',
      baseEnvironment: {
        'HOME': home.path,
        'OMNYSHELL_HOME': home.path,
        'SHELL': '/bin/zsh',
      },
    );
  });

  tearDown(() => home.deleteSync(recursive: true));

  /// Runs [line] and returns what it printed. [session] stands in for the
  /// live shell's quiet runner, recording what was sent to it.
  Future<List<String>> run(
    String line, {
    String? cwd,
    List<String>? session,
    Future<String> Function(String prompt)? readLine,
  }) async {
    final out = <String>[];
    final context = LocalCommandContext(
      node: NodeDescriptor(
        id: NodeId('local'),
        displayName: 'local',
        platform: PlatformInfo(
          os: Platform.operatingSystem,
          arch: 'x64',
          agentVersion: '0',
          hostname: 'local',
        ),
        online: true,
      ),
      startedAt: DateTime.now(),
      writeLine: out.add,
      shellFamily: ShellFamily.posix,
      currentRemoteCwd: cwd == null ? null : () => cwd,
      readLine: readLine,
      captureInSession: session == null
          ? null
          : (command) async {
              session.add(command);
              final r = await localExec(backend, command);
              return SessionCommandResult(
                exitCode: r.exitCode,
                output: r.stdoutText + r.stderrText,
              );
            },
      nodeExec: (command, {shellFamily, cwd}) =>
          localExec(backend, command, shellFamily: shellFamily, cwd: cwd),
    );
    await LocalCommandRegistry.withLocalDefaults().handle(line, context);
    return out;
  }

  group(':find', () {
    late String root;

    setUp(() {
      root = '${home.path}/tree';
      for (final f in [
        'a.dart',
        'b.yaml',
        'src/c.dart',
        'src/deep/d.dart',
        '.hidden/e.dart',
        'my file.txt',
      ]) {
        File('$root/$f').createSync(recursive: true);
      }
    });

    test(
      'finds by extension, relative to the cwd, skipping dot-dirs',
      () async {
        final out = await run(':find --ext dart', cwd: root);
        expect(
          out,
          unorderedEquals(['a.dart', 'src/c.dart', 'src/deep/d.dart']),
        );
      },
    );

    test('--hidden includes dot-directories', () async {
      final out = await run(':find --ext dart --hidden', cwd: root);
      expect(out, contains('.hidden/e.dart'));
    });

    test('a bare word matches anywhere in the name, with quoting', () async {
      expect(await run(':find "my f"', cwd: root), ['my file.txt']);
    });

    test('--depth and --type limit the search', () async {
      final out = await run(':find --depth 1 --type d', cwd: root);
      expect(out, ['src']);
    });

    test('an explicit directory is named and searched', () async {
      final out = await run(':find $root/src *.dart');
      expect(out.first, 'in $root/src:');
      expect(out.skip(1), unorderedEquals(['c.dart', 'deep/d.dart']));
    });

    test('--limit cuts the listing and says so', () async {
      final out = await run(':find --ext dart --limit 1', cwd: root);
      expect(out, hasLength(2));
      expect(out.last, contains('more than 1 matches'));
    });

    test('a missing directory is reported', () async {
      final out = await run(':find ${home.path}/nope/ x');
      expect(out.single, startsWith('find: '));
    });
  });

  group(':ps and :kill', () {
    late Process sleeper;
    late String name;

    setUp(() async {
      // A uniquely named long-running process, so killing by name cannot
      // touch any other process on the machine. Fresh per test, and short
      // enough (≤ 15 chars) that Linux does not truncate it.
      name = 'oms${pid % 100000}x${_sleeperCount++}';
      final exe = File('${home.path}/$name');
      if (Platform.isMacOS) {
        // A copy of `sleep`: macOS names a script's process after its
        // interpreter. It kills a copied platform binary on launch unless it
        // is re-signed ad hoc.
        File('/bin/sleep').copySync(exe.path);
        await Process.run('codesign', ['-f', '-s', '-', exe.path]);
      } else {
        // A script: Linux names its process after the script file, while a
        // renamed `sleep` may refuse to run (a multicall coreutils binary
        // picks its tool from argv[0]).
        exe.writeAsStringSync('#!/bin/sh\nwhile :; do sleep 1; done\n');
      }
      await Process.run('chmod', ['+x', exe.path]);
      sleeper = await Process.start(exe.path, ['300']);
    });

    tearDown(() => sleeper.kill(ProcessSignal.sigkill));

    test(':ps filters by name and shows the process', () async {
      final out = await run(':ps $name --full');
      expect(out.first, startsWith('    PID'));
      expect(out.any((l) => l.contains('${sleeper.pid}')), isTrue);
      expect(out.last, startsWith('1 of 1 matching'));
    });

    test(':ps --mine keeps the current user', () async {
      final out = await run(':ps $name --mine');
      expect(out.any((l) => l.contains('${sleeper.pid}')), isTrue);
    });

    test(':kill by name lists, confirms and stops the process', () async {
      final prompts = <String>[];
      final out = await run(
        ':kill $name',
        readLine: (p) async {
          prompts.add(p);
          return 'y';
        },
      );
      expect(prompts.single, contains('Stop 1 process?'));
      expect(out, contains('Stopped ${sleeper.pid} (SIGTERM)'));
      expect(
        await sleeper.exitCode.timeout(const Duration(seconds: 5)),
        isNot(0),
      );
    });

    test(':kill by PID with --force', () async {
      final out = await run(':kill ${sleeper.pid} --force');
      expect(out, ['Stopped ${sleeper.pid} (SIGKILL)']);
      await sleeper.exitCode.timeout(const Duration(seconds: 5));
    });

    test(':kill refuses PID 1 and cannot confirm without -y', () async {
      expect(await run(':kill 1'), [contains('refusing')]);
      final out = await run(':kill $name');
      expect(out.last, contains('repeat with -y'));
    });
  });

  test(':ips --local --all lists the loopback address', () async {
    final out = await run(':ips --local --all');
    expect(out.first, 'Local addresses:');
    expect(
      out.any((l) => l.contains('127.0.0.1') && l.contains('loopback')),
      isTrue,
    );
  });

  group(':env and :path', () {
    String profile() =>
        File('${home.path}/.omnyshell/profile.yaml').readAsStringSync();

    test('set --permanent writes the profile; get and unset read it', () async {
      expect(await run(':env set GREETING "hello world" --permanent'), [
        'Set GREETING in ${home.path}/.omnyshell/profile.yaml (new sessions)',
      ]);
      expect(profile(), contains('GREETING: "hello world"'));
      expect(await run(':env get GREETING --permanent'), ['hello world']);
      // New sessions get it: the backend's exec reads no profile itself, so
      // this checks the file, not the environment.
      await run(':env unset GREETING --permanent');
      expect(profile(), isNot(contains('GREETING')));
    });

    test('--os also writes the managed block of the rc file', () async {
      await run(':env set EDITOR vim --os');
      final rc = File('${home.path}/.zshrc').readAsStringSync();
      expect(rc, contains("export EDITOR='vim'"));
      await run(':env unset EDITOR --os');
      expect(File('${home.path}/.zshrc').readAsStringSync(), isEmpty);
    });

    test('a session change goes to the live shell', () async {
      final sent = <String>[];
      expect(await run(':env set FOO bar', session: sent), [
        'Set FOO for this session.',
      ]);
      expect(sent, ["export FOO='bar'"]);
    });

    test('without a live shell, a session change explains itself', () async {
      final out = await run(':env set FOO bar');
      expect(out.single, contains('use --permanent'));
    });

    test(':path add --permanent keeps inheriting the node PATH', () async {
      // Compared parsed: yaml_edit may write `/` escaped (`\/`) in a
      // double-quoted value, which reads back the same.
      String? profilePath() =>
          NodeProfile.readRaw('${home.path}/.omnyshell/profile.yaml')['PATH'];
      await run(':path add /opt/tools/bin --permanent');
      expect(profilePath(), r'/opt/tools/bin:${PATH}');
      await run(':path add /opt/late --append --permanent');
      expect(profilePath(), r'/opt/tools/bin:${PATH}:/opt/late');
      await run(':path remove /opt/tools/bin/ --permanent');
      expect(profilePath(), r'${PATH}:/opt/late');
    });

    test(
      ':path remove of an inherited entry says where it comes from',
      () async {
        await run(':path add /opt/x --permanent');
        final out = await run(':path remove /usr/bin --permanent');
        expect(out.single, contains("comes from the node's own PATH"));
      },
    );

    test(':path list numbers entries and flags missing ones', () async {
      final out = await run(':path list');
      expect(out.first, 'PATH (new sessions):');
      expect(out[1], startsWith('   1  '));
    });
  });
}
