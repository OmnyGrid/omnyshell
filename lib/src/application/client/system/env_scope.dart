/// Where `:env` and `:path` read and write variables, shared by both:
///
/// - the **session**: the user's live shell, changed with `export` / `$env:` /
///   `set` sent quietly into it ([LocalCommandContext.captureInSession]);
/// - the **profile**: the node's `~/.omnyshell/profile.yaml`, which the node
///   re-reads for every new session — read over an exec, edited client-side
///   (`profile_env_edit.dart`) and written back atomically;
/// - the **OS**: the user's shell rc file on POSIX ([rc_block.dart]) or the
///   user environment in the Windows registry, for shells outside omnyshell.
///   The rc text itself is edited with `rc_block.dart`.
library;

import 'dart:convert';

import '../../../domain/backend/shell_family.dart';
import '../../../shared/profile_env_edit.dart';
import '../local_command.dart';
import '../remote_path.dart';
import 'command_line.dart';
import 'system_support.dart';

/// The scopes a change applies to, from the `--permanent` / `--os` flags.
class EnvScope {
  /// Whether the node profile is written (`--permanent`, implied by `--os`).
  final bool profile;

  /// Whether the OS-level location is written too (`--os`).
  final bool os;

  /// Creates a scope.
  const EnvScope({required this.profile, required this.os});

  /// The flags selecting a scope, for [parseCommandOptions].
  static const flags = {
    '--permanent': 'permanent',
    '-P': 'permanent',
    '--os': 'os',
  };

  /// The scope [o]'s flags select.
  factory EnvScope.of(CommandOptions o) =>
      EnvScope(profile: o.flag('permanent') || o.flag('os'), os: o.flag('os'));
}

/// Whether [name] is a variable name the commands accept: letters, digits
/// and `_`, not starting with a digit — valid in every supported shell.
bool isValidEnvName(String name) =>
    RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name);

/// The script, in [family]'s syntax, printing the environment as `NAME=value`
/// lines.
String sessionEnvScript(ShellFamily family) => switch (family) {
  ShellFamily.powershell =>
    r"Get-ChildItem Env: | ForEach-Object { $_.Name + '=' + $_.Value }",
  ShellFamily.cmd => 'set',
  ShellFamily.posix => 'env',
};

/// The command, in [family]'s syntax, setting [name] to [value] in the
/// current shell (and its future children).
String sessionSetScript(ShellFamily family, String name, String value) =>
    switch (family) {
      ShellFamily.powershell => '\$env:$name=${psQuote(value)}',
      // cmd cannot escape a quote inside `set "…"`; the commands reject such
      // values for a cmd session before getting here.
      ShellFamily.cmd => 'set "$name=$value"',
      ShellFamily.posix => 'export $name=${shQuote(value)}',
    };

/// The command, in [family]'s syntax, removing [name] from the current shell.
String sessionUnsetScript(ShellFamily family, String name) => switch (family) {
  // Guarded: removing a missing item fails `$?` even when silenced, which
  // the marker would report as a rejected change.
  ShellFamily.powershell => 'if(Test-Path Env:$name){Remove-Item Env:$name}',
  ShellFamily.cmd => 'set "$name="',
  ShellFamily.posix => 'unset $name',
};

/// Parses `NAME=value` lines. A line that does not start with a name and `=`
/// continues the previous value (a value holding newlines).
Map<String, String> parseEnvListing(String text) {
  final out = <String, String>{};
  String? last;
  for (final raw in text.replaceAll('\r', '').split('\n')) {
    final m = RegExp(r'^([A-Za-z_][A-Za-z0-9_().]*)=(.*)$').firstMatch(raw);
    if (m != null) {
      last = m.group(1)!;
      out[last] = m.group(2)!;
    } else if (last != null && raw.isNotEmpty) {
      out[last] = '${out[last]}\n$raw';
    }
  }
  return out;
}

