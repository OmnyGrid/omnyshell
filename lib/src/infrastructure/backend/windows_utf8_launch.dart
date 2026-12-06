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
/// - **Exec** through a shell (`cmd /c COMMAND`, `powershell -Command
///   COMMAND`): the command is prefixed with [ShellFamily.utf8Switch]. The
///   command line itself already reaches the shell as UTF-16, and only the
///   output needs the switch.
///
/// [comspec] is the `cmd.exe` to wrap with.
ShellLaunch? windowsUtf8Launch(
  ShellRequest request,
  String executable,
  List<String> args, {
  required String comspec,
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
    final prefixed = family == ShellFamily.powershell
        ? '$utf8Switch; $command'
        : '$utf8Switch& $command';
    return (
      executable: executable,
      args: [...args.sublist(0, args.length - 1), prefixed],
      environment: const {},
      wrapped: false,
    );
  }

  final commandLine = _plainCommandLine(executable, args);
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

/// [executable] and [args] as one `cmd` command line, or `null` when that would
/// need quoting `cmd` might misread. Used by [windowsUtf8Launch] for the
/// wrapped interactive shell. The arguments are normally the fixed defaults
/// (`-NoLogo -NoProfile`, `/Q`). The executable may have spaces
/// (`C:\Program Files\…`), and quotes cover those.
String? _plainCommandLine(String executable, List<String> args) {
  final unsafe = RegExp(r'[&|<>^%!"]');
  if (unsafe.hasMatch(executable)) return null;
  final plainArg = RegExp(r'^[\w\-/.:=\\]+$');
  if (!args.every(plainArg.hasMatch)) return null;
  return ['"$executable"', ...args].join(' ');
}
