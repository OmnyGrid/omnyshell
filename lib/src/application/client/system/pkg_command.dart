/// `:pkg` — install, remove, upgrade and search software on the node with
/// whatever package manager it has: Homebrew, apt, dnf/yum, pacman, zypper,
/// apk, winget, Scoop or Chocolatey.
library;

import '../local_command.dart';
import '../remote_path.dart';
import 'command_line.dart';
import 'system_support.dart';

/// The operations `:pkg` maps onto a package manager.
enum PkgOp {
  /// Installs packages.
  install,

  /// Removes packages.
  remove,

  /// Upgrades the named packages, or everything when none are named.
  upgrade,

  /// Searches the repositories.
  search,

  /// Lists installed packages.
  list,

  /// Shows details of one package.
  info;

  /// Whether the operation changes the system (and so is confirmed first and
  /// may need `sudo`).
  bool get mutates =>
      this == PkgOp.install || this == PkgOp.remove || this == PkgOp.upgrade;
}

/// A package manager: how to drive it non-interactively, and whether it needs
/// root.
class PackageManager {
  /// Its name as `:pkg --manager` takes it (`apt`, `brew`, …).
  final String name;

  /// The executable probed for on the node.
  final String executable;

  /// Whether changes need root (`sudo` when not already root).
  final bool needsRoot;

  /// The command (after the executable) for each operation, given the
  /// already-quoted [args]; `null` when the operation needs arguments it was
  /// not given.
  final String? Function(PkgOp op, List<String> args) _command;

  /// Environment assignments prefixed to every command (`NONINTERACTIVE=1`).
  final String envPrefix;

  const PackageManager._(
    this.name,
    this.executable,
    this._command, {
    this.needsRoot = false,
    this.envPrefix = '',
  });

  /// The full command line running [op] on [packages] with this manager found
  /// at [path] on a node of [os], prefixed with [sudo] when given (`sudo` or
  /// `sudo -n`).
  String commandLine(
    PkgOp op,
    List<String> packages, {
    required String path,
    required NodeOs os,
    String sudo = '',
  }) {
    final tail = _command(op, packages.map(os.quote).toList());
    if (tail == null) throw CommandUsageException('${op.name} needs a package');
    final exe = os.quote(path);
    // PowerShell takes a quoted string as a value, not a command, unless it
    // is invoked with the call operator.
    final run = os.isWindows ? '& $exe' : exe;
    final env = envPrefix.isEmpty
        ? ''
        : sudo.isEmpty
        ? '$envPrefix '
        : 'env $envPrefix ';
    return '${sudo.isEmpty ? '' : '$sudo '}$env$run $tail'.trimRight();
  }

