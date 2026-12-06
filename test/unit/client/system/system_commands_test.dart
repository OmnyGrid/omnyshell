import 'dart:convert';
import 'dart:typed_data';

import 'package:omnyshell/omnyshell_client.dart';
import 'package:omnyshell/src/application/client/system/command_line.dart';
import 'package:omnyshell/src/application/client/system/env_command.dart';
import 'package:omnyshell/src/application/client/system/env_scope.dart';
import 'package:omnyshell/src/application/client/system/find_command.dart';
import 'package:omnyshell/src/application/client/system/ips_command.dart';
import 'package:omnyshell/src/application/client/system/kill_command.dart';
import 'package:omnyshell/src/application/client/system/path_command.dart';
import 'package:omnyshell/src/application/client/system/process_list.dart';
import 'package:omnyshell/src/application/client/system/ps_command.dart';
import 'package:omnyshell/src/application/client/system/rc_block.dart';
import 'package:omnyshell/src/application/client/system/system_support.dart';
import 'package:test/test.dart';

/// A scripted node: each exec is recorded and answered by the first
/// [replies] entry whose key the script contains (else empty success).
class _Node {
  _Node({this.os = 'linux', Map<String, ExecResult>? replies})
    : replies = replies ?? {};

  final String os;
  final Map<String, ExecResult> replies;
  final scripts = <String>[];
  final families = <ShellFamily?>[];

  Future<ExecResult> exec(
    String command, {
    ShellFamily? shellFamily,
    String? cwd,
  }) async {
    scripts.add(command);
    families.add(shellFamily);
    for (final e in replies.entries) {
      if (command.contains(e.key)) return e.value;
    }
    return _ok('');
  }
}

ExecResult _ok(String stdout, {int exitCode = 0, String stderr = ''}) =>
    ExecResult(
      exitCode: exitCode,
      stdout: Uint8List.fromList(utf8.encode(stdout)),
      stderr: Uint8List.fromList(utf8.encode(stderr)),
    );

Future<List<String>> _run(
  String line,
  _Node node, {
  List<String>? session,
  Future<SessionCommandResult> Function(String)? runInSession,
  Future<String> Function(String prompt)? readLine,
  ShellFamily family = ShellFamily.posix,
}) async {
  final out = <String>[];
  final context = LocalCommandContext(
    node: NodeDescriptor(
      id: NodeId('n1'),
      displayName: 'n1',
      platform: PlatformInfo(
        os: node.os,
        arch: 'x64',
        agentVersion: '1',
        hostname: 'h',
      ),
      online: true,
    ),
    startedAt: DateTime.now(),
    writeLine: out.add,
    shellFamily: family,
    readLine: readLine,
    nodeExec: node.exec,
    runInSession: runInSession,
    captureInSession: session == null
        ? null
        : (command) async {
            session.add(command);
            return const SessionCommandResult(exitCode: 0, output: '');
          },
  );
  await LocalCommandRegistry.withDefaults().handle(line, context);
  return out;
}

