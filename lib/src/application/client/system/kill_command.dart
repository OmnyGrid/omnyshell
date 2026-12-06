/// `:kill` — signal processes on the node by PID or by executable name.
library;

import '../local_command.dart';
import 'command_line.dart';
import 'process_list.dart';
import 'system_support.dart';

/// PIDs `:kill` never signals: 0 (the process group / Windows' idle process),
/// 1 (`init`/`launchd`) and 4 (Windows' `System`). Killing any of them takes
/// the node down rather than a misbehaving program.
const protectedPids = {0, 1, 4};

/// Normalizes a user-typed signal (`term`, `SIGKILL`, `9`) to the form `kill`
/// takes after its dash (`TERM`, `KILL`, `9`). Throws [CommandUsageException]
/// for anything that is not a signal name or number.
String normalizeSignal(String raw) {
  var s = raw.toUpperCase();
  if (s.startsWith('SIG')) s = s.substring(3);
  if (!RegExp(r'^([A-Z][A-Z0-9]*|\d{1,2})$').hasMatch(s)) {
    throw CommandUsageException('not a signal: $raw');
  }
  return s;
}

/// The POSIX script sending [signal] to each of [pids], printing one
/// `ok<TAB>pid` or `fail<TAB>pid<TAB>reason` line per PID.
String posixKillScript(List<int> pids, String signal) =>
    'for p in ${pids.join(' ')}; do '
    'if e=\$(kill -$signal "\$p" 2>&1); then printf \'ok\\t%s\\n\' "\$p"; '
    "else printf 'fail\\t%s\\t%s\\n' \"\$p\" \"\$e\"; fi; done";

/// The PowerShell script stopping each of [pids], with the same output as
/// [posixKillScript]. `Stop-Process` always terminates outright (Windows has
/// no polite signal to send a console-less process), so there is no signal.
String windowsKillScript(List<int> pids) =>
    'foreach(\$p in @(${pids.join(',')})){try{Stop-Process -Id \$p -Force '
    r"-ErrorAction Stop;[Console]::Out.WriteLine('ok'+[char]9+$p)}"
    r"catch{[Console]::Out.WriteLine('fail'+[char]9+$p+[char]9+"
    r"($_.Exception.Message -replace '[\r\n]+',' '))}}";

/// `:kill <pid|name>… [options]` — see [usage].
class KillCommand extends SystemCommand {
  @override
  String get name => 'kill';

  @override
  String get description => 'Stop processes on the node by PID or name';

  @override
  String get usageLine =>
      ':kill <pid|name>... [--force | -9 | --signal NAME] [-y]';

  @override
  String? get usage =>
      '$usageLine\n'
      '    Numbers are PIDs, signalled at once. Names match executables\n'
      '    exactly (case-insensitive, .exe optional); the matches are listed\n'
      '    and confirmed first unless -y.\n'
      '    --force, -9   SIGKILL instead of SIGTERM\n'
      '    --signal SIG  any other signal (POSIX nodes)';

  @override
  Future<void> execute(LocalCommandContext c, List<String> args) async {
    final o = parseCommandOptions(
      args,
      flags: const {
        '--force': 'force',
        '-9': 'force',
        '-y': 'yes',
        '--yes': 'yes',
      },
      options: const {'--signal': 'signal', '-s': 'signal'},
    );
    if (o.positionals.isEmpty) {
      throw const CommandUsageException('name a PID or a process name');
    }
    final os = nodeOs(c);
    final signalArg = o.value('signal');
    if (signalArg != null && o.flag('force')) {
      throw const CommandUsageException('--force and --signal conflict');
    }
    var signal = o.flag('force') ? 'KILL' : 'TERM';
    if (signalArg != null) signal = normalizeSignal(signalArg);
    if (os.isWindows && !const {'TERM', 'KILL', '9', '15'}.contains(signal)) {
      throw const SystemCommandException(
        'Windows nodes take no signals; processes are stopped outright',
      );
    }

    final pids = <int>{};
    final names = <String>[];
    for (final a in o.positionals) {
      final n = int.tryParse(a);
      if (n != null) {
        // `kill` takes 0 and negative numbers as process *groups* (`-1`:
        // every process the user may signal — the node included), never a
        // single process: refuse them outright.
        if (n <= 0) {
          throw CommandUsageException('not a process ID: $a');
        }
        pids.add(n);
      } else {
        names.add(a);
      }
    }
    final refused = pids.intersection(protectedPids);
    if (refused.isNotEmpty) {
      throw SystemCommandException(
        'refusing to stop PID ${refused.join(', ')} (a system process)',
      );
    }

    if (names.isNotEmpty) {
      final listing = await listProcesses(this, c, withUsers: false);
      final matches = [
        for (final p in listing.processes)
          if (!protectedPids.contains(p.pid) &&
              names.any((n) => processNamed(p, n)))
            p,
      ];
      if (matches.isEmpty) {
        throw SystemCommandException('no process named ${names.join(', ')}');
      }
      c.writeLine('Matching processes:');
      for (final p in matches) {
        c.writeLine('  ${'${p.pid}'.padLeft(7)}  ${p.command}');
      }
      if (!o.flag('yes')) {
        final readLine = c.readLine;
        if (readLine == null) {
          throw const SystemCommandException(
            'cannot confirm here; repeat with -y to stop them',
          );
        }
        final answer = (await readLine(
          'Stop ${matches.length} process${matches.length == 1 ? '' : 'es'}? [y/N] ',
        )).trim().toLowerCase();
        if (answer != 'y' && answer != 'yes') {
          c.writeLine('Cancelled.');
          return;
        }
      }
      pids.addAll(matches.map((p) => p.pid));
    }

    final sorted = pids.toList()..sort();
    final r = await runScript(
      c,
      os.isWindows
          ? windowsKillScript(sorted)
          : posixKillScript(sorted, signal),
    );
    var reported = 0;
    for (final line in r.lines) {
      final f = line.split('\t');
      if (f.length >= 2 && f[0] == 'ok') {
        c.writeLine('Stopped ${f[1]}${os.isWindows ? '' : ' (SIG$signal)'}');
        reported++;
      } else if (f.length >= 2 && f[0] == 'fail') {
        final why = f.length > 2 ? f.sublist(2).join(' ').trim() : '';
        c.writeLine('Could not stop ${f[1]}${why.isEmpty ? '' : ': $why'}');
        reported++;
      }
    }
    if (reported == 0) c.writeLine('kill: ${r.failure}');
  }
}
