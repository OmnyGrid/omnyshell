/// `:ps` — list the node's processes, filtered and sorted client-side.
library;

import '../local_command.dart';
import 'command_line.dart';
import 'process_list.dart';
import 'system_support.dart';

/// Renders [processes] as a table fitted to [width] columns: the command
/// column takes what is left, truncated with `…` unless [full].
List<String> renderProcessTable(
  List<ProcessEntry> processes, {
  required int width,
  bool full = false,
}) {
  String num(double? v) => v == null ? '-' : v.toStringAsFixed(1);
  String rss(int? kb) {
    if (kb == null) return '-';
    if (kb >= 1024 * 1024) return '${(kb / 1024 / 1024).toStringAsFixed(1)}G';
    if (kb >= 1024) return '${(kb / 1024).toStringAsFixed(0)}M';
    return '${kb}K';
  }

  final userWidth = processes
      .map((p) => p.user.length)
      .fold<int>(4, (a, b) => b > a ? b : a)
      .clamp(4, 24);
  String row(
    String pid,
    String ppid,
    String user,
    String cpu,
    String mem,
    String rssText,
    String cmd,
  ) {
    final u = user.length > userWidth
        ? '${user.substring(0, userWidth - 1)}…'
        : user.padRight(userWidth);
    final head =
        '${pid.padLeft(7)} ${ppid.padLeft(7)} $u ${cpu.padLeft(5)} '
        '${mem.padLeft(5)} ${rssText.padLeft(6)} ';
    final room = width - head.length;
    final c = full || cmd.length <= room || room < 8
        ? cmd
        : '${cmd.substring(0, room - 1)}…';
    return '$head$c';
  }

  return [
    row('PID', 'PPID', 'USER', '%CPU', '%MEM', 'RSS', 'COMMAND'),
    for (final p in processes)
      row(
        '${p.pid}',
        p.ppid == null ? '-' : '${p.ppid}',
        p.user.isEmpty ? '-' : p.user,
        num(p.cpu),
        num(p.mem),
        rss(p.rssKb),
        p.command,
      ),
  ];
}

/// `:ps [filter] [options]` — see [usage].
class PsCommand extends SystemCommand {
  /// Rows shown when `-n` is not given.
  static const defaultCount = 30;

  @override
  String get name => 'ps';

  @override
  String get description => 'List processes on the node (filter, user, sort)';

  @override
  String get usageLine =>
      ':ps [filter] [-u user | --mine] [--pid n] [--sort cpu|mem|pid|name] '
      '[-n count] [--full]';

  @override
  String? get usage =>
      '$usageLine\n'
      '    filter matches the name or command line (case-insensitive);\n'
      '    write /regex/ for a regular expression.\n'
      '    -u user   only this user\'s   --mine   only yours\n'
      '    --pid n   this process and its children\n'
      '    --sort    cpu (default; mem on Windows), mem, pid or name\n'
      '    -n count  rows shown ($defaultCount; 0 = all)   --full  untruncated';

  @override
  Future<void> execute(LocalCommandContext c, List<String> args) async {
    final o = parseCommandOptions(
      args,
      flags: const {'--mine': 'mine', '--full': 'full', '-f': 'full'},
      options: const {
        '-u': 'user',
        '--user': 'user',
        '--pid': 'pid',
        '-p': 'pid',
        '--sort': 'sort',
        '-s': 'sort',
        '-n': 'count',
        '--count': 'count',
      },
    );
    if (o.positionals.length > 1) {
      throw const CommandUsageException(
        'one filter at most (quote it if it has spaces)',
      );
    }
    final filter = o.positionals.isEmpty ? null : o.positionals.single;
    if (filter != null && filter.startsWith('/') && filter.endsWith('/')) {
      try {
        RegExp(filter.substring(1, filter.length - 1));
      } on FormatException catch (e) {
        throw CommandUsageException('bad regular expression: ${e.message}');
      }
    }
    final os = nodeOs(c);
    final sort = o.value('sort') ?? (os.isWindows ? 'mem' : 'cpu');
    if (!const {'cpu', 'mem', 'pid', 'name'}.contains(sort)) {
      throw const CommandUsageException('--sort must be cpu, mem, pid or name');
    }
    final pidText = o.value('pid');
    final pid = pidText == null ? null : int.tryParse(pidText);
    if (pidText != null && pid == null) {
      throw const CommandUsageException('--pid must be a number');
    }
    final count = o.intValue('count', defaultCount);
    final wantUser = o.value('user');
    final mine = o.flag('mine');

    final listing = await listProcesses(
      this,
      c,
      withUsers: wantUser != null || mine,
    );
    var rows = listing.processes;
    if (pid != null) {
      // The process and its descendants, so `:ps --pid <shell>` shows what
      // that shell is running.
      final keep = <int>{pid};
      var grew = true;
      while (grew) {
        grew = false;
        for (final p in rows) {
          if (p.ppid != null && keep.contains(p.ppid) && keep.add(p.pid)) {
            grew = true;
          }
        }
      }
      rows = rows.where((p) => keep.contains(p.pid)).toList();
    }
    final user = mine ? listing.currentUser : wantUser;
    if (user != null) {
      rows = rows.where((p) => userMatches(p.user, user)).toList();
    }
    if (filter != null) {
      rows = rows.where((p) => processMatches(p, filter)).toList();
    }
    rows.sort(switch (sort) {
      'mem' => (a, b) => (b.rssKb ?? 0).compareTo(a.rssKb ?? 0),
      'pid' => (a, b) => a.pid.compareTo(b.pid),
      'name' => (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      _ => (a, b) => (b.cpu ?? 0).compareTo(a.cpu ?? 0),
    });
    if (rows.isEmpty) {
      c.writeLine('No matching processes.');
      return;
    }
    final shown = count > 0 && rows.length > count
        ? rows.sublist(0, count)
        : rows;
    final width = c.terminalWidth?.call() ?? 120;
    renderProcessTable(
      shown,
      width: width,
      full: o.flag('full'),
    ).forEach(c.writeLine);
    c.writeLine(
      '${shown.length} of ${rows.length} matching '
      '(${listing.processes.length} total), sorted by $sort',
    );
  }
}
