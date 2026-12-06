import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../domain/backend/shell_backend.dart';
import '../../domain/backend/shell_family.dart';
import '../../domain/backend/shell_request.dart';
import '../../domain/entities/session.dart';
import 'client_runtime.dart' show ExecResult;
import 'shell_dialect.dart';

/// Runs [command] once as a [SessionMode.exec] on a local [backend] under
/// [shellFamily]'s interpreter (the backend's default when `null`), in [cwd],
/// and returns everything it printed and its exit code.
///
/// Local mode's counterpart to `ClientRuntime.execute`: `omnyshell local`
/// wires it into `LocalCommandContext.nodeExec`, so the system `:` commands
/// (`:ps`, `:find`, …) run on this machine exactly as they would on a node.
Future<ExecResult> localExec(
  ShellBackend backend,
  String command, {
  ShellFamily? shellFamily,
  String? cwd,
}) async {
  final session = await backend.start(
    ShellRequest(
      mode: SessionMode.exec,
      command: command,
      cwd: cwd,
      shellFamily: shellFamily,
    ),
  );
  await session.closeStdin();
  // Read both streams to EOF before taking the exit code, so no output still
  // buffered when the process exits is lost (see [localCompletionCandidates]).
  Future<Uint8List> drain(Stream<Uint8List> s) => s
      .fold<BytesBuilder>(BytesBuilder(copy: false), (b, c) => b..add(c))
      .then((b) => b.takeBytes());
  final out = drain(session.stdout);
  final err = drain(session.stderr);
  return ExecResult(
    stdout: await out,
    stderr: await err,
    exitCode: await session.exitCode,
  );
}

/// The most candidates a single TAB completion will return, so a huge directory
/// cannot flood the terminal. Matches the remote completion cap.
const _maxCandidates = 200;

/// Generates TAB-completion candidates for [word] by running the [dialect]'s
/// completion command as a one-shot [SessionMode.exec] on a local [backend],
/// reading its stdout to EOF.
///
/// This is the local counterpart to the remote path, which issues the same
/// `dialect.completionCommand(...)` via `ClientRuntime.execute`. Running it in
/// [cwd] under [family]'s interpreter keeps relative-path completion correct.
/// Best-effort: callers treat a thrown error (including the [timeout]) as "no
/// candidates".
Future<List<String>> localCompletionCandidates(
  ShellBackend backend,
  ShellDialect dialect,
  String word, {
  required bool isCommand,
  required ShellFamily family,
  String? cwd,
  Duration timeout = const Duration(seconds: 4),
}) async {
  final session = await backend.start(
    ShellRequest(
      mode: SessionMode.exec,
      command: dialect.completionCommand(word, isCommand: isCommand),
      cwd: cwd,
      shellFamily: family,
    ),
  );
  // Drain stderr so a chatty completion command never blocks on a full pipe.
  final errSub = session.stderr.listen((_) {});
  final BytesBuilder out;
  try {
    // Accumulate stdout until the stream closes (EOF) — i.e. all output has been
    // delivered. Awaiting `exitCode` instead would race: the process can exit
    // before its buffered stdout is dispatched, dropping the candidates.
    out = await session.stdout
        .fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (builder, chunk) => builder..add(chunk),
        )
        .timeout(timeout);
  } finally {
    await errSub.cancel();
  }
  final candidates = utf8
      .decode(out.takeBytes(), allowMalformed: true)
      .split('\n')
      .map((s) => s.trimRight())
      .where((s) => s.isNotEmpty)
      .toList();
  return candidates.length > _maxCandidates
      ? candidates.sublist(0, _maxCandidates)
      : candidates;
}
