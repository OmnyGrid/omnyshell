/// `:find` — search the node for files and directories by name, extension or
/// path, without remembering `find` vs `Get-ChildItem` syntax.
library;

import '../local_command.dart';
import '../remote_path.dart';
import 'command_line.dart';
import 'system_support.dart';

/// What `:find` looks for. Pure data, so the per-OS scripts built from it are
/// unit-testable.
class FindQuery {
  /// The directory searched, absolute or relative to the node's cwd.
  final String dir;

  /// A name glob (`*.dart`), or `null` for any name.
  final String? name;

  /// Extensions without the dot (`dart`, `yaml`); empty for any.
  final List<String> extensions;

  /// A substring the path below [dir] must contain, or `null`.
  final String? pathContains;

  /// `f` (files only), `d` (directories only), or `null` for both.
  final String? type;

  /// Maximum depth below [dir] (1 = direct children); 0 means unlimited.
  final int depth;

  /// Whether dot-files and dot-directories are searched.
  final bool hidden;

  /// Whether name/extension/path matching ignores case.
  final bool ignoreCase;

  /// The most results shown; 0 means unlimited.
  final int limit;

  /// Creates a query.
  const FindQuery({
    required this.dir,
    this.name,
    this.extensions = const [],
    this.pathContains,
    this.type,
    this.depth = 0,
    this.hidden = false,
    this.ignoreCase = false,
    this.limit = FindCommand.defaultLimit,
  });
}

/// The POSIX `find` script for [q], printing one path per line relative to
/// [FindQuery.dir] as `./…`. One extra result beyond the limit is printed so
/// the caller can tell the listing was cut.
String posixFindScript(FindQuery q) {
  // Searching from inside the directory keeps every printed path relative
  // (`./src/a.dart`), whatever the directory was called.
  final sb = StringBuffer(
    'cd ${NodeOs.linux.quotePath(q.dir)} || exit 1; ${_findLauncher(q)}',
  );
  sb.write(' . -mindepth 1');
  if (q.depth > 0) sb.write(' -maxdepth ${q.depth}');
  // Prune dot-entries unless asked for them — or unless the search starts in
  // a hidden directory itself, which the user plainly wants searched.
  final base = remoteBasename(q.dir);
  final rootHidden = base.startsWith('.') && base != '.' && base != '..';
  if (!q.hidden && !rootHidden) sb.write(r" \( -name '.?*' -prune \) -o");
  final tests = <String>[];
  if (q.type != null) tests.add('-type ${q.type}');
  final nameTest = q.ignoreCase ? '-iname' : '-name';
  if (q.name != null) tests.add('$nameTest ${shQuote(q.name!)}');
  if (q.extensions.isNotEmpty) {
    final alts = [
      for (final e in q.extensions) '$nameTest ${shQuote('*.$e')}',
    ].join(' -o ');
    tests.add(
      q.extensions.length == 1
          ? alts
          : r'\( '
                '$alts'
                r' \)',
    );
  }
  if (q.pathContains != null) {
    final pathTest = q.ignoreCase ? '-ipath' : '-path';
    tests.add('$pathTest ${shQuote('*${q.pathContains}*')}');
  }
  sb.write(
    tests.isEmpty
        ? ' -print'
        : r' \( '
              '${tests.join(' ')}'
              r' \) -print',
  );
  if (q.limit > 0) {
    // Print limit+1 results (the extra one tells the caller the listing was
    // cut), then stop `find` explicitly. `| head` alone is not enough: the
    // node is a Dart process, which ignores SIGPIPE, and its children inherit
    // that — so a `find` whose reader has gone keeps walking the whole tree
    // (all of `/` for `:find / x`). The launcher printed find's PID first.
    sb.write(
      " | awk -v n=${q.limit + 1} 'NR==1{p=\$0;next} {print} "
      'NR>n{system("kill " p " 2>/dev/null");exit}\'',
    );
  }
  return sb.toString();
}

/// How [posixFindScript] starts `find`: directly when unlimited, else through
/// `sh -c 'echo $$; exec find "$@"'` so the first line out is find's own PID
/// (the `exec` keeps the shell's), which the reader uses to stop it.
String _findLauncher(FindQuery q) =>
    q.limit > 0 ? r"""sh -c 'echo $$; exec find "$@"' sh""" : 'find';