/// Looks [name] up in [env], ignoring case on Windows (`Path` vs `PATH`).
String? envLookup(Map<String, String> env, String name, NodeOs os) {
  final exact = env[name];
  if (exact != null || !os.isWindows) return exact;
  final lower = name.toLowerCase();
  for (final e in env.entries) {
    if (e.key.toLowerCase() == lower) return e.value;
  }
  return null;
}

/// The shell-script expression locating the node's profile file, assigned to
/// `f` (POSIX) or `$f` (PowerShell) — mirroring `omnyshellHome`:
/// `$OMNYSHELL_HOME`, else the home directory, plus `.omnyshell/profile.yaml`.
String _profileLocator(NodeOs os) => os.isWindows
    ? r'$h=if($env:OMNYSHELL_HOME){$env:OMNYSHELL_HOME}elseif($env:HOME)'
          r'{$env:HOME}else{$env:USERPROFILE};'
          r"$f=Join-Path (Join-Path $h '.omnyshell') 'profile.yaml';"
    : r'f="${OMNYSHELL_HOME:-$HOME}/.omnyshell/profile.yaml"; ';

/// The shell-script expression locating the rc file `--os` edits on a POSIX
/// node, assigned to `f`: `.zshrc` (honoring `ZDOTDIR`) for zsh, `.bashrc`
/// for bash — `.bash_profile` on macOS, whose terminals start login shells —
/// else `.profile`.
String _rcLocator(NodeOs os) {
  final bash = os == NodeOs.macos ? '.bash_profile' : '.bashrc';
  return 'case "\${SHELL##*/}" in '
      'zsh) f="\${ZDOTDIR:-\$HOME}/.zshrc";; '
      'bash) f="\$HOME/$bash";; '
      '*) f="\$HOME/.profile";; esac; ';
}

/// PowerShell: [expr] (a string) printed as the base64 of its UTF-8 bytes.
///
/// A PowerShell exec writes stdout in the console's OEM code page, which
/// turns any non-ASCII character (a `é` in a value, the `—` in the profile
/// template's header) into `?` — and a read-edit-write would then save that
/// damage. Base64 is ASCII, so the text arrives intact whatever the code page.
String _psBase64(String expr) =>
    '[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]($expr)))';

/// Decodes one [_psBase64] line (empty for an empty line).
String _fromBase64(String line) =>
    line.trim().isEmpty ? '' : utf8.decode(base64.decode(line.trim()));

/// The script printing the located file's path on the first line and its
/// content (if it exists) after it. On Windows both are base64 lines (see
/// [_psBase64]); [EnvStore._read] decodes them.
String _readFileScript(NodeOs os, String locator) => os.isWindows
    ? '$locator[Console]::Out.WriteLine(${_psBase64(r'$f')});'
          r'if(Test-Path -LiteralPath $f){[Console]::Out.WriteLine('
          '${_psBase64(r'[IO.File]::ReadAllText($f)')})}'
    : "$locator printf '%s\\n' \"\$f\"; [ ! -f \"\$f\" ] || cat \"\$f\"";

/// The script replacing the located file with [text] in one step: written
/// beside it (copying its permissions first) and renamed over it, so a node
/// reading it mid-write never sees half a file. A symlinked file is written
/// through, keeping the link.
String _writeFileScript(NodeOs os, String locator, String text) {
  if (os.isWindows) {
    return '$locator\$d=Split-Path -Parent \$f;'
        r'New-Item -ItemType Directory -Force -Path $d | Out-Null;'
        r'$t="$f.tmp";'
        '[IO.File]::WriteAllText(\$t,${psQuote(text)},'
        r'(New-Object Text.UTF8Encoding $false));'
        r'Move-Item -Force -LiteralPath $t -Destination $f';
  }
  final q = shQuote(text);
  return '$locator'
      'mkdir -p "\$(dirname "\$f")" || exit 1; '
      'if [ -L "\$f" ]; then printf \'%s\' $q > "\$f"; else '
      't="\$f.tmp.\$\$"; '
      '{ [ ! -f "\$f" ] || cp -p "\$f" "\$t"; } && '
      'printf \'%s\' $q > "\$t" && mv -f "\$t" "\$f" || '
      '{ rm -f "\$t"; exit 1; }; fi';
}

