import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../domain/backend/shell_family.dart';
import '../../domain/backend/shell_session.dart';

/// A [ShellSession] backed by an OS process started with [Process.start].
///
/// stdin/stdout/stderr are wired through pipes. This backend does not allocate a
/// real PTY, so [resize] is a no-op and `isatty()` is false; the initial
/// geometry is instead conveyed via `COLUMNS`/`LINES` environment variables (see
/// `ProcessShellBackend`). For full terminal semantics and live resize the node
/// uses `PtyShellSession`, falling back to this backend when no PTY is available.
class ProcessShellSession implements ShellSession {
  final Process _process;

  @override
  final ShellFamily shellFamily;

  /// Whether stopping the session stops [_process]'s whole process tree (Windows
  /// only). Set when [_process] is a wrapper around the shell (see
  /// `windowsUtf8Launch`): killing only the wrapper would leave the shell
  /// running, holding the session's pipes open.
  final bool killsTree;

  /// Wraps an already-started OS [Process] launched as [shellFamily].
  ProcessShellSession(
    this._process, {
    this.shellFamily = ShellFamily.posix,
    this.killsTree = false,
  });

  @override
  int? get pid => _process.pid;

  @override
  Stream<Uint8List> get stdout =>
      _process.stdout.map((chunk) => Uint8List.fromList(chunk));

  @override
  Stream<Uint8List> get stderr =>
      _process.stderr.map((chunk) => Uint8List.fromList(chunk));

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void writeStdin(List<int> data) {
    try {
      _process.stdin.add(data);
    } on Object {
      // The process may have already exited and closed stdin.
    }
  }

  @override
  Future<void> closeStdin() async {
    try {
      await _process.stdin.close();
    } on Object {
      // Ignore: stdin already closed.
    }
  }

  @override
  void resize({required int cols, required int rows}) {
    // No-op for the pipe-based backend: there is no controlling terminal whose
    // window size could be updated. Live resize requires the PTY backend.
  }

  @override
  void sendSignal(String signal) {
    final sig = _signalFromName(signal);
    if (sig == null) return;
    if (killsTree) {
      // Windows cannot deliver a signal: `Process.kill` ends the process
      // whatever the signal, which for a wrapper would leave the shell under
      // it running. End the whole tree first, then the wrapper, in that order:
      // `taskkill /T` walks the tree from the wrapper, so the wrapper must
      // still be there when it runs.
      unawaited(_killTree().whenComplete(() => _process.kill(sig)));
      return;
    }
    _process.kill(sig);
  }

  @override
  Future<void> kill() async {
    await _killTree();
    _process.kill(ProcessSignal.sigkill);
    try {
      await _process.stdin.close();
    } on Object {
      // Ignore.
    }
  }

  /// When [killsTree], ends [_process] and every process under it with
  /// `taskkill /T /F`, the wrapped shell included. Does nothing otherwise.
  /// Called by [kill], and by [sendSignal] for any signal. Failures
  /// are ignored, because the caller kills [_process] itself next.
  Future<void> _killTree() async {
    if (!killsTree) return;
    final systemRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    try {
      await Process.run('$systemRoot\\System32\\taskkill.exe', [
        '/T',
        '/F',
        '/PID',
        '${_process.pid}',
      ]);
    } on Object {
      // Already gone, or no taskkill: the caller's kill is the fallback.
    }
  }

  static ProcessSignal? _signalFromName(String name) {
    switch (name.toUpperCase()) {
      case 'SIGINT':
      case 'INT':
        return ProcessSignal.sigint;
      case 'SIGTERM':
      case 'TERM':
        return ProcessSignal.sigterm;
      case 'SIGKILL':
      case 'KILL':
        return ProcessSignal.sigkill;
      case 'SIGHUP':
      case 'HUP':
        return ProcessSignal.sighup;
      case 'SIGQUIT':
      case 'QUIT':
        return ProcessSignal.sigquit;
      default:
        return null;
    }
  }
}
