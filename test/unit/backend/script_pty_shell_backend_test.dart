@Tags(['pty'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:omnyshell/omnyshell_node.dart';
import 'package:test/test.dart';

/// True when the system `script(1)` utility is available (POSIX only).
bool _scriptAvailable() {
  if (Platform.isWindows) return false;
  return File('/usr/bin/script').existsSync() ||
      File('/bin/script').existsSync();
}

void main() {
  Future<String> collect(Stream<List<int>> stream) async =>
      utf8.decode(await stream.expand((e) => e).toList(), allowMalformed: true);

  group('ScriptPtyShellBackend routing', () {
    test('exec (no PtySpec) goes to the pipe fallback', () async {
      final backend = ScriptPtyShellBackend(fallback: ProcessShellBackend());
      final session = await backend.start(
        const ShellRequest(mode: SessionMode.exec, command: 'echo routed'),
      );
      expect(session, isA<ProcessShellSession>());
      expect((await collect(session.stdout)).trim(), 'routed');
      expect(await session.exitCode, 0);
    });
  }, skip: Platform.isWindows ? 'POSIX shell semantics' : null);

  group('ScriptPtyShellBackend real PTY', () {
    // Use /bin/sh for deterministic, fast startup with no rc/theme output.
    final backend = ScriptPtyShellBackend(
      defaultShell: '/bin/sh',
      fallback: ProcessShellBackend(defaultShell: '/bin/sh'),
    );

    test('allocates a real terminal at the requested geometry', () async {
      final session = await backend.start(
        const ShellRequest(
          mode: SessionMode.exec,
          command: 'stty size', // prints "rows cols" only on a real tty
          pty: PtySpec(term: 'xterm-256color', cols: 120, rows: 40),
        ),
      );
      expect(session, isA<ScriptPtyShellSession>());
      expect(await collect(session.stdout), contains('40 120'));
      expect(await session.exitCode, 0);
    });

    test('passes the child exit code through', () async {
      final session = await backend.start(
        const ShellRequest(
          mode: SessionMode.exec,
          command: 'exit 7',
          pty: PtySpec(term: 'xterm-256color', cols: 80, rows: 24),
        ),
      );
      // Drain output so the process can finish cleanly.
      await collect(session.stdout);
      expect(await session.exitCode, 7);
    });

    test('shell mode shows no prompt and does not echo input', () async {
      final session = await backend.start(
        const ShellRequest(
          mode: SessionMode.shell,
          pty: PtySpec(term: 'xterm-256color', cols: 80, rows: 24),
        ),
      );
      // The wrapper disables echo before exec; give the child a moment to apply
      // `stty -echo` before sending input (interactively, the client sends its
      // first command well after the shell has started, so echo is already off).
      await Future<void>.delayed(const Duration(milliseconds: 500));
      session.writeStdin(utf8.encode('echo HELLO_42\n'));
      await session.closeStdin();
      final out = await collect(session.stdout);
      // The command output is forwarded...
      expect(out, contains('HELLO_42'));
      // ...but the shell prints no prompt and never echoes the command line.
      expect(out, isNot(contains('echo HELLO_42')));
      expect(out, isNot(contains(r'$ ')));
      expect(await session.exitCode, 0);
    });

    // The child waits for a line on stdin before printing its size, so the
    // test decides when it reads the geometry: no sleeps to race against.
    Future<ScriptPtyShellSession> startWaitingForSize({
      Map<String, String> env = const {},
    }) async {
      final session = await backend.start(
        ShellRequest(
          mode: SessionMode.exec,
          command: 'read _; stty size',
          pty: const PtySpec(term: 'xterm-256color', cols: 100, rows: 30),
          env: env,
        ),
      );
      return session as ScriptPtyShellSession;
    }

    Future<void> waitUntil(bool Function() condition, String what) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!condition()) {
        if (DateTime.now().isAfter(deadline)) fail('timed out waiting: $what');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test(
      'resize updates the live terminal geometry (stty on the PTS)',
      () async {
        final session = await startWaitingForSize();
        final out = collect(session.stdout);
        await waitUntil(() => session.canResizeNow, 'the PTS path');
        // Applied synchronously on the recorded PTS (TIOCSWINSZ, no FFI).
        session.resize(cols: 142, rows: 51);
        expect(session.hasPendingResize, isFalse);
        session.writeStdin(utf8.encode('\n'));
        final text = await out;
        expect(text, contains('51 142')); // the new geometry, not the initial
        expect(text, isNot(contains('30 100')));
        expect(await session.exitCode, 0);
      },
    );

    test('a resize sent before the PTS is known is applied later', () async {
      final session = await startWaitingForSize();
      final out = collect(session.stdout);
      // Right away: the wrapper has (almost certainly) not recorded its PTS
      // yet. This used to be dropped silently.
      final early = !session.canResizeNow;
      session.resize(cols: 90, rows: 20); // superseded by the next one
      session.resize(cols: 142, rows: 51);
      printOnFailure('resized before the PTS was known: $early');
      await waitUntil(
        () => !session.hasPendingResize,
        'the pending resize to apply',
      );
      session.writeStdin(utf8.encode('\n'));
      final text = await out;
      expect(text, contains('51 142')); // the latest pending size
      expect(text, isNot(contains('20 90')));
      expect(await session.exitCode, 0);
    });

    test('the initial size never replaces a resize, however late', () async {
      // An `stty` that takes its time to set a size, as on a busy machine. Only
      // the child finds it: the node resizes with the real one.
      final slow = Directory.systemTemp.createTempSync('omnyshell-slow-stty-');
      addTearDown(() => slow.deleteSync(recursive: true));
      final realPath = Platform.environment['PATH']!;
      final stty = File('${slow.path}/stty')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'PATH=${"'$realPath'"}\n'
          'case "\$*" in *rows*) sleep 0.5;; esac\n'
          'exec stty "\$@"\n',
        );
      Process.runSync('chmod', ['+x', stty.path]);

      final session = await startWaitingForSize(
        env: {'PATH': '${slow.path}:$realPath'},
      );
      final out = collect(session.stdout);
      final started = Stopwatch()..start();
      await waitUntil(() => session.canResizeNow, 'the PTS path');
      session.resize(cols: 142, rows: 51);
      // Until the slow `stty` is done in any case, whatever the order.
      await Future<void>.delayed(const Duration(seconds: 1) - started.elapsed);
      session.writeStdin(utf8.encode('\n'));
      expect(await out, contains('51 142'));
      expect(await session.exitCode, 0);
    });

    test('resize before the tty path is recorded is a safe no-op', () async {
      // A session constructed without a tty file (the prior behaviour) must
      // still accept resize without throwing.
      final session = ScriptPtyShellSession(
        await Process.start('sleep', ['0']),
      );
      expect(() => session.resize(cols: 80, rows: 24), returnsNormally);
      await session.exitCode;
    });
  }, skip: _scriptAvailable() ? null : 'system script(1) not available');
}