/// A text file on the node: where it is, and what it holds (empty when it
/// does not exist yet).
typedef RemoteFile = ({String path, String text});

/// Reads and writes the env locations of [command]'s node for context [c].
class EnvStore {
  /// The command doing the work (runs scripts, knows the node OS).
  final SystemCommand command;

  /// The context it runs in.
  final LocalCommandContext c;

  /// Creates a store.
  EnvStore(this.command, this.c);

  /// The node's OS family.
  NodeOs get os => command.nodeOs(c);

  /// The live session's shell family.
  ShellFamily get family => c.effectiveShellFamily;

  /// Whether session-scoped changes are possible: the host can run commands
  /// quietly in the live shell.
  bool get hasSession => c.captureInSession != null;

  /// The `PATH` separator of the live session: `:` in any POSIX shell — Git
  /// Bash on a Windows node included — else the node OS's. The profile, the
  /// registry and exec sessions use [NodeOs.pathSeparator].
  String get sessionPathSeparator =>
      family == ShellFamily.posix ? ':' : os.pathSeparator;

  /// The environment of the live session when there is one, else of a fresh
  /// exec session (what new sessions get); [fromSession] says which.
  Future<({Map<String, String> env, bool fromSession})> readEnv() async {
    final capture = c.captureInSession;
    if (capture != null) {
      final r = await capture(sessionEnvScript(family));
      return (env: parseEnvListing(r.output), fromSession: true);
    }
    final r = await command.runScriptChecked(
      c,
      sessionEnvScript(os.scriptFamily),
    );
    return (env: parseEnvListing(r.stdout), fromSession: false);
  }

  /// The quiet session runner, or a [SystemCommandException] explaining that
  /// there is no live session to change and pointing at `--permanent`.
  Future<SessionCommandResult> Function(String command) requireSession() =>
      c.captureInSession ??
      (throw const SystemCommandException(
        'no live interactive shell to change here (cmd sessions and '
        'non-interactive runs have none); use --permanent',
      ));

  /// Sets [name] to [value] (or removes it when `null`) in the live session.
  /// Throws [SystemCommandException] when there is no session to change.
  Future<void> applyToSession(String name, String? value) async {
    final capture = requireSession();
    if (value != null && family == ShellFamily.cmd && value.contains('"')) {
      throw const SystemCommandException(
        'cmd cannot hold a value with a double quote',
      );
    }
    final r = await capture(
      value == null
          ? sessionUnsetScript(family, name)
          : sessionSetScript(family, name, value),
    );
    if (r.exitCode != null && r.exitCode != 0) {
      final out = r.output.trim();
      throw SystemCommandException(
        out.isEmpty ? 'the shell rejected the change' : out,
      );
    }
  }

  /// The node profile: its path and text.
  Future<RemoteFile> readProfile() => _read(_profileLocator(os));

  /// Applies [edit] to the node profile's text and writes it back if it
  /// changed. Returns the profile's path and whether it changed.
  Future<({String path, bool changed})> editProfile(
    String Function(String text) edit,
  ) => _edit(_profileLocator(os), edit);

  /// The unexpanded `env` entries of the node profile. Throws
  /// [SystemCommandException] when the profile does not parse.
  Future<Map<String, String>> readProfileEntries() async {
    final file = await readProfile();
    try {
      return readProfileEnv(file.text, source: file.path);
    } on FormatException catch (e) {
      throw SystemCommandException(e.message);
    }
  }

  /// Applies [edit] to the POSIX rc file `--os` targets (see [_rcLocator]).
  Future<({String path, bool changed})> editRcFile(
    String Function(String text) edit,
  ) => _edit(_rcLocator(os), edit);