/// The PowerShell script for [q], printing paths relative to
/// [FindQuery.dir] (with `\` separators on Windows). Matching is
/// case-insensitive, as Windows file names are.
String windowsFindScript(FindQuery q) {
  final conds = <String>[];
  // Get-ChildItem has no prune: hidden entries are filtered by their relative
  // path having a dot-segment, so nothing inside a dot-directory shows either.
  if (!q.hidden) conds.add(r"$r -notmatch '(^|[\\/])\.'");
  if (q.name != null) conds.add('\$_.Name -like ${psQuote(q.name!)}');
  if (q.extensions.isNotEmpty) {
    final list = q.extensions.map((e) => psQuote('.${e.toLowerCase()}'));
    conds.add('@(${list.join(',')}) -contains \$_.Extension.ToLower()');
  }
  if (q.pathContains != null) {
    conds.add('\$r -like ${psQuote('*${q.pathContains}*')}');
  }
  final kind = switch (q.type) {
    'f' => ' -File',
    'd' => ' -Directory',
    _ => '',
  };
  // `-Depth 0` lists direct children, so `find -maxdepth N` is `-Depth N-1`.
  final depth = q.depth > 0 ? ' -Depth ${q.depth - 1}' : '';
  final where = conds.isEmpty ? r'$true' : conds.join(' -and ');
  final dir = NodeOs.windows.quotePath(q.dir);
  final sb = StringBuffer()
    ..write(r"$ErrorActionPreference='SilentlyContinue';")
    ..write('try{\$root=(Resolve-Path -LiteralPath $dir -ErrorAction Stop)')
    ..write(r'.ProviderPath}catch{')
    ..write('[Console]::Error.WriteLine(\'no such directory: \'+$dir);exit 2};')
    // The root as each listing spells it: `Resolve-Path` keeps an 8.3 short
    // name (`C:\Users\RUNNER~1\…`) where `Get-ChildItem` reports the long
    // one, so a single `Substring($root.Length)` can cut a path in the wrong
    // place. Every spelling is tried, longest first; a direct child's parent
    // is the one the recursive listing uses.
    ..write(
      r'$c=Get-ChildItem -LiteralPath $root -Force|Select-Object -First 1;',
    )
    ..write(r'$pre=@($root,(Get-Item -LiteralPath $root -Force).FullName)+')
    ..write(r'@(if($c){Split-Path -Parent $c.FullName})|')
    ..write(r'Sort-Object Length -Descending;')
    // `-Force` lists hidden-attribute entries too; dot-entries are filtered
    // by [where] unless asked for.
    ..write('Get-ChildItem -LiteralPath \$root -Recurse -Force$kind$depth | ')
    ..write(r'ForEach-Object{$f=$_.FullName;$r=$f;foreach($p in $pre){')
    ..write(r'if($f.StartsWith($p,[StringComparison]::OrdinalIgnoreCase))')
    ..write(r"{$r=$f.Substring($p.Length);break}};$r=$r.TrimStart('\','/');")
    ..write('if($where){\$r}}');
  // `Select-Object -First` stops the pipeline once it has enough, so a broad
  // search of a large tree ends early.
  if (q.limit > 0) sb.write(' | Select-Object -First ${q.limit + 1}');
  return sb.toString();
}

/// `:find [dir] [pattern] [options]` — see [usage].
class FindCommand extends SystemCommand {
  /// Results shown when `--limit` is not given.
  static const defaultLimit = 200;

  @override
  String get name => 'find';

  @override
  String get description => 'Find files on the node by name, extension, path';

  @override
  String get usageLine =>
      ':find [dir] [pattern] [--ext a,b] [--path s] [--type f|d] '
      '[--depth n] [--hidden] [-i] [--limit n]';

