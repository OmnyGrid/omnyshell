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
/// `powershell_session_test.dart`; these cover the node's console switch
/// (`useUtf8Console`), exec sessions, and `cmd.exe`.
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

  group('with the node console in UTF-8', () {
    ConsoleCodePages? previous;

    setUp(() {
      previous = useUtf8Console();
      if (previous == null) {
        markTestSkipped('this test process has no console to switch');
      }
    });

    tearDown(() => previous?.restore());

    test('the console reports UTF-8 for input and output', () {
      if (previous == null) return;
      final now = currentConsoleCodePages()!;
      expect((now.input, now.output), (65001, 65001));
    });

    for (final (label, family) in [
      ('PowerShell', ShellFamily.powershell),
      ('cmd', ShellFamily.cmd),
    ]) {
      test('$label exec output is UTF-8', () async {
        if (previous == null) return;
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
      if (previous == null) return;
      File('${dir.path}\\ação.txt').writeAsStringSync('x');
      final r = await localExec(
        ProcessShellBackend(workingDirectory: dir.path),
        'dir /b',
      );
      expect(r.stdoutText.trim(), 'ação.txt', reason: '${r.stdout}');
    });
  });

  group('an interactive cmd session (init line only)', () {
    test('echoes accented text and reads accented input as UTF-8', () async {
      final shell = await _CmdSession.start(dir.path);
      addTearDown(shell.close);
      expect(shell.controller.shellFamily, ShellFamily.cmd);
      final out = await shell.run('echo ação');
      expect(out.trim(), endsWith('ação'), reason: jsonEncode(out));
    });

    test('an accented working directory shows in the prompt', () async {
      Directory('${dir.path}\\ação').createSync();
      final shell = await _CmdSession.start(dir.path);
      addTearDown(shell.close);
      await shell.run('cd ação');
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
