@TestOn('windows')
@Tags(['windows'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:omnyshell/omnyshell_client.dart';
import 'package:omnyshell/omnyshell_node.dart';
import 'package:test/test.dart';

/// Accented text across a Windows node's pipe sessions, which used to travel
/// in the console's OEM code page (cp850 on a Portuguese system) while
/// clients speak UTF-8. The PowerShell interactive cases live in
/// `powershell_session_test.dart`. These cover exec sessions and `cmd.exe`,
/// started the way `windowsUtf8Launch` makes them speak UTF-8.
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('omny_utf8');
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // A shell that just exited may still hold its cwd briefly.
    }
  });

  group('exec sessions', () {
    for (final (label, family) in [
      ('PowerShell', ShellFamily.powershell),
      ('cmd', ShellFamily.cmd),
    ]) {
      test('$label exec output is UTF-8', () async {
        final command = family == ShellFamily.cmd
            ? 'echo ação'
            : 'Write-Output "ação"';
        final r = await localExec(
          ProcessShellBackend(workingDirectory: dir.path),
          command,
          shellFamily: family,
        );
        expect(r.stdoutText.trim(), 'ação', reason: '${r.stdout}');
      });
    }

    test('an exec with no family (cmd /c) lists an accented file', () async {
      File('${dir.path}\\ação.txt').writeAsStringSync('x');
      final r = await localExec(
        ProcessShellBackend(workingDirectory: dir.path),
        'dir /b',
      );
      expect(r.stdoutText.trim(), 'ação.txt', reason: '${r.stdout}');
    });
  });

  test('killing a wrapped shell session ends the shell too', () async {
    // PowerShell runs under the `cmd` wrapper that starts it in UTF-8: the
    // kill must reach it, or it would keep the session's pipes open.
    final session = await ProcessShellBackend(
      workingDirectory: dir.path,
    ).start(ShellRequest(mode: SessionMode.shell, command: 'powershell.exe'));
    final out = StringBuffer();
    final shellPid = Completer<int>();
    session.stdout.listen((bytes) {
      out.write(utf8.decode(bytes, allowMalformed: true));
      final m = RegExp(r'pid=(\d+)').firstMatch(out.toString());
      if (m != null && !shellPid.isCompleted) {
        shellPid.complete(int.parse(m.group(1)!));
      }
    });
    session.stderr.listen((_) {});
    session.writeStdin(utf8.encode('"pid=" + \$PID\n'));
    final pid = await shellPid.future.timeout(const Duration(seconds: 60));
    expect(pid, isNot(session.pid), reason: 'the shell is wrapped');

    await session.kill();
    await session.exitCode.timeout(const Duration(seconds: 30));
    final list = await Process.run('tasklist', ['/FI', 'PID eq $pid', '/NH']);
    expect('${list.stdout}', isNot(contains('$pid')));
  });

  // Output only: on a UTF-8 console cmd reads each non-ASCII byte from a pipe
  // as U+FFFD, so accented text cannot be typed into it (see
  // `windowsUtf8Launch`). PowerShell, the usual Windows shell, has no such
  // limit; `powershell_session_test.dart` covers its input.
  group('an interactive cmd session', () {
    test('prints an accented file name as UTF-8', () async {
      File('${dir.path}\\ação.txt').writeAsStringSync('x');
      final shell = await _CmdSession.start(dir.path);
      addTearDown(shell.close);
      expect(shell.controller.shellFamily, ShellFamily.cmd);
      final out = await shell.run('dir /b');
      expect(out.trim(), endsWith('ação.txt'), reason: jsonEncode(out));
    });

    test('an accented working directory shows in the prompt', () async {
      final accented = Directory('${dir.path}\\ação')..createSync();
      final shell = await _CmdSession.start(accented.path);
      addTearDown(shell.close);
      await shell.run('cd .');
      expect(shell.prompt?.cwd, endsWith(r'\ação'));
    });
  });
}

/// A controller-driven `cmd.exe` session collecting what the user would see.
class _CmdSession {
  final InteractiveShellController controller;
  final StringBuffer _all;
  final StreamController<ShellPromptState> _prompts;
  ShellPromptState? prompt;

  _CmdSession._(this.controller, this._all, this._prompts);

  static Future<_CmdSession> start(String cwd) async {
    final session = await ProcessShellBackend(workingDirectory: cwd).start(
      ShellRequest(mode: SessionMode.shell, command: 'cmd.exe', args: ['/Q']),
    );
    final port = LocalShellSession(session);
    final all = StringBuffer();
    final prompts = StreamController<ShellPromptState>.broadcast();
    late _CmdSession self;
    final controller = InteractiveShellController(
      session: port,
      marker: CwdMarker(port.id?.value),
      interactive: false,
      onOutput: (b) => all.write(utf8.decode(b, allowMalformed: true)),
      onPrompt: (p) {
        self.prompt = p;
        prompts.add(p);
      },
      onPassthrough: (_) {},
    );
    self = _CmdSession._(controller, all, prompts);
    final first = prompts.stream.first;
    controller.start();
    await first.timeout(const Duration(seconds: 60));
    return self;
  }

  /// Submits [line] and returns the output it produced, once its prompt is
  /// back.
  Future<String> run(String line) async {
    final from = _all.length;
    final next = _prompts.stream.first;
    controller.submitLine(line);
    await next.timeout(const Duration(seconds: 60));
    return _all.toString().substring(from);
  }

  Future<void> close() async {
    await controller.close();
    await _prompts.close();
  }
}
