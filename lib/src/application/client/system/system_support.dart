/// Browser-safe plumbing shared by the system `:` commands: which script
/// language a node speaks, quoting for it, running a script and reporting
/// failures, and the [SystemCommand] base class.
///
/// The commands do their work by sending shell text to the node (no protocol
/// support needed), so they work against any node version and from the web
/// client. The script language follows the node's **OS**, not the session's
/// shell: a Windows node always runs PowerShell scripts (present on every
/// supported Windows), even when the user's session is `cmd` or Git Bash.
library;

import '../../../domain/backend/shell_family.dart';
import '../client_runtime.dart';
import '../local_command.dart';
import '../remote_path.dart';
import 'command_line.dart';

/// The operating-system family of a node, as far as the system commands'
/// scripts care.
enum NodeOs {
  /// macOS, and the BSDs, which share its userland (`ps -axo`, `ifconfig`).
  macos,

  /// Linux and any other POSIX system with GNU-style tools.
  linux,

  /// Windows: scripts run under PowerShell.
  windows;

  /// Classifies a `PlatformInfo.os` string (`Platform.operatingSystem` on the
  /// node: `linux`, `macos`, `windows`, …).
  static NodeOs of(String os) {
    final s = os.toLowerCase();
    if (s.contains('win')) return NodeOs.windows;
    if (s.contains('mac') || s.contains('darwin') || s.contains('bsd')) {
      return NodeOs.macos;
    }
    return NodeOs.linux;
  }

  /// Whether this is Windows.
  bool get isWindows => this == NodeOs.windows;

  /// The shell family the system scripts for this OS are written in.
  ShellFamily get scriptFamily =>
      isWindows ? ShellFamily.powershell : ShellFamily.posix;

  /// The `PATH` list separator.
  String get pathSeparator => isWindows ? ';' : ':';

  /// [s] quoted as one literal word of this OS's script language.
  String quote(String s) => isWindows ? psQuote(s) : shQuote(s);

  /// [path] quoted like [quote], except that a leading `~` (alone, or before
  /// `/` or `\`) becomes the user's home directory — quoting would otherwise
  /// keep the shell from expanding it.
  String quotePath(String path) {
    final home = isWindows ? r'$HOME' : r'"$HOME"';
    if (path == '~') return home;
    if (path.startsWith('~/') || path.startsWith(r'~\')) {
      final rest = path.substring(1);
      // PowerShell joins with `+` inside an expression; POSIX words touch.
      return isWindows ? '(\$HOME+${psQuote(rest)})' : '$home${shQuote(rest)}';
    }
    return quote(path);
  }
}

/// A failure to report as `:<command>: <message>` (no usage line).
class SystemCommandException implements Exception {
  /// What went wrong, in the user's terms.
  final String message;

  /// Creates a failure.
  const SystemCommandException(this.message);

  @override
  String toString() => message;
}

/// What a script printed and how it exited.
class ScriptResult {
  /// The script's exit code.
  final int exitCode;

  /// Standard output, decoded tolerantly (a Windows node may emit OEM text).
  final String stdout;

  /// Standard error, decoded likewise.
  final String stderr;

  /// Creates a script result.
  const ScriptResult(this.exitCode, this.stdout, this.stderr);

  /// Standard output split into lines, `\r` stripped and blank lines dropped.
  List<String> get lines => [
    for (final line in stdout.split('\n'))
      if (line.trimRight().isNotEmpty) line.replaceAll('\r', ''),
  ];

  /// A one-line description of a failure: the first line of [stderr], else
  /// the exit code.
  String get failure {
    final err = stderr.trim();
    return err.isEmpty ? 'failed (exit $exitCode)' : err.split('\n').first;
  }
}

/// The live remote working directory when known (the prompt marker's last
/// report), else `null` — `?` is the prompt's placeholder for "unknown".
///
/// On a Windows node a Git Bash session reports its cwd as `/c/Users/me`;
/// the system commands' scripts (PowerShell) and the exec `cwd` need the
/// drive form, so it is converted ([fromMsysPath]).
String? knownRemoteCwd(LocalCommandContext c) {
  final cwd = c.currentRemoteCwd?.call();
  if (cwd == null || cwd.isEmpty || cwd == '?') return null;
  return NodeOs.of(c.node.platform.os).isWindows ? fromMsysPath(cwd) : cwd;
}

/// A Windows drive path (`C:\tools`, `C:/tools`) in the MSYS form a POSIX
/// shell on Windows (Git Bash) uses in its `PATH` (`/c/tools`); any other
/// path unchanged. A drive path's `:` would otherwise split the entry in two.
String toMsysPath(String path) {
  final m = RegExp(r'^([A-Za-z]):[\\/]?(.*)$').firstMatch(path);
  if (m == null) return path;
  final rest = m.group(2)!.replaceAll(r'\', '/');
  return '/${m.group(1)!.toLowerCase()}${rest.isEmpty ? '' : '/$rest'}';
}

/// The inverse of [toMsysPath]: `/c/tools` → `C:\tools`; any other path
/// unchanged. Lets PowerShell scripts use a Git Bash path or `PATH` entry.
String fromMsysPath(String path) {
  final m = RegExp(r'^/([A-Za-z])(/.*)?$').firstMatch(path);
  if (m == null) return path;
  final rest = (m.group(2) ?? '/').replaceAll('/', r'\');
  return '${m.group(1)!.toUpperCase()}:$rest';
}

/// Base class of the system commands: quote-aware arguments, uniform error
/// reporting, and helpers to run scripts in the node's language.
abstract class SystemCommand extends LocalCommand {
  @override
  bool get quotedArgs => true;

  /// The one-line usage synopsis shown after an argument error.
  String get usageLine;

  @override
  Future<void> run(LocalCommandContext c, List<String> args) async {
    try {
      await execute(c, args);
    } on CommandUsageException catch (e) {
      c.writeLine('$name: ${e.message}');
      c.writeLine('usage: $usageLine');
    } on SystemCommandException catch (e) {
      c.writeLine('$name: ${e.message}');
    } on Object catch (e) {
      c.writeLine('$name: $e');
    }
  }

  /// Does the command's work. Throw [CommandUsageException] for bad arguments
  /// and [SystemCommandException] for failures to report.
  Future<void> execute(LocalCommandContext c, List<String> args);

  /// The node's OS family.
  NodeOs nodeOs(LocalCommandContext c) => NodeOs.of(c.node.platform.os);

  /// Runs [script] on the node in its OS's script language (see
  /// [NodeOs.scriptFamily]), in [cwd] when given.
  Future<ScriptResult> runScript(
    LocalCommandContext c,
    String script, {
    String? cwd,
  }) async {
    final ExecResult r = await c.exec(
      script,
      shellFamily: nodeOs(c).scriptFamily,
      cwd: cwd,
    );
    return ScriptResult(r.exitCode, r.stdoutText, r.stderrText);
  }

  /// [runScript], throwing [SystemCommandException] when it exits non-zero.
  Future<ScriptResult> runScriptChecked(
    LocalCommandContext c,
    String script, {
    String? cwd,
  }) async {
    final r = await runScript(c, script, cwd: cwd);
    if (r.exitCode != 0) throw SystemCommandException(r.failure);
    return r;
  }
}