  @override
  String? get usage =>
      '$usageLine\n'
      '    Search below dir (default: the current directory). A pattern with\n'
      '    no * ? [ matches anywhere in the name (`:find conf` = `*conf*`).\n'
      '    A lone argument is the pattern, unless it looks like a path\n'
      '    (`/…`, `~…`, `./…`, `C:\\…` or ends in `/`).\n'
      '    --name g    name glob          --ext a,b   extensions\n'
      '    --path s    path contains s    --type f|d  files or directories\n'
      '    --depth n   levels to descend  --hidden    include dot-entries\n'
      '    -i          ignore case        --limit n   max results '
      '($defaultLimit; 0 = all)';

  @override
  Future<void> execute(LocalCommandContext c, List<String> args) async {
    final o = parseCommandOptions(
      args,
      flags: const {
        '--hidden': 'hidden',
        '-H': 'hidden',
        '-i': 'ignore-case',
        '--ignore-case': 'ignore-case',
      },
      options: const {
        '--name': 'name',
        '-n': 'name',
        '--ext': 'ext',
        '-e': 'ext',
        '--path': 'path',
        '-p': 'path',
        '--type': 'type',
        '-t': 'type',
        '--depth': 'depth',
        '-d': 'depth',
        '--limit': 'limit',
        '-l': 'limit',
      },
    );
    final type = o.value('type');
    if (type != null && type != 'f' && type != 'd') {
      throw const CommandUsageException('--type must be f or d');
    }
    var dir = '.';
    var name = o.value('name');
    final pos = o.positionals;
    if (pos.length > 2) {
      throw const CommandUsageException('too many arguments');
    } else if (pos.length == 2) {
      dir = pos[0];
      name = pos[1];
    } else if (pos.length == 1) {
      if (_looksLikeDir(pos[0])) {
        dir = pos[0];
      } else {
        name = pos[0];
      }
    }
    if (name != null && !RegExp(r'[*?\[]').hasMatch(name)) name = '*$name*';
    final extensions = [
      for (final e in (o.value('ext') ?? '').split(','))
        if (e.trim().isNotEmpty) e.trim().replaceFirst(RegExp(r'^\*?\.'), ''),
    ];
    final cwd = knownRemoteCwd(c);
    final query = FindQuery(
      // A Git Bash-style `/c/…` directory means `C:\…` to PowerShell.
      dir: resolveRemotePath(
        nodeOs(c).isWindows ? fromMsysPath(dir) : dir,
        cwd: cwd,
      ),
      name: name,
      extensions: extensions,
      pathContains: o.value('path'),
      type: type,
      depth: o.intValue('depth', 0),
      hidden: o.flag('hidden'),
      ignoreCase: o.flag('ignore-case'),
      limit: o.intValue('limit', defaultLimit),
    );
    final os = nodeOs(c);
    final script = os.isWindows
        ? windowsFindScript(query)
        : posixFindScript(query);
    final r = await runScript(c, script, cwd: cwd);
    final found = [
      for (final line in r.lines)
        line.startsWith('./') ? line.substring(2) : line,
    ];
    if (found.isEmpty) {
      // `find` exits non-zero both for a missing directory (nothing found) and
      // for unreadable subdirectories (partial results): only the former is
      // an error worth reporting on its own.
      c.writeLine(r.exitCode != 0 ? 'find: ${r.failure}' : 'No matches.');
      return;
    }
    // Paths come back relative to the search root; say where that is when it
    // is not simply the current directory.
    if (dir != '.') c.writeLine('in ${query.dir}:');
    final shown = query.limit > 0 && found.length > query.limit
        ? found.sublist(0, query.limit)
        : found;
    shown.forEach(c.writeLine);
    if (shown.length < found.length) {
      c.writeLine(
        '… more than ${query.limit} matches; narrow the search or use '
        '--limit 0',
      );
    }
  }

  /// Whether a lone argument names a directory to search rather than a name
  /// pattern: an absolute, home-relative, explicitly relative or Windows path,
  /// or one ending in a separator.
  static bool _looksLikeDir(String s) =>
      s == '.' ||
      s == '..' ||
      s.startsWith('/') ||
      s.startsWith('~') ||
      s.startsWith('./') ||
      s.startsWith('../') ||
      s.endsWith('/') ||
      s.endsWith(r'\') ||
      RegExp(r'^[A-Za-z]:([\\/]|$)').hasMatch(s);
}
