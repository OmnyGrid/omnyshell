/// `:path` — inspect and edit `PATH` on the node entry by entry, for the live
/// session or permanently.
library;

import '../../../domain/backend/shell_family.dart';
import '../../../shared/profile_env_edit.dart';
import '../local_command.dart';
import '../remote_path.dart';
import 'command_line.dart';
import 'env_scope.dart';
import 'rc_block.dart';
import 'system_support.dart';

/// [dir] normalized for comparison: trailing separators dropped (a root
/// keeps its own), and lower-cased on Windows, whose paths ignore case.
String normalizePathEntry(String dir, NodeOs os) {
  var d = dir.trim();
  while (d.length > 1 && (d.endsWith('/') || d.endsWith(r'\'))) {
    if (os.isWindows && RegExp(r'^[A-Za-z]:[\\/]$').hasMatch(d)) break;
    d = d.substring(0, d.length - 1);
  }
  return os.isWindows ? d.toLowerCase() : d;
}

/// [value] split into `PATH` entries on [separator], by default [os]'s.
List<String> splitPathValue(String value, NodeOs os, {String? separator}) =>
    value.isEmpty ? <String>[] : value.split(separator ?? os.pathSeparator);

/// [entries] with [dir] added — first when [front], else last — and any
/// earlier copy of it removed.
List<String> addPathEntry(
  List<String> entries,
  String dir,
  NodeOs os, {
  required bool front,
}) {
  final key = normalizePathEntry(dir, os);
  final rest = entries.where((e) => normalizePathEntry(e, os) != key).toList();
  return front ? [dir, ...rest] : [...rest, dir];
}

/// [entries] without any copy of [dir].
List<String> removePathEntry(List<String> entries, String dir, NodeOs os) {
  final key = normalizePathEntry(dir, os);
  return entries.where((e) => normalizePathEntry(e, os) != key).toList();
}

/// Matches a reference to the inherited `PATH` inside a profile value.
final _inheritedPathRef = RegExp(r'\$\{PATH\}|\$PATH\b');

/// `:path [list | add DIR | remove DIR | set VALUE]` — see [usage].
class PathCommand extends SystemCommand {
  @override
  String get name => 'path';

  @override
  String get description => 'List or edit PATH entries (session or permanent)';

  @override
  String get usageLine =>
      ':path [list | add DIR [--append] | remove DIR | set VALUE] '
      '[--permanent] [--os]';

  @override
  String? get usage =>
      '$usageLine\n'
      '    list shows each entry, flagging [missing] and [dup] ones.\n'
      '    add puts DIR first (--append: last); changes apply to this session.\n'
      '    --permanent  also save to the node profile, for every new session\n'
      '    --os         also save for shells outside omnyshell; implies\n'
      '                 --permanent';

  @override
  Future<void> execute(LocalCommandContext c, List<String> args) async {
    final o = parseCommandOptions(
      args,
      flags: {...EnvScope.flags, '--append': 'append', '-a': 'append'},
    );
    final pos = o.positionals;
    final sub = pos.isEmpty ? 'list' : pos.first;
    final rest = pos.isEmpty ? const <String>[] : pos.sublist(1);
    final scope = EnvScope.of(o);
    final store = EnvStore(this, c);
    switch (sub) {
      case 'list' || 'ls':
        if (rest.isNotEmpty) {
          throw const CommandUsageException('list takes no arguments');
        }
        await _list(c, store, scope);
      case 'add':
        if (rest.length != 1) throw const CommandUsageException('add DIR');
        final dir = await _resolveDir(c, store, rest.single);
        await _change(
          c,
          store,
          scope,
          describe: 'Added $dir to PATH',
          edit: (entries, d) =>
              addPathEntry(entries, d, store.os, front: !o.flag('append')),
          dir: dir,
          adding: true,
          front: !o.flag('append'),
        );
      case 'remove' || 'rm' || 'del':
        if (rest.length != 1) throw const CommandUsageException('remove DIR');
        final dir = await _resolveDir(c, store, rest.single);
        await _change(
          c,
          store,
          scope,
          describe: 'Removed $dir from PATH',
          edit: (entries, d) => removePathEntry(entries, d, store.os),
          dir: dir,
          adding: false,
          front: false,
        );
      case 'set':
        if (rest.length != 1) {
          throw const CommandUsageException('set VALUE (quote it)');
        }
        await _setWhole(c, store, scope, rest.single);
      default:
        throw CommandUsageException('unknown subcommand $sub');
    }
  }

  /// [dir] made absolute: relative to the remote cwd, and `~` expanded to the
  /// node user's home (PATH lookups do not expand `~` in every shell). On a
  /// Windows node the result is a drive path (`C:\…`), even when typed (or
  /// the home read) in Git Bash's `/c/…` form: the profile and registry need
  /// that form, and [_change] converts back for a Git Bash session.
  Future<String> _resolveDir(
    LocalCommandContext c,
    EnvStore store,
    String dir,
  ) async {
    final resolved = await _resolveDirAsTyped(c, store, dir);
    return store.os.isWindows ? fromMsysPath(resolved) : resolved;
  }

  /// [_resolveDir] before the Windows drive-path normalization.
  Future<String> _resolveDirAsTyped(
    LocalCommandContext c,
    EnvStore store,
    String dir,
  ) async {
    if (dir == '~' || dir.startsWith('~/') || dir.startsWith(r'~\')) {
      final env = (await store.readEnv()).env;
      final home =
          envLookup(
            env,
            store.os.isWindows ? 'USERPROFILE' : 'HOME',
            store.os,
          ) ??
          envLookup(env, 'HOME', store.os);
      if (home == null) {
        throw const SystemCommandException('cannot tell the home directory');
      }
      return '$home${dir.substring(1)}';
    }
    return resolveRemotePath(dir, cwd: knownRemoteCwd(c));
  }

  Future<void> _list(
    LocalCommandContext c,
    EnvStore store,
    EnvScope scope,
  ) async {
    final os = store.os;
    String value;
    String source;
    String? separator; // the node OS's unless read from the live session
    if (scope.profile) {
      final entries = await store.readProfileEntries();
      final v = envLookup(entries, 'PATH', os);
      if (v == null) {
        c.writeLine(
          'The node profile sets no PATH (sessions inherit the '
          "node's own).",
        );
        return;
      }
      value = v;
      source = 'node profile';
    } else {
      final read = await store.readEnv();
      value = envLookup(read.env, 'PATH', os) ?? '';
      source = read.fromSession ? 'this session' : 'new sessions';
      if (read.fromSession) separator = store.sessionPathSeparator;
    }
    final entries = splitPathValue(value, os, separator: separator);
    if (entries.isEmpty) {
      c.writeLine('PATH is empty ($source).');
      return;
    }
    // One exec tests every entry for existence (session-independent). A Git
    // Bash session's `/c/…` entries are tested as the `C:\…` they stand for.
    final probe = os.isWindows
        ? 'foreach(\$d in @(${entries.map(fromMsysPath).map(psQuote).join(',')})){'
              r"if($d -and (Test-Path -LiteralPath $d -PathType Container))"
              r"{'1'}else{'0'}}"
        : 'for d in ${entries.map(shQuote).join(' ')}; do '
              'if [ -n "\$d" ] && [ -d "\$d" ]; then echo 1; else echo 0; fi; '
              'done';
    List<String> exists;
    try {
      exists = (await runScript(c, probe)).lines;
    } on Object {
      exists = const [];
    }
    c.writeLine('PATH ($source):');
    final seen = <String>{};
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final flags = [
        if (i < exists.length &&
            exists[i].trim() == '0' &&
            !_inheritedPathRef.hasMatch(e))
          'missing',
        if (!seen.add(normalizePathEntry(e, os))) 'dup',
      ];
      final label = e.isEmpty ? '(empty: the current directory)' : e;
      c.writeLine(
        '${'${i + 1}'.padLeft(4)}  $label'
        '${flags.isEmpty ? '' : '  [${flags.join(', ')}]'}',
      );
    }
  }

  /// Applies an entry-level change ([edit]) to the session's PATH and, per
  /// [scope], to the profile and the OS location.
  Future<void> _change(
    LocalCommandContext c,
    EnvStore store,
    EnvScope scope, {
    required String describe,
    required List<String> Function(List<String> entries, String dir) edit,
    required String dir,
    required bool adding,
    required bool front,
  }) async {
    final os = store.os;
    final sep = os.pathSeparator;

    // The session: always changed when there is one (it is the default
    // scope); without one, only a permanent change is possible. A POSIX
    // session on a Windows node (Git Bash) keeps a `:`-separated PATH of
    // `/c/…` entries, so the directory is put in that form there.
    if (store.hasSession) {
      final read = await store.readEnv();
      final sessionSep = store.sessionPathSeparator;
      final sessionDir = os.isWindows && store.family == ShellFamily.posix
          ? toMsysPath(dir)
          : dir;
      final before = splitPathValue(
        envLookup(read.env, 'PATH', os) ?? '',
        os,
        separator: sessionSep,
      );
      final after = edit(before, sessionDir);
      if (!adding && after.length == before.length) {
        c.writeLine('$dir is not in this session\'s PATH');
      } else {
        await store.applyToSession('PATH', after.join(sessionSep));
        c.writeLine('$describe for this session.');
      }
    } else if (!scope.profile) {
      store.requireSession(); // throws, explaining and suggesting --permanent
    }
    if (!scope.profile) return;

    // The profile: edit its PATH when it has one; otherwise start one that
    // keeps inheriting the node's PATH via `${PATH}`.
    var inherited = false;
    final profile = await store.editProfile((text) {
      final entries = readProfileEnv(text);
      final current = entries['PATH'];
      final List<String> base = current == null
          ? [r'${PATH}']
          : splitPathValue(current, os);
      final next = edit(base, dir);
      if (!adding &&
          next.length == base.length &&
          base.any(_inheritedPathRef.hasMatch)) {
        inherited = true;
      }
      if (current == null && !adding) return text;
      return setProfileEnv(text, 'PATH', next.join(sep));
    });
    if (inherited) {
      c.writeLine(
        '$dir is not in ${profile.path}: it comes from the node\'s own PATH '
        '(change it there, or `omnyshell node profile sync` after)',
      );
    } else {
      c.writeLine(
        profile.changed
            ? '$describe in ${profile.path} (new sessions)'
            : 'No change to ${profile.path}',
      );
    }

    if (!scope.os) return;
    if (os.isWindows) {
      // Raw (`%VAR%` unexpanded) and written back expandable, as Windows
      // keeps the user Path.
      final user = await store.readWindowsUserEnv('Path', raw: true) ?? '';
      final entries = splitPathValue(user, os);
      final next = edit(entries, dir);
      if (!adding && next.length == entries.length) {
        c.writeLine(
          '$dir is not in the Windows user Path (a machine-wide entry needs '
          'an administrator to remove)',
        );
        return;
      }
      await store.writeWindowsUserEnv('Path', next.join(sep), expandable: true);
      c.writeLine('$describe in the Windows user Path');
    } else {
      final rc = await store.editRcFile(
        (t) => adding ? rcAddPath(t, dir, front: front) : rcRemovePath(t, dir),
      );
      c.writeLine(
        rc.changed
            ? '$describe in ${rc.path}'
            : adding
            ? 'No change to ${rc.path}'
            : '$dir was not added by omnyshell in ${rc.path}',
      );
    }
  }

  /// `:path set VALUE`: replaces PATH outright.
  Future<void> _setWhole(
    LocalCommandContext c,
    EnvStore store,
    EnvScope scope,
    String value,
  ) async {
    if (scope.os) {
      throw const CommandUsageException(
        'set replaces PATH whole; with --os use add/remove instead',
      );
    }
    // Without a session and without --permanent, this throws (explaining).
    if (store.hasSession || !scope.profile) {
      await store.applyToSession('PATH', value);
      c.writeLine('Set PATH for this session.');
    }
    if (scope.profile) {
      final profile = await store.editProfile(
        (t) => setProfileEnv(t, 'PATH', value),
      );
      c.writeLine('Set PATH in ${profile.path} (new sessions)');
    }
  }
}
