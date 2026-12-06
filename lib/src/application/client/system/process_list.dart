/// Listing a node's processes for `:ps` and `:kill`: the per-OS scripts, the
/// parsers for their output, and filtering. Pure and browser-safe.
library;

import '../local_command.dart';
import 'system_support.dart';

/// One process on the node.
class ProcessEntry {
  /// The process id.
  final int pid;

  /// The parent's id, when known.
  final int? ppid;

  /// The owning user (`DOMAIN\user` on Windows); empty when unknown.
  final String user;

  /// Recent CPU use in percent; `null` where the OS reports none (Windows).
  final double? cpu;

  /// Memory use as a percentage of the machine's; `null` when unknown.
  final double? mem;

  /// Resident memory in KiB; `null` when unknown.
  final int? rssKb;

  /// The executable's name, without directories.
  final String name;

  /// The full command line (falls back to [name]).
  final String command;

  /// Creates a process entry.
  const ProcessEntry({
    required this.pid,
    required this.name,
    required this.command,
    this.ppid,
    this.user = '',
    this.cpu,
    this.mem,
    this.rssKb,
  });
}

/// A process listing: the processes, plus who and what produced it.
class ProcessListing {
  /// Every process the node reported, except the listing's own shell.
  final List<ProcessEntry> processes;

  /// The user the listing ran as — the user `--mine` means.
  final String currentUser;

  /// Creates a listing.
  const ProcessListing(this.processes, this.currentUser);
}

/// The marker opening each section of a listing script's output.
const _section = '@@';

/// The length Linux truncates a process's `comm` to (TASK_COMM_LEN - 1).
const _linuxCommMax = 15;

/// The POSIX listing script for [os].
///
/// It prints a header (`@@`, the user, the script's own PID), then `pid comm`
/// lines, then `@@`, then `pid ppid user cpu mem rss args` lines. `comm` and
/// `args` both may hold spaces, so each gets its own `ps` run with the PID
/// first, joined by PID when parsing. Linux needs `user:64` because its `ps`
/// otherwise shows a long user name as a uid.
///
/// `-A` (every process) is the one spelling both userlands agree on: to
/// procps, `-axo` means `-a`, which lists only processes with a terminal —
/// leaving out every daemon and anything a node started.
String posixPsScript(NodeOs os) {
  final user = os == NodeOs.linux ? 'user:64' : 'user';
  return "printf '$_section\\t%s\\t%s\\n' \"\$(id -un)\" \"\$\$\"; "
      'ps -Ao pid=,comm=; '
      "echo '$_section'; "
      'ps -Ao pid=,ppid=,$user=,%cpu=,%mem=,rss=,args=';
}

/// The PowerShell listing script. Prints the same header, then one TSV line
/// per process: `pid ppid user cpu mem rssKb name command` (cpu and mem
/// empty: Windows has no cheap per-process percentage).
///
/// Owners come from `Win32_Process.GetOwner`, which costs a call per process,
/// so they are looked up only when [withUsers] (a user filter needs them).
String windowsPsScript({required bool withUsers}) {
  final owners = withUsers
      ? r'foreach($x in $ps){try{$o=Invoke-CimMethod -InputObject $x '
            r'-MethodName GetOwner -ErrorAction Stop;if($o.User){'
            r'$own[$x.ProcessId]=if($o.Domain){$o.Domain+'
            r"'\'"
            r'+$o.User}else{$o.User}}}catch{}};'
      : '';
  return r'$t=[char]9;$ps=@(Get-CimInstance Win32_Process);$own=@{};'
      '$owners'
      "[Console]::Out.WriteLine('$_section'+\$t+\$env:USERDOMAIN+'\\'+"
      r'$env:USERNAME+$t+$PID);'
      r'foreach($x in $ps){$c=if($x.CommandLine){$x.CommandLine}else{$x.Name};'
      r"$c=$c -replace '[\t\r\n]',' ';"
      r'[Console]::Out.WriteLine([string]$x.ProcessId+$t+'
      r'[string]$x.ParentProcessId+$t+$own[$x.ProcessId]+$t+$t+$t+'
      r'[string][int64]($x.WorkingSetSize/1024)+$t+$x.Name+$t+$c)}';
}