  /// Every manager, in order of preference within each OS.
  static final List<PackageManager> all = [
    PackageManager._(
      'brew',
      'brew',
      (op, a) => switch (op) {
        PkgOp.install => 'install ${a.join(' ')}',
        PkgOp.remove => 'uninstall ${a.join(' ')}',
        PkgOp.upgrade => 'upgrade ${a.join(' ')}',
        PkgOp.search => 'search ${a.join(' ')}',
        PkgOp.list => 'list --versions',
        PkgOp.info => 'info ${a.join(' ')}',
      },
      envPrefix: 'NONINTERACTIVE=1',
    ),
    PackageManager._(
      'apt',
      'apt-get',
      (op, a) => switch (op) {
        PkgOp.install => 'install -y ${a.join(' ')}',
        PkgOp.remove => 'remove -y ${a.join(' ')}',
        PkgOp.upgrade =>
          a.isEmpty ? 'upgrade -y' : 'install --only-upgrade -y ${a.join(' ')}',
        // apt-get has no search/list/show; apt-cache and dpkg-query do.
        PkgOp.search => null,
        PkgOp.list => null,
        PkgOp.info => null,
      },
      needsRoot: true,
      envPrefix: 'DEBIAN_FRONTEND=noninteractive',
    ),
    PackageManager._(
      'dnf',
      'dnf',
      (op, a) => switch (op) {
        PkgOp.install => 'install -y ${a.join(' ')}',
        PkgOp.remove => 'remove -y ${a.join(' ')}',
        PkgOp.upgrade => 'upgrade -y ${a.join(' ')}',
        PkgOp.search => 'search ${a.join(' ')}',
        PkgOp.list => 'list --installed',
        PkgOp.info => 'info ${a.join(' ')}',
      },
      needsRoot: true,
    ),
    PackageManager._(
      'yum',
      'yum',
      (op, a) => switch (op) {
        PkgOp.install => 'install -y ${a.join(' ')}',
        PkgOp.remove => 'remove -y ${a.join(' ')}',
        PkgOp.upgrade => 'update -y ${a.join(' ')}',
        PkgOp.search => 'search ${a.join(' ')}',
        PkgOp.list => 'list installed',
        PkgOp.info => 'info ${a.join(' ')}',
      },
      needsRoot: true,
    ),
    PackageManager._(
      'pacman',
      'pacman',
      (op, a) => switch (op) {
        PkgOp.install => '-S --noconfirm --needed ${a.join(' ')}',
        PkgOp.remove => '-R --noconfirm ${a.join(' ')}',
        PkgOp.upgrade =>
          a.isEmpty ? '-Syu --noconfirm' : '-S --noconfirm ${a.join(' ')}',
        PkgOp.search => '-Ss ${a.join(' ')}',
        PkgOp.list => '-Q',
        PkgOp.info => '-Si ${a.join(' ')}',
      },
      needsRoot: true,
    ),
    PackageManager._(
      'zypper',
      'zypper',
      (op, a) => switch (op) {
        PkgOp.install => '-n install ${a.join(' ')}',
        PkgOp.remove => '-n remove ${a.join(' ')}',
        PkgOp.upgrade => '-n update ${a.join(' ')}',
        PkgOp.search => 'search ${a.join(' ')}',
        PkgOp.list => 'search --installed-only',
        PkgOp.info => 'info ${a.join(' ')}',
      },
      needsRoot: true,
    ),
    PackageManager._(
      'apk',
      'apk',
      (op, a) => switch (op) {
        PkgOp.install => 'add ${a.join(' ')}',
        PkgOp.remove => 'del ${a.join(' ')}',
        PkgOp.upgrade => 'upgrade ${a.join(' ')}',
        PkgOp.search => 'search ${a.join(' ')}',
        PkgOp.list => 'info -v',
        PkgOp.info => 'info -a ${a.join(' ')}',
      },
      needsRoot: true,
    ),
    PackageManager._('winget', 'winget', (op, a) {
      const agree =
          '--accept-source-agreements --accept-package-agreements '
          '--disable-interactivity';
      return switch (op) {
        PkgOp.install => 'install ${a.join(' ')} $agree',
        PkgOp.remove => 'uninstall ${a.join(' ')} --disable-interactivity',
        PkgOp.upgrade =>
          a.isEmpty ? 'upgrade --all $agree' : 'upgrade ${a.join(' ')} $agree',
        PkgOp.search => 'search ${a.join(' ')} --accept-source-agreements',
        PkgOp.list => 'list --accept-source-agreements',
        PkgOp.info => 'show ${a.join(' ')} --accept-source-agreements',
      };
    }),
    PackageManager._(
      'scoop',
      'scoop',
      (op, a) => switch (op) {
        PkgOp.install => 'install ${a.join(' ')}',
        PkgOp.remove => 'uninstall ${a.join(' ')}',
        PkgOp.upgrade => a.isEmpty ? "update '*'" : 'update ${a.join(' ')}',
        PkgOp.search => 'search ${a.join(' ')}',
        PkgOp.list => 'list',
        PkgOp.info => 'info ${a.join(' ')}',
      },
    ),
    PackageManager._(
      'choco',
      'choco',
      (op, a) => switch (op) {
        PkgOp.install => 'install ${a.join(' ')} -y',
        PkgOp.remove => 'uninstall ${a.join(' ')} -y',
        PkgOp.upgrade =>
          a.isEmpty ? 'upgrade all -y' : 'upgrade ${a.join(' ')} -y',
        PkgOp.search => 'search ${a.join(' ')}',
        PkgOp.list => 'list',
        PkgOp.info => 'info ${a.join(' ')}',
      },
    ),
  ];

  /// The managers worth probing on [os], most preferred first. Linux ends with
  /// Homebrew (Linuxbrew) as a last resort.
  static List<PackageManager> candidatesFor(NodeOs os) {
    final names = switch (os) {
      NodeOs.macos => ['brew'],
      NodeOs.linux => ['apt', 'dnf', 'yum', 'pacman', 'zypper', 'apk', 'brew'],
      NodeOs.windows => ['winget', 'scoop', 'choco'],
    };
    return [for (final n in names) byName(n)!];
  }

  /// The manager called [name] (`apt-get` is accepted for `apt`), or `null`.
  static PackageManager? byName(String name) {
    final n = name == 'apt-get' ? 'apt' : name;
    for (final m in all) {
      if (m.name == n) return m;
    }
    return null;
  }
}

