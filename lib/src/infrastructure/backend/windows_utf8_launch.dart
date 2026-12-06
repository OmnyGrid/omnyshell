import 'dart:io';

import '../../domain/backend/shell_family.dart';
import '../../domain/backend/shell_request.dart';
import '../../domain/entities/session.dart';
import 'shell_invocation.dart';

/// A process to start: what [windowsUtf8Launch] turns a shell invocation into.
typedef ShellLaunch = ({
  String executable,
  List<String> args,

  /// Variables to add to the session's environment.
  Map<String, String> environment,

  /// Whether the session's process is a wrapper around the shell, so stopping
  /// it must stop its whole process tree (see `ProcessShellSession`).
  bool wrapped,
});

/// The variable [windowsUtf8Launch] uses to pass an interactive shell's command
/// line to the `cmd.exe` wrapper. The wrapper clears it before the shell starts.
const utf8LaunchVariable = 'OMNYSHELL_UTF8_LAUNCH';

/// The variable [windowsUtf8Launch] uses to pass a `cmd` exec's command line
/// to the wrapper that starts it after the UTF-8 switch. Unlike
/// [utf8LaunchVariable], the wrapper cannot clear it first (delayed expansion
/// reads it when the command runs), so the one-shot command sees it.
const utf8ExecVariable = 'OMNYSHELL_UTF8_EXEC';

/// Rewrites a Windows pipe session's invocation so PowerShell and `cmd` speak
/// UTF-8. Returns `null` when nothing needs to change.
///
/// Why: a console program over pipes reads and writes its console's code page,
/// which is the OEM one (cp850 on a Portuguese system). Clients speak UTF-8, so
/// accented text was garbled both ways. Every child of the node gets its own
/// hidden console (`Process.start` does not share the node's), so the code
/// page has to be switched inside that console, by the session itself:
///
/// - **Interactive** PowerShell or `cmd` (it reads stdin): started through
///   `cmd.exe /d /s /c "chcp 65001 & <shell>"`, so the shell starts on a UTF-8
///   console. That matters because both shells pick how they decode stdin once,
///   at startup: switching later, as the client's init line does, fixes only
///   the output. The shell's command line goes through [utf8LaunchVariable],
///   because `cmd` would not understand the quoting `Process.start` gives an
///   argument. The wrapper's `cmd` exits with the shell's code. A command line
///   with characters `cmd` would interpret (`&`, `|`, `%`, …) in its arguments
///   is left as it was rather than risk running something else.
///   One limit remains, and it is cmd's own: on a UTF-8 console, an
///   interactive cmd reads each non-ASCII byte from a pipe as `�`. Its output
///   is UTF-8, but accented text cannot be typed into it. cmd is only the
///   last-resort shell, after bash and PowerShell.
/// - **Exec** through a shell (`cmd /c COMMAND`, `powershell -Command
///   COMMAND`): the command line itself already reaches the shell as UTF-16,
///   and only the output needs the switch. PowerShell's command is prefixed
///   with [ShellFamily.utf8Switch]. cmd's runs in a second cmd started after
///   the switch (see [utf8ExecVariable]).
///
/// [comspec] is the `cmd.exe` to wrap with. A shell given by bare name is
/// looked up on [nodeEnvironment]'s `PATH` first, and is not wrapped when it is
/// not found there.
ShellLaunch? windowsUtf8Launch(
  ShellRequest request,
  String executable,
  List<String> args, {
  required String comspec,
  required Map<String, String> nodeEnvironment,
}) {
  final family = classifyShellFamily(executable);
  final utf8Switch = family.utf8Switch;
  if (utf8Switch == null) return null;

  if (request.mode == SessionMode.exec) {
    // Only a command the shell runs, as `resolveShellInvocation` builds it:
    // the command is its last argument. A program run directly with its own
    // [ShellRequest.args] is left alone.
    if (request.args.isNotEmpty || args.isEmpty) return null;
    final command = args.last;
    if (family == ShellFamily.powershell) {
      // `using` and a script's `param(...)` must come first in a script, so
      // those commands are left as they are, in the OEM code page.
      if (_mustComeFirst.hasMatch(command)) return null;
      return (
        executable: executable,
        args: [...args.sublist(0, args.length - 1), '$utf8Switch; $command'],
        environment: const {},
        wrapped: false,
      );
    }
    final inner = _onNodePath(executable, nodeEnvironment);
    if (inner == null || _unsafeInExecutable.hasMatch(inner)) return null;
    // cmd fixes its output code page when it starts, so a `chcp` before the
    // command in the same cmd changes nothing: the command runs in a second
    // cmd, started after the switch. It goes through [utf8ExecVariable] with
    // delayed expansion (`/v:on`, `!VAR!`). That expansion happens after the
    // line is parsed, so the outer cmd never interprets the command's own `&`,
    // `|` or quotes. The inner `/s /c "<command>"` runs it exactly as given.
    return (
      executable: comspec,
      args: ['/d', '/v:on', '/s', '/c', '$utf8Switch& !$utf8ExecVariable!'],
      environment: {utf8ExecVariable: '"$inner" /s /c "$command"'},
      wrapped: true,
    );
  }

  final shell = _onNodePath(executable, nodeEnvironment);
  if (shell == null) return null;
  final commandLine = _plainCommandLine(shell, args);
  if (commandLine == null) return null;
  return (
    executable: comspec,
    // `/d` skips any AutoRun command; `/s` makes `cmd` strip just the quotes
    // `Process.start` puts around the last argument. `%VAR%` expands when the
    // line is read, so clearing the variable first still runs the shell.
    args: [
      '/d',
      '/s',
      '/c',
      '${ShellFamily.cmd.utf8Switch}& set $utf8LaunchVariable=& '
          '%$utf8LaunchVariable%',
    ],
    environment: {utf8LaunchVariable: commandLine},
    wrapped: true,
  );
}