  /// The Windows user-scope value of [name] (registry), or `null` when unset.
  ///
  /// With [raw], `%VAR%` references come back unexpanded — what a
  /// read-modify-write of `Path` (a `REG_EXPAND_SZ`) must start from, or it
  /// would save every reference frozen to today's value.
  Future<String?> readWindowsUserEnv(String name, {bool raw = false}) async {
    final get = raw
        ? r"$k=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment');"
              '\$v=if(\$k){\$k.GetValue(${psQuote(name)},\$null,'
              "'DoNotExpandEnvironmentNames')};"
        : '\$v=[Environment]::GetEnvironmentVariable(${psQuote(name)},'
              "'User');";
    final r = await command.runScriptChecked(
      c,
      '${get}if(\$null -ne \$v){\'=\'+${_psBase64(r'$v')}}',
    );
    final out = r.stdout.trim();
    return out.startsWith('=') ? _fromBase64(out.substring(1)) : null;
  }

  /// Sets (or, with `null`, removes) [name] in the Windows user environment.
  /// New omnyshell sessions see it at once: the node rebuilds each session's
  /// environment from the registry.
  ///
  /// With [expandable], the value is stored as `REG_EXPAND_SZ` so its `%VAR%`
  /// references keep expanding (as Windows stores the user `Path`);
  /// `SetEnvironmentVariable` would store a plain `REG_SZ`. Clearing a
  /// throwaway variable afterwards makes Windows broadcast the settings
  /// change, as `SetEnvironmentVariable` itself does, so newly started
  /// programs pick it up.
  Future<void> writeWindowsUserEnv(
    String name,
    String? value, {
    bool expandable = false,
  }) => command.runScriptChecked(
    c,
    expandable && value != null
        ? r"$k=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment');"
              '\$k.SetValue(${psQuote(name)},${psQuote(value)},'
              r'[Microsoft.Win32.RegistryValueKind]::ExpandString);$k.Close();'
              r"[Environment]::SetEnvironmentVariable('OMNYSHELL_BROADCAST',"
              r"$null,'User')"
        : '[Environment]::SetEnvironmentVariable(${psQuote(name)},'
              '${value == null ? r'$null' : psQuote(value)},\'User\')',
  );

  /// Reads the file [locator] finds (see [_readFileScript]): its path, and its
  /// text or `''` when it does not exist. Used by [readProfile] and [_edit].
  Future<RemoteFile> _read(String locator) async {
    final r = await command.runScriptChecked(c, _readFileScript(os, locator));
    final out = r.stdout.replaceAll('\r\n', '\n');
    if (os.isWindows) {
      final lines = out.split('\n');
      return (
        path: _fromBase64(lines.first),
        text: lines.length > 1 ? _fromBase64(lines[1]) : '',
      );
    }
    final nl = out.indexOf('\n');
    if (nl < 0) return (path: out.trim(), text: '');
    return (path: out.substring(0, nl).trim(), text: out.substring(nl + 1));
  }

  /// Read-modify-write of the file [locator] finds: applies [edit] to its text
  /// and writes the result back atomically ([_writeFileScript]) only when it
  /// changed, so a no-op command leaves the file (and its mtime) untouched.
  /// Backs [editProfile] and [editRcFile]; an edit that cannot parse the text
  /// (`FormatException`) is reported with the file's path.
  Future<({String path, bool changed})> _edit(
    String locator,
    String Function(String text) edit,
  ) async {
    final file = await _read(locator);
    final String updated;
    try {
      updated = edit(file.text);
    } on FormatException catch (e) {
      throw SystemCommandException('${file.path}: ${e.message}');
    }
    if (updated == file.text) return (path: file.path, changed: false);
    await command.runScriptChecked(c, _writeFileScript(os, locator, updated));
    return (path: file.path, changed: true);
  }
}