/// apt's read-only operations, which live in other tools than `apt-get`.
String? _aptReadOnly(PkgOp op, List<String> quoted) => switch (op) {
  PkgOp.search => 'apt-cache search ${quoted.join(' ')}',
  PkgOp.list => r"dpkg-query -W -f='${Package}\t${Version}\n'",
  PkgOp.info => 'apt-cache show ${quoted.join(' ')}',
  _ => null,
};

/// The probe script finding the managers [candidates] on the node: one
/// `name=path` line per manager found, then `uid=<n>` (POSIX).
String pkgProbeScript(NodeOs os, List<PackageManager> candidates) {
  if (os.isWindows) {
    final list = candidates.map((m) => psQuote(m.executable)).join(',');
    return 'foreach(\$m in @($list)){\$c=Get-Command \$m -ErrorAction Ignore '
        r'| Select-Object -First 1;if($c){$m+'
        "'='"
        r'+$c.Source}}';
  }
  // Homebrew often lives outside a non-login PATH: check its usual homes.
  final probes = candidates
      .map(
        (m) => m.name == 'brew'
            ? 'p=\$(command -v brew 2>/dev/null); '
                  'for b in /opt/homebrew/bin/brew /usr/local/bin/brew '
                  '/home/linuxbrew/.linuxbrew/bin/brew; do '
                  '[ -n "\$p" ] || { [ -x "\$b" ] && p=\$b; }; done; '
                  '[ -z "\$p" ] || echo "brew=\$p"; '
            : 'p=\$(command -v ${m.executable} 2>/dev/null) && '
                  'echo "${m.name}=\$p"; ',
      )
      .join();
  return '${probes}echo "uid=\$(id -u)"';
}

/// `:pkg <op> [packages] [--manager M] [-y]` — see [usage].
class PkgCommand extends SystemCommand {
  /// The package manager found on each node, keyed by node id: probed once
  /// per session, because the probe costs a round-trip and its answer does
  /// not change while connected. Also caches whether the node user is root.
  final Map<String, ({PackageManager manager, String path, bool root})>
  _managersCache = {};

  @override
  String get name => 'pkg';

  @override
  String get description => 'Install, remove or search software on the node';

  @override
  String get usageLine =>
      ':pkg install|remove|upgrade|search|list|info|which [pkg...] '
      '[--manager M] [-y]';

  @override
  String? get usage =>
      '$usageLine\n'
      '    Uses the node\'s package manager: brew (macOS); apt, dnf, yum,\n'
      '    pacman, zypper, apk (Linux); winget, scoop, choco (Windows).\n'
      '    install/remove/upgrade ask first unless -y, and use sudo on Linux.\n'
      '    upgrade with no package upgrades everything.\n'
      '    --manager M  use M instead of the detected one';