/// Characters that would make `cmd` misread an executable path placed, quoted,
/// on a wrapper's command line. Real shell paths have none of them.
final _unsafeInExecutable = RegExp(r'[&|<>^%!"]');

/// A PowerShell command opening with a statement that must come first in a
/// script (`using …`, `param(…)`), which [windowsUtf8Launch] must not put the
/// UTF-8 switch before.
final _mustComeFirst = RegExp(
  r'^\s*(using\s|param\s*\()',
  caseSensitive: false,
);

/// [executable] as an absolute path, found on [environment]'s `PATH` (the
/// node's) when it is a bare name, or `null` when it is not there. Used by
/// [windowsUtf8Launch] before putting a shell on a wrapper's command line.
/// The wrapper's `cmd` would otherwise search the session's `PATH`, which
/// includes the client's [ShellRequest.env]. A client must not choose which
/// binary the node runs (see `resolveShellInvocation`).
String? _onNodePath(String executable, Map<String, String> environment) {
  if (executable.contains(r'\') || executable.contains('/')) {
    return executable;
  }
  final path = environment.entries
      .where((e) => e.key.toUpperCase() == 'PATH')
      .map((e) => e.value)
      .firstOrNull;
  if (path == null) return null;
  final names = executable.toLowerCase().endsWith('.exe')
      ? [executable]
      : ['$executable.exe', executable];
  for (final dir in path.split(';')) {
    if (dir.trim().isEmpty) continue;
    for (final name in names) {
      final candidate =
          '${dir.trim().replaceAll(RegExp(r'[\\/]+$'), '')}'
          '\\$name';
      if (File(candidate).existsSync()) return candidate;
    }
  }
  return null;
}

/// [executable] and [args] as one `cmd` command line, or `null` when that would
/// need quoting `cmd` might misread. Used by [windowsUtf8Launch] for the
/// wrapped interactive shell. The arguments are normally the fixed defaults
/// (`-NoLogo -NoProfile`, `/Q`). The executable may have spaces
/// (`C:\Program Files\…`), and quotes cover those.
String? _plainCommandLine(String executable, List<String> args) {
  if (_unsafeInExecutable.hasMatch(executable)) return null;
  final plainArg = RegExp(r'^[\w\-/.:=\\]+$');
  if (!args.every(plainArg.hasMatch)) return null;
  return ['"$executable"', ...args].join(' ');
}