/// Parses [posixPsScript]'s output. The listing's own processes (the script's
/// shell and the `ps` it runs) are left out.
ProcessListing parsePosixPs(String stdout) {
  final lines = stdout.replaceAll('\r', '').split('\n');
  var user = '';
  int? self;
  final names = <int, String>{};
  final out = <ProcessEntry>[];
  var section = 0;
  for (final line in lines) {
    if (line.startsWith(_section)) {
      if (section == 0) {
        final f = line.split('\t');
        user = f.length > 1 ? f[1] : '';
        self = f.length > 2 ? int.tryParse(f[2]) : null;
      }
      section++;
      continue;
    }
    final t = line.trim();
    if (t.isEmpty) continue;
    if (section == 1) {
      final m = RegExp(r'^(\d+)\s+(.*)$').firstMatch(t);
      if (m != null) names[int.parse(m.group(1)!)] = m.group(2)!;
    } else if (section == 2) {
      final m = RegExp(
        r'^(\d+)\s+(\d+)\s+(\S+)\s+([\d.,]+)\s+([\d.,]+)\s+(\d+)\s*(.*)$',
      ).firstMatch(t);
      if (m == null) continue;
      final pid = int.parse(m.group(1)!);
      final ppid = int.parse(m.group(2)!);
      if (pid == self || ppid == self) continue;
      final args = m.group(7)!;
      var comm = names[pid] ?? (args.isEmpty ? '?' : args.split(' ').first);
      // Linux cuts `comm` to 15 characters (TASK_COMM_LEN), so a long
      // executable name could never match `:kill <name>`: take the full one
      // from the command line when it extends the cut name.
      if (comm.length == _linuxCommMax && args.isNotEmpty) {
        final full = _basename(args.split(' ').first);
        if (full.length > comm.length && full.startsWith(comm)) comm = full;
      }
      out.add(
        ProcessEntry(
          pid: pid,
          ppid: ppid,
          user: m.group(3)!,
          cpu: _number(m.group(4)!),
          mem: _number(m.group(5)!),
          rssKb: int.tryParse(m.group(6)!),
          name: _basename(comm),
          command: args.isEmpty ? comm : args,
        ),
      );
    }
  }
  return ProcessListing(out, user);
}

/// Parses [windowsPsScript]'s output, leaving out the listing's own process.
ProcessListing parseWindowsPs(String stdout) {
  var user = '';
  int? self;
  final out = <ProcessEntry>[];
  for (final raw in stdout.split('\n')) {
    final line = raw.replaceAll('\r', '');
    if (line.trim().isEmpty) continue;
    final f = line.split('\t');
    if (f.first == _section) {
      user = f.length > 1 ? f[1] : '';
      self = f.length > 2 ? int.tryParse(f[2]) : null;
      continue;
    }
    if (f.length < 8) continue;
    final pid = int.tryParse(f[0]);
    if (pid == null || pid == self) continue;
    out.add(
      ProcessEntry(
        pid: pid,
        ppid: int.tryParse(f[1]),
        user: f[2],
        cpu: f[3].isEmpty ? null : _number(f[3]),
        mem: f[4].isEmpty ? null : _number(f[4]),
        rssKb: int.tryParse(f[5]),
        name: f[6],
        // A command line may itself hold tabs only if the script failed to
        // replace them; rejoin defensively.
        command: f.sublist(7).join(' '),
      ),
    );
  }
  return ProcessListing(out, user);
}

/// Parses a `ps` percentage, which some locales write with a decimal comma.
double? _number(String s) => double.tryParse(s.replaceAll(',', '.'));

/// The last segment of [path] on either separator (macOS `comm` is a full
/// path; Linux `comm` is already bare).
String _basename(String path) {
  final i = path.lastIndexOf(RegExp(r'[\\/]'));
  return i < 0 ? path : path.substring(i + 1);
}

/// Whether [p] matches a user-typed process [pattern]: a case-insensitive
/// substring of the name or command line, or — written `/re/` — a regular
/// expression over the same text.
bool processMatches(ProcessEntry p, String pattern) {
  if (pattern.length > 2 && pattern.startsWith('/') && pattern.endsWith('/')) {
    final re = RegExp(
      pattern.substring(1, pattern.length - 1),
      caseSensitive: false,
    );
    return re.hasMatch(p.name) || re.hasMatch(p.command);
  }
  final needle = pattern.toLowerCase();
  return p.name.toLowerCase().contains(needle) ||
      p.command.toLowerCase().contains(needle);
}

/// Whether process user [owner] is [user]: case-insensitive, and on Windows a
/// bare name matches any domain (`me` matches `PC\me`).
bool userMatches(String owner, String user) {
  final a = owner.toLowerCase();
  final b = user.toLowerCase();
  if (a == b) return true;
  String bare(String s) => s.contains(r'\') ? s.split(r'\').last : s;
  return bare(a) == bare(b) && (!a.contains(r'\') || !b.contains(r'\'));
}

/// Whether [p]'s executable is called [name] — exactly, ignoring case and a
/// Windows `.exe` suffix on either side. The match `:kill <name>` uses.
bool processNamed(ProcessEntry p, String name) {
  String norm(String s) {
    final l = s.toLowerCase();
    return l.endsWith('.exe') ? l.substring(0, l.length - 4) : l;
  }

  return norm(p.name) == norm(name);
}

/// Lists the node's processes (see [posixPsScript]/[windowsPsScript]).
/// [withUsers] matters only on Windows, where owners cost extra.
Future<ProcessListing> listProcesses(
  SystemCommand command,
  LocalCommandContext context, {
  bool withUsers = true,
}) async {
  final os = command.nodeOs(context);
  final script = os.isWindows
      ? windowsPsScript(withUsers: withUsers)
      : posixPsScript(os);
  final r = await command.runScriptChecked(context, script);
  return os.isWindows ? parseWindowsPs(r.stdout) : parsePosixPs(r.stdout);
}