void main() {
  group('splitCommandLine', () {
    test('splits on whitespace and honors both quote styles', () {
      expect(splitCommandLine(' a  "b c" \'d e\' '), ['a', 'b c', 'd e']);
    });
    test('joins touching parts and keeps empty quotes', () {
      expect(splitCommandLine('--name="a b" ""'), ['--name=a b', '']);
    });
    test('keeps backslashes outside quotes (Windows paths)', () {
      expect(splitCommandLine(r'C:\Users\me "x\"y"'), [r'C:\Users\me', 'x"y']);
    });
    test('runs an unterminated quote to the end', () {
      expect(splitCommandLine("a 'b c"), ['a', 'b c']);
    });
  });

  group('parseCommandOptions', () {
    test('reads flags, options in both forms, and positionals', () {
      final o = parseCommandOptions(
        ['x', '-y', '--depth=2', '-n', '5', '--', '-z'],
        flags: const {'-y': 'yes'},
        options: const {'--depth': 'depth', '-n': 'count'},
      );
      expect(o.positionals, ['x', '-z']);
      expect(o.flag('yes'), isTrue);
      expect(o.intValue('depth', 0), 2);
      expect(o.intValue('count', 0), 5);
    });
    test('rejects unknown options and missing values', () {
      expect(
        () => parseCommandOptions(['--nope']),
        throwsA(isA<CommandUsageException>()),
      );
      expect(
        () => parseCommandOptions(['-n'], options: const {'-n': 'n'}),
        throwsA(isA<CommandUsageException>()),
      );
    });
  });

  group('registry', () {
    test(':help lists the system commands', () async {
      final out = await _run(':help', _Node());
      for (final c in ['find', 'path', 'env', 'pkg', 'ps', 'kill', 'ips']) {
        expect(out.any((l) => l.startsWith('  :$c ')), isTrue, reason: c);
      }
    });
    test('completes command names after a colon', () {
      final r = LocalCommandRegistry.withDefaults();
      expect(r.completeCommandName(':pk'), [':pkg']);
      expect(r.completeCommandName(':p'), containsAll([':path', ':ps']));
      expect(r.completeCommandName('p'), isEmpty);
    });
    test('free-text commands keep apostrophes (no quote splitting)', () async {
      final r = LocalCommandRegistry()..register(_Echo());
      final out = <String>[];
      await r.handle(
        ":echo what's up",
        LocalCommandContext(
          node: NodeDescriptor(
            id: NodeId('n'),
            displayName: 'n',
            platform: PlatformInfo(
              os: 'linux',
              arch: 'x64',
              agentVersion: '1',
              hostname: 'h',
            ),
            online: true,
          ),
          startedAt: DateTime.now(),
          writeLine: out.add,
        ),
      );
      expect(out, ["what's|up"]);
    });
  });

  group(':find scripts', () {
    test('POSIX: cd, prune dot-dirs, OR the extensions, stop at the cap', () {
      final s = posixFindScript(
        const FindQuery(dir: '/srv', extensions: ['dart', 'yaml'], limit: 10),
      );
      expect(
        s,
        startsWith(
          "cd '/srv' || exit 1; "
          r"""sh -c 'echo $$; exec find "$@"' sh . -mindepth 1""",
        ),
      );
      expect(s, contains(r"\( -name '.?*' -prune \) -o"));
      expect(s, contains(r"\( -name '*.dart' -o -name '*.yaml' \)"));
      // The reader kills find itself: an inherited ignored SIGPIPE would
      // keep it walking after `head` left.
      expect(s, contains("| awk -v n=11 'NR==1{p=\$0;next}"));
      expect(s, contains('system("kill " p'));
    });
    test('POSIX: unlimited runs find directly; ~ is expanded', () {
      final s = posixFindScript(const FindQuery(dir: '~/src', limit: 0));
      expect(s, startsWith("cd \"\$HOME\"'/src' || exit 1; find . "));
      expect(s, isNot(contains('awk')));
    });
    test('Windows: ~ is expanded', () {
      expect(
        windowsFindScript(const FindQuery(dir: '~/src')),
        contains(r"-LiteralPath ($HOME+'/src')"),
      );
    });
    test('POSIX: a hidden start directory is not pruned', () {
      final s = posixFindScript(const FindQuery(dir: '/home/me/.config'));
      expect(s, isNot(contains('-prune')));
    });
    test('POSIX: -i uses -iname and -ipath', () {
      final s = posixFindScript(
        const FindQuery(
          dir: '.',
          name: '*A*',
          pathContains: 'x',
          ignoreCase: true,
        ),
      );
      expect(s, contains("-iname '*A*'"));
      expect(s, contains("-ipath '*x*'"));
    });
    test('Windows: Get-ChildItem with depth, type and filters', () {
      final s = windowsFindScript(
        const FindQuery(
          dir: r'C:\src',
          name: '*.cs',
          type: 'f',
          depth: 2,
          limit: 5,
        ),
      );
      expect(s, contains(r"Resolve-Path -LiteralPath 'C:\src'"));
      expect(s, contains('-Recurse -Force -File -Depth 1'));
      expect(s, contains(r"$_.Name -like '*.cs'"));
      expect(s, endsWith('Select-Object -First 6'));
    });
    test(':find runs in the OS language from the cwd', () async {
      final node = _Node(
        os: 'windows',
        replies: {'Get-ChildItem': _ok('a.cs\r\n')},
      );
      expect(await _run(':find .cs', node), ['a.cs']);
      expect(node.families.single, ShellFamily.powershell);
    });
  });

  group('process listing', () {
    const mac =
        '@@\tme\t900\n'
        '  101 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n'
        '  202 /usr/sbin/sshd\n'
        '  901 ps\n'
        '@@\n'
        '  101     1 me        12.5  3.0 204800 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome --type=gpu\n'
        '  202     1 root       0,0  0.1   4096 /usr/sbin/sshd -D\n'
        '  901   900 me         0.0  0.0   1024 ps -axo pid=\n';

    test('parsePosixPs joins comm and args, dropping its own processes', () {
      final l = parsePosixPs(mac);
      expect(l.currentUser, 'me');
      expect(l.processes.map((p) => p.pid), [101, 202]);
      final chrome = l.processes.first;
      expect(chrome.name, 'Google Chrome');
      expect(chrome.command, endsWith('--type=gpu'));
      expect(chrome.cpu, 12.5);
      expect(chrome.rssKb, 204800);
      expect(l.processes[1].cpu, 0.0); // decimal comma
    });

    test('parseWindowsPs reads TSV lines', () {
      final l = parseWindowsPs(
        '@@\tPC\\me\t50\r\n'
        '4\t0\t\t\t\t100\tSystem\tSystem\r\n'
        '50\t1\t\t\t\t10\tpowershell.exe\tpwsh -c x\r\n'
        '77\t4\tPC\\me\t\t\t2048\tcode.exe\t"C:\\Code.exe" --x\r\n',
      );
      expect(l.currentUser, r'PC\me');
      expect(l.processes.map((p) => p.pid), [4, 77]);
      expect(l.processes.last.user, r'PC\me');
      expect(l.processes.last.cpu, isNull);
    });

    test('matching: substring, regex, users and exact names', () {
      const p = ProcessEntry(
        pid: 1,
        name: 'node.exe',
        command: 'node app.js',
        user: r'PC\me',
      );
      expect(processMatches(p, 'APP'), isTrue);
      expect(processMatches(p, '/^node/'), isTrue);
      expect(processMatches(p, 'python'), isFalse);
      expect(userMatches(p.user, 'me'), isTrue);
      expect(userMatches(p.user, r'OTHER\me'), isFalse);
      expect(processNamed(p, 'NODE'), isTrue);
      expect(processNamed(p, 'nod'), isFalse);
    });

    test('renderProcessTable truncates the command to the width', () {
      final rows = renderProcessTable(const [
        ProcessEntry(
          pid: 7,
          name: 'x',
          command: 'x --a-very-long-argument-list',
        ),
      ], width: 60);
      expect(rows[1].length, 60);
      expect(rows[1], endsWith('…'));
    });

    test(
      'scripts: Linux widens user; Windows looks owners up only if asked',
      () {
        expect(posixPsScript(NodeOs.linux), contains('user:64='));
        expect(posixPsScript(NodeOs.macos), isNot(contains('user:64')));
        // Every process: `-axo` means "only those with a tty" to procps.
        expect(posixPsScript(NodeOs.linux), contains('ps -Ao pid=,comm='));
        expect(windowsLocalIpsScript, startsWith("'@@tsv';"));
        expect(windowsPsScript(withUsers: false), isNot(contains('GetOwner')));
        expect(windowsPsScript(withUsers: true), contains('GetOwner'));
      },
    );

    test(':ps filters, sorts by CPU and reports counts', () async {
      final node = _Node(os: 'macos', replies: {'ps -Ao': _ok(mac)});
      final out = await _run(':ps', node);
      expect(out[1], contains('Google'));
      expect(out.last, '2 of 2 matching (2 total), sorted by cpu');
      final mine = await _run(':ps --mine', node);
      expect(mine.last, startsWith('1 of 1'));
    });
  });

  group(':kill', () {
    test('normalizeSignal accepts names and numbers', () {
      expect(normalizeSignal('sighup'), 'HUP');
      expect(normalizeSignal('9'), '9');
      expect(
        () => normalizeSignal('-x'),
        throwsA(isA<CommandUsageException>()),
      );
    });

    test('POSIX kills each PID with the signal and reports', () async {
      final node = _Node(
        replies: {'kill -HUP': _ok('ok\t5\nfail\t6\tNo such process\n')},
      );
      final out = await _run(':kill 5 6 --signal HUP', node);
      expect(node.scripts.single, startsWith('for p in 5 6; do'));
      expect(out, ['Stopped 5 (SIGHUP)', 'Could not stop 6: No such process']);
    });

    test('Windows uses Stop-Process and takes no signals', () async {
      final node = _Node(
        os: 'windows',
        replies: {'Stop-Process': _ok('ok\t9\r\n')},
      );
      expect(await _run(':kill 9', node), ['Stopped 9']);
      expect(node.families.single, ShellFamily.powershell);
      expect(
        (await _run(':kill 9 --signal HUP', node)).single,
        contains('take no signals'),
      );
    });

    test('refuses protected PIDs and unknown names', () async {
      expect((await _run(':kill 4', _Node())).single, contains('refusing'));
      final node = _Node(replies: {'ps -Ao': _ok('@@\tme\t1\n@@\n')});
      expect(
        (await _run(':kill ghost -y', node)).single,
        contains('no process named'),
      );
    });
  });

  group(':ips', () {
    test('parses `ip -o addr`', () {
      final a = parseLocalIps(
        '@@ip\n'
        '1: lo    inet 127.0.0.1/8 scope host lo\n'
        '2: eth0    inet 10.0.0.5/24 brd 10.0.0.255 scope global eth0\n'
        '2: eth0    inet6 fe80::1/64 scope link\n',
      );
      expect(a.map((x) => x.toString()), [
        'lo 127.0.0.1/8',
        'eth0 10.0.0.5/24',
        'eth0 fe80::1/64',
      ]);
      expect(a.map((x) => x.scope), ['loopback', 'private', 'link-local']);
    });

    test('parses macOS and old Linux ifconfig', () {
      final mac = parseLocalIps(
        '@@ifconfig\n'
        'en0: flags=8863<UP> mtu 1500\n'
        '\tinet6 fe80::c%en0 prefixlen 64 secured scopeid 0x4\n'
        '\tinet 192.168.1.20 netmask 0xffffff00 broadcast 192.168.1.255\n',
      );
      expect(mac.map((x) => x.toString()), [
        'en0 fe80::c/64',
        'en0 192.168.1.20/24',
      ]);
      final old = parseLocalIps(
        '@@ifconfig\n'
        'eth0      Link encap:Ethernet\n'
        '          inet addr:203.0.113.9  Bcast:x  Mask:255.255.0.0\n',
      );
      expect(old.single.toString(), 'eth0 203.0.113.9/16');
      expect(old.single.scope, 'global');
    });

    test('parses the Windows TSV', () {
      final a = parseLocalIps('@@tsv\r\nWi-Fi\tIPv4\t192.168.0.2\t24\r\n');
      expect(a.single.toString(), 'Wi-Fi 192.168.0.2/24');
    });

    test('public lookup: curl then wget on POSIX, IRM on Windows', () {
      final p = publicIpScript(NodeOs.linux, v6: false);
      expect(p, contains("curl -4 -fsS --max-time 5 'https://api.ipify.org'"));
      expect(p, contains('wget -4'));
      final w = publicIpScript(NodeOs.windows, v6: true);
      expect(w, contains("'https://api6.ipify.org'"));
      expect(w, contains('Invoke-RestMethod'));
    });

    test(':ips shows the local list and the public address', () async {
      final node = _Node(
        replies: {
          'ip -o addr': _ok(
            '@@ip\n2: eth0 inet 10.1.2.3/8 scope global eth0\n',
          ),
          'curl': _ok('198.51.100.7\n'),
        },
      );
      final out = await _run(':ips', node);
      expect(out.first, 'Local addresses:');
      expect(out[1], contains('10.1.2.3/8'));
      expect(out.last, 'Public address (IPv4): 198.51.100.7');
    });
  });

  group('env', () {
    test('masks secret-looking names unless --show', () async {
      final node = _Node(
        replies: {'env': _ok('A=1\nGITHUB_TOKEN=abc\nKEYBOARD=us\n')},
      );
      final out = await _run(':env', node);
      expect(out, contains('GITHUB_TOKEN=•••••• (3 chars)'));
      expect(out, contains('KEYBOARD=us'));
      expect(out.last, '(1 value hidden; --show)');
      expect(
        await _run(':env list TOKEN --show', node),
        contains('GITHUB_TOKEN=abc'),
      );
    });

    test('parseEnvListing keeps multi-line values', () {
      expect(parseEnvListing('A=1\nB=x\ny\nProgramFiles(x86)=C:\\P\n'), {
        'A': '1',
        'B': 'x\ny',
        'ProgramFiles(x86)': r'C:\P',
      });
    });

    test('session syntax follows the live shell family', () {
      expect(
        sessionSetScript(ShellFamily.powershell, 'A', "it's"),
        r"$env:A='it''s'",
      );
      expect(sessionSetScript(ShellFamily.cmd, 'A', 'x'), 'set "A=x"');
      expect(sessionUnsetScript(ShellFamily.posix, 'A'), 'unset A');
    });

    test('NAME=value form and name validation', () async {
      final sent = <String>[];
      await _run(':env A=b', _Node(), session: sent);
      expect(sent, ["export A='b'"]);
      final out = await _run(':env set 1X y', _Node(), session: sent);
      expect(out.first, contains('not a variable name'));
    });

    test(
      '--permanent reads, edits and atomically rewrites the profile',
      () async {
        final node = _Node(
          replies: {
            // The read script (the write script holds no `cat`).
            '|| cat': _ok('/h/.omnyshell/profile.yaml\nenv:\n  A: "1"\n'),
          },
        );
        final out = await _run(':env set B 2 --permanent', node);
        expect(out, ['Set B in /h/.omnyshell/profile.yaml (new sessions)']);
        final write = node.scripts.last;
        expect(write, contains("printf '%s' 'env:\n  A: \"1\"\n  B: \"2\"\n'"));
        expect(write, contains('mv -f'));
      },
    );

    test('isSecretEnvName', () {
      expect(isSecretEnvName('AWS_SECRET_ACCESS_KEY'), isTrue);
      expect(isSecretEnvName('SSH_KEY'), isTrue);
      expect(isSecretEnvName('KEYBOARD'), isFalse);
      expect(isSecretEnvName('PWD'), isFalse);
    });
  });

  group(':path', () {
    test('entry edits dedupe and normalize', () {
      expect(addPathEntry(['/a', '/b/'], '/b', NodeOs.linux, front: true), [
        '/b',
        '/a',
      ]);
      expect(
        removePathEntry([r'C:\Tools\', r'C:\x'], r'c:\tools', NodeOs.windows),
        [r'C:\x'],
      );
      expect(normalizePathEntry('/', NodeOs.linux), '/');
    });

    test('session add rewrites PATH in the live shell', () async {
      final sent = <String>[];
      // The quiet runner returns the session environment for `env`.
      final out = <String>[];
      final context = LocalCommandContext(
        node: NodeDescriptor(
          id: NodeId('n'),
          displayName: 'n',
          platform: PlatformInfo(
            os: 'linux',
            arch: 'x64',
            agentVersion: '1',
            hostname: 'h',
          ),
          online: true,
        ),
        startedAt: DateTime.now(),
        writeLine: out.add,
        shellFamily: ShellFamily.posix,
        nodeExec: _Node().exec,
        captureInSession: (command) async {
          sent.add(command);
          return SessionCommandResult(
            exitCode: 0,
            output: command == 'env' ? 'PATH=/usr/bin:/opt/x\nHOME=/h\n' : '',
          );
        },
      );
      await LocalCommandRegistry.withDefaults().handle(
        ':path add ~/bin',
        context,
      );
      expect(sent.last, "export PATH='/h/bin:/usr/bin:/opt/x'");
      expect(out, ['Added /h/bin to PATH for this session.']);
    });

    test('list flags missing and duplicate entries', () async {
      final node = _Node(
        replies: {
          'env': _ok('PATH=/a:/nope:/a\n'),
          'for d in': _ok('1\n0\n1\n'),
        },
      );
      expect(await _run(':path', node), [
        'PATH (new sessions):',
        '   1  /a',
        '   2  /nope  [missing]',
        '   3  /a  [dup]',
      ]);
    });
  });

  group('review regressions', () {
    test(':kill refuses 0 and negative PIDs (process groups)', () async {
      final node = _Node();
      for (final line in [':kill -y -- -1', ':kill -- -123', ':kill 0']) {
        final out = await _run(line, node);
        expect(
          out.first,
          anyOf(contains('not a process ID'), contains('refusing')),
        );
      }
      expect(node.scripts, isEmpty);
    });

    test('a Linux comm cut at 15 chars takes the full name from args', () {
      final l = parsePosixPs(
        '@@\tme\t1\n'
        '  50 chrome_crashpad\n'
        '@@\n'
        '  50     2 me 0.0 0.0 100 /opt/chrome_crashpad_handler --x\n',
      );
      expect(l.processes.single.name, 'chrome_crashpad_handler');
      expect(processNamed(l.processes.single, 'chrome_crashpad_handler'), true);
    });

    test('MSYS paths convert both ways', () {
      expect(toMsysPath(r'C:\tools\bin'), '/c/tools/bin');
      expect(toMsysPath('D:'), '/d');
      expect(fromMsysPath('/c/Users/me'), r'C:\Users\me');
      expect(fromMsysPath('/c'), r'C:\');
      expect(fromMsysPath('/usr/bin'), '/usr/bin');
    });

    test(
      'Git Bash on a Windows node: session PATH uses `:` and /c/ form',
      () async {
        final sent = <String>[];
        final out = <String>[];
        final context = LocalCommandContext(
          node: NodeDescriptor(
            id: NodeId('w'),
            displayName: 'w',
            platform: PlatformInfo(
              os: 'windows',
              arch: 'x64',
              agentVersion: '1',
              hostname: 'h',
            ),
            online: true,
          ),
          startedAt: DateTime.now(),
          writeLine: out.add,
          shellFamily: ShellFamily.posix,
          nodeExec: _Node(os: 'windows').exec,
          captureInSession: (command) async {
            sent.add(command);
            return SessionCommandResult(
              exitCode: 0,
              output: command == 'env' ? 'PATH=/usr/bin:/c/Windows\n' : '',
            );
          },
        );
        await LocalCommandRegistry.withDefaults().handle(
          r':path add C:\tools',
          context,
        );
        expect(sent.last, "export PATH='/c/tools:/usr/bin:/c/Windows'");
      },
    );

    test('a Git Bash cwd reaches PowerShell as a drive path', () async {
      final node = _Node(os: 'windows');
      final out = <String>[];
      await LocalCommandRegistry.withDefaults().handle(
        ':find x',
        LocalCommandContext(
          node: NodeDescriptor(
            id: NodeId('w'),
            displayName: 'w',
            platform: PlatformInfo(
              os: 'windows',
              arch: 'x64',
              agentVersion: '1',
              hostname: 'h',
            ),
            online: true,
          ),
          startedAt: DateTime.now(),
          writeLine: out.add,
          currentRemoteCwd: () => '/c/Users/me',
          nodeExec: node.exec,
        ),
      );
      expect(node.scripts.single, contains(r"-LiteralPath 'C:\Users\me/.'"));
    });

    test(
      'Windows profile reads come back as base64 (code-page safe)',
      () async {
        String b64(String s) => base64.encode(utf8.encode(s));
        final node = _Node(
          os: 'windows',
          replies: {
            'ReadAllText': _ok(
              '${b64(r'C:\h\.omnyshell\profile.yaml')}\r\n'
              '${b64('# — José\nenv:\n  A: "é"\n')}\r\n',
            ),
          },
        );
        expect(await _run(':env get A --permanent', node), ['é']);
        expect(node.scripts.single, contains('ToBase64String'));
      },
    );

    test('--os on Windows keeps the user Path expandable', () async {
      String b64(String s) => base64.encode(utf8.encode(s));
      final node = _Node(
        os: 'windows',
        replies: {
          'DoNotExpandEnvironmentNames': _ok(
            '=${b64(r'%USERPROFILE%\bin')}\r\n',
          ),
          'ReadAllText': _ok('${b64(r'C:\p.yaml')}\r\n'),
        },
      );
      await _run(r':path add C:\tools --os', node);
      final write = node.scripts.last;
      expect(write, contains(r"'C:\tools;%USERPROFILE%\bin'"));
      expect(write, contains('ExpandString'));
    });

    test('PowerShell unset is guarded (no failure when unset)', () {
      expect(
        sessionUnsetScript(ShellFamily.powershell, 'A'),
        r'if(Test-Path Env:A){Remove-Item Env:A}',
      );
    });
  });

  group('rc block', () {
    test('adds, updates and removes lines idempotently', () {
      var t = '# mine\n';
      t = rcSetEnv(t, 'A', '1');
      t = rcAddPath(t, '/opt/b', front: true);
      t = rcSetEnv(t, 'A', '2');
      expect(
        t,
        '# mine\n\n$rcBlockStart\n'
        '# Managed by omnyshell (:env / :path --os); edits here may be replaced.\n'
        "export A='2'\n"
        "export PATH='/opt/b':\"\$PATH\"\n"
        '$rcBlockEnd\n',
      );
      expect(rcHasPath(t, '/opt/b'), isTrue);
      expect(identical(rcRemoveEnv(t, 'Z'), t), isTrue);
      t = rcRemovePath(rcRemoveEnv(t, 'A'), '/opt/b');
      expect(t, '# mine\n\n');
    });
  });

  group(':pkg', () {
    _Node linux({String uid = '1000'}) => _Node(
      replies: {'command -v apt-get': _ok('apt=/usr/bin/apt-get\nuid=$uid\n')},
    );

    test('which reports the detected manager', () async {
      expect(await _run(':pkg which', linux()), ['apt (/usr/bin/apt-get)']);
    });

    test('install without a session uses sudo -n and needs -y here', () async {
      final node = linux();
      final out = await _run(':pkg install ripgrep', node);
      expect(out.single, contains('repeat with -y'));
      await _run(':pkg install ripgrep -y', node);
      expect(
        node.scripts.last,
        "sudo -n env DEBIAN_FRONTEND=noninteractive '/usr/bin/apt-get' "
        "install -y 'ripgrep'",
      );
    });

    test('root needs no sudo; confirmation can decline', () async {
      final node = linux(uid: '0');
      final out = await _run(
        ':pkg remove jq',
        node,
        readLine: (_) async => 'n',
      );
      expect(out, ['Cancelled.']);
      await _run(':pkg remove jq -y', node);
      expect(node.scripts.last, startsWith('DEBIAN_FRONTEND=noninteractive '));
    });

    test('with a live session, sudo runs there (can prompt)', () async {
      final ran = <String>[];
      await _run(
        ':pkg upgrade -y',
        linux(),
        runInSession: (cmd) async {
          ran.add(cmd);
          return const SessionCommandResult(exitCode: 0, output: '');
        },
      );
      expect(
        ran.single,
        startsWith(
          "sudo env DEBIAN_FRONTEND=noninteractive '/usr/bin/apt-get' upgrade -y",
        ),
      );
    });

    test('apt searches with apt-cache', () async {
      final node = linux();
      await _run(':pkg search ripgrep', node);
      expect(node.scripts.last, "apt-cache search 'ripgrep'");
    });

    test('Windows prefers winget, called with &', () async {
      final node = _Node(
        os: 'windows',
        replies: {'Get-Command': _ok('winget=C:\\W\\winget.exe\r\n')},
      );
      await _run(':pkg install Git.Git -y', node);
      expect(
        node.scripts.last,
        r"& 'C:\W\winget.exe' install 'Git.Git' --accept-source-agreements "
        '--accept-package-agreements --disable-interactivity',
      );
    });

    test('rejects option-like packages and unknown managers', () async {
      expect(
        (await _run(':pkg install -rf', linux())).first,
        contains('unknown option'),
      );
      expect(
        (await _run(':pkg list --manager nix', linux())).first,
        contains('unknown manager nix'),
      );
      expect(
        (await _run(':pkg list', _Node())).single,
        contains('no package manager found'),
      );
    });
  });
}

/// Echoes its arguments joined by `|`, to observe how a line was split.
class _Echo extends LocalCommand {
  @override
  String get name => 'echo';
  @override
  String get description => 'echo';
  @override
  Future<void> run(LocalCommandContext c, List<String> args) async =>
      c.writeLine(args.join('|'));
}