  @override
  Future<void> execute(LocalCommandContext c, List<String> args) async {
    final o = parseCommandOptions(
      args,
      flags: const {'-y': 'yes', '--yes': 'yes'},
      options: const {'--manager': 'manager', '-m': 'manager'},
    );
    if (o.positionals.isEmpty) {
      throw const CommandUsageException('name an operation');
    }
    final opName = o.positionals.first;
    final packages = o.positionals.sublist(1);
    final which = opName == 'which' || opName == 'manager';
    final op = which ? null : _parseOp(opName);
    for (final p in packages) {
      // A leading dash would reach the manager as an option.
      if (p.startsWith('-')) {
        throw CommandUsageException('not a package name: $p');
      }
    }
    if (op != null &&
        packages.isEmpty &&
        (op == PkgOp.install ||
            op == PkgOp.remove ||
            op == PkgOp.search ||
            op == PkgOp.info)) {
      throw CommandUsageException('${op.name} needs a package');
    }

    final os = nodeOs(c);
    final found = await _resolveManager(c, os, o.value('manager'));
    if (which || op == null) {
      c.writeLine('${found.manager.name} (${found.path})');
      return;
    }

    final manager = found.manager;
    final readOnlyApt = manager.name == 'apt' && !op.mutates
        ? _aptReadOnly(op, packages.map(os.quote).toList())
        : null;
    if (readOnlyApt != null) {
      await _runReadOnly(c, readOnlyApt);
      return;
    }
    if (!op.mutates) {
      await _runReadOnly(
        c,
        manager.commandLine(op, packages, path: found.path, os: os),
      );
      return;
    }

    final viaSession = c.runInSession != null && !os.isWindows;
    final sudo = manager.needsRoot && !found.root
        ? (viaSession ? 'sudo' : 'sudo -n')
        : '';
    final line = manager.commandLine(
      op,
      packages,
      path: found.path,
      os: os,
      sudo: sudo,
    );
    if (!o.flag('yes')) {
      final readLine = c.readLine;
      if (readLine == null) {
        throw SystemCommandException(
          'cannot confirm here; repeat with -y to run: $line',
        );
      }
      final answer = (await readLine(
        'Run `$line` on ${c.node.displayName}? [y/N] ',
      )).trim().toLowerCase();
      if (answer != 'y' && answer != 'yes') {
        c.writeLine('Cancelled.');
        return;
      }
    }
    c.writeLine('→ $line');
    if (viaSession) {
      // In the live shell the output streams as it happens, and sudo can ask
      // for a password (or reuse one the user already gave).
      final r = await c.runInSession!(line);
      if (r.exitCode != null && r.exitCode != 0) {
        c.writeLine('pkg: ${op.name} failed (exit ${r.exitCode})');
      }
      return;
    }
    final r = await runScript(c, line);
    r.lines.forEach(c.writeLine);
    if (r.exitCode != 0) {
      final err = r.stderr.trim();
      if (err.isNotEmpty) err.split('\n').forEach(c.writeLine);
      if (sudo.isNotEmpty && err.contains('password')) {
        c.writeLine(
          'pkg: sudo needs a password; run `sudo -v` in the shell first, '
          'then retry',
        );
      } else {
        c.writeLine('pkg: ${op.name} failed (exit ${r.exitCode})');
      }
    }
  }

  PkgOp _parseOp(String s) => switch (s) {
    'install' || 'add' || 'i' => PkgOp.install,
    'remove' || 'uninstall' || 'rm' => PkgOp.remove,
    'upgrade' || 'update' || 'up' => PkgOp.upgrade,
    'search' || 's' => PkgOp.search,
    'list' || 'ls' => PkgOp.list,
    'info' || 'show' => PkgOp.info,
    _ => throw CommandUsageException('unknown operation $s'),
  };

  /// Runs a read-only operation's command [line] (search, list, info) as a
  /// one-off exec and prints its output — no confirmation and no `sudo`,
  /// since nothing changes. On a non-zero exit its stderr (or the code) is
  /// shown too, as several managers exit non-zero for "nothing found".
  Future<void> _runReadOnly(LocalCommandContext c, String line) async {
    final r = await runScript(c, line);
    r.lines.forEach(c.writeLine);
    if (r.exitCode != 0) {
      // Some managers exit non-zero for "no results"; show why either way.
      final err = r.stderr.trim();
      c.writeLine(err.isEmpty ? 'pkg: exit ${r.exitCode}' : 'pkg: $err');
    }
  }

  /// The manager to use on the node: [requested] when given, else the most
  /// preferred one installed. Cached per node in [_managersCache].
  Future<({PackageManager manager, String path, bool root})> _resolveManager(
    LocalCommandContext c,
    NodeOs os,
    String? requested,
  ) async {
    final key = '${c.node.id.value}|${requested ?? ''}';
    final cached = _managersCache[key];
    if (cached != null) return cached;

    final PackageManager? wanted = requested == null
        ? null
        : PackageManager.byName(requested);
    if (requested != null && wanted == null) {
      throw CommandUsageException(
        'unknown manager $requested '
        '(${PackageManager.all.map((m) => m.name).join(', ')})',
      );
    }
    final candidates = wanted == null
        ? PackageManager.candidatesFor(os)
        : [wanted];
    final r = await runScript(c, pkgProbeScript(os, candidates));
    final paths = <String, String>{};
    var root = false;
    for (final line in r.lines) {
      final i = line.indexOf('=');
      if (i <= 0) continue;
      final k = line.substring(0, i).trim();
      final v = line.substring(i + 1).trim();
      if (k == 'uid') {
        root = v == '0';
      } else if (v.isNotEmpty) {
        paths[k] = v;
      }
    }
    for (final m in candidates) {
      final path = paths[m.name];
      if (path != null) {
        return _managersCache[key] = (manager: m, path: path, root: root);
      }
    }
    throw SystemCommandException(
      wanted != null
          ? '${wanted.name} is not installed on the node'
          : 'no package manager found on the node (looked for '
                '${candidates.map((m) => m.executable).join(', ')})',
    );
  }
}
