import 'dart:convert';
import 'dart:typed_data';

import 'package:omnyshell/omnyshell_client.dart';
import 'package:test/test.dart';

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  group('ShellDialect.forFamily', () {
    test('maps each family to its dialect', () {
      expect(
        ShellDialect.forFamily(ShellFamily.posix),
        isA<PosixShellDialect>(),
      );
      expect(
        ShellDialect.forFamily(ShellFamily.powershell),
        isA<PowerShellDialect>(),
      );
      expect(ShellDialect.forFamily(ShellFamily.cmd), isA<CmdShellDialect>());
    });
  });

  group('PosixShellDialect', () {
    const dialect = PosixShellDialect();
    final marker = CwdMarker('abc');

    test('init installs a no-op INT trap', () {
      expect(dialect.initLine, "trap ':' INT");
    });

    test('markers delegate to CwdMarker unchanged', () {
      expect(dialect.fullMarker(marker), marker.command);
      expect(dialect.pingMarker(marker), marker.pingCommand);
    });

    test('interactive wrap toggles echo around an eval body', () {
      final cmd = dialect.wrapCommand(
        'ls -l',
        interactive: true,
        tail: dialect.pingMarker(marker),
      );
      expect(
        cmd,
        "stty echo 2>/dev/null ; eval 'ls -l' ; ${marker.pingCommand}"
        ' ; stty -echo 2>/dev/null',
      );
    });

    test('non-interactive wrap omits the stty toggles', () {
      final cmd = dialect.wrapCommand(
        'pwd',
        interactive: false,
        tail: dialect.fullMarker(marker),
      );
      expect(cmd, "eval 'pwd' ; ${marker.command}");
    });

    test('single quotes in the command are escaped for eval', () {
      final cmd = dialect.wrapCommand(
        "echo 'hi'",
        interactive: false,
        tail: 'M',
      );
      expect(cmd, "eval 'echo '\\''hi'\\''' ; M");
    });
  });

  group('PowerShellDialect', () {
    const dialect = PowerShellDialect();
    final marker = CwdMarker('abc');

    test('init suppresses the prompt', () {
      expect(dialect.initLine, contains('function prompt'));
    });

    test('init (both forms) puts the session in UTF-8, in pure ASCII', () {
      for (final line in [dialect.initLine!, dialect.sessionInitLine(marker)]) {
        expect(line, endsWith(PowerShellDialect.utf8Setup));
        expect(
          PowerShellDialect.utf8Setup,
          contains(r'[Console]::OutputEncoding='),
        );
        expect(PowerShellDialect.utf8Setup, contains(r'$OutputEncoding='));
        // Setting the input encoding would drop .NET's buffered stdin.
        expect(line, isNot(contains('InputEncoding')));
        // No BOM: the encoding is built with `$false`.
        expect(line, contains(r'Text.UTF8Encoding $false'));
        // EchoFilter matches the init line's echo byte for byte; ASCII keeps
        // that true whatever code page echoes it.
        expect(line.codeUnits.every((c) => c < 0x80), isTrue);
      }
    });

    test('full marker emits the token split, never verbatim', () {
      final cmd = dialect.fullMarker(marker);
      final (a, b) = marker.tokenHalves;
      expect(cmd, isNot(contains(marker.token)));
      expect(cmd, contains("'$a'+'$b'"));
    });

    test('full marker queries branch, status and privilege', () {
      final cmd = dialect.fullMarker(marker);
      // One git process for both branch and status; `rev-parse` runs only
      // where `git status` failed (no work tree).
      expect(
        cmd,
        contains(
          r'$st=@(git status --porcelain -b 2>$null);'
          r'if($LASTEXITCODE -ne 0){$st=@(',
        ),
      );
      expect(cmd, contains(r"$l.StartsWith('## ')"));
      expect(cmd, contains(r'$pv=$__omnyPv'));
      expect(cmd, contains(r'$PWD.Path'));
    });

    test('full marker resolves git presence and privilege only once', () {
      final cmd = dialect.fullMarker(marker);
      expect(
        cmd,
        contains(
          r'if($null -eq $__omnyGit){'
          r'$global:__omnyGit=[bool](Get-Command git -ErrorAction Ignore)}',
        ),
      );
      expect(cmd, contains(r'if($null -eq $__omnyPv){$global:__omnyPv='));
      expect(cmd, contains('Administrator'));
      // pwsh off Windows has no Windows principal API.
      expect(cmd, contains(r'$IsWindows -eq $false'));
      // The cache does not depend on the init line having run.
      expect(dialect.initLine, isNot(contains('__omny')));
    });

    test('full marker skips the git queries when git is not installed', () {
      final cmd = dialect.fullMarker(marker);
      final guard = cmd.indexOf(r'if($__omnyGit){');
      expect(guard, greaterThan(cmd.indexOf(r'$global:__omnyGit=')));
      expect(cmd.indexOf('git status'), greaterThan(guard));
    });

    test(r'agent line clears $LASTEXITCODE, saved, before the command', () {
      // The gap keeps the prefix out of quoted error lines (see wrap below).
      expect(
        dialect.agentLine('Get-Item x'),
        '\$__omnyLcPrev=\$LASTEXITCODE;\$global:LASTEXITCODE=\$null;'
        '${' ' * 256}Get-Item x',
      );
      // A non-zero code set by the line wins; none (a cmdlet) or 0 (a program
      // that succeeded before the line failed) reports 1, and none restores
      // the saved value.
      final cmd = dialect.agentMarker(marker);
      expect(cmd, contains(r'elseif($__omnyLc){$__omnyLc}else{1}'));
      expect(
        cmd,
        contains(r'if($null -eq $__omnyLc){$__omnyLc=$__omnyLcPrev}'),
      );
      // Other dialects leave the line alone.
      expect(const PosixShellDialect().agentLine('ls'), 'ls');
    });

    test('agent marker captures the exit code first and emits it last', () {
      final cmd = dialect.agentMarker(marker);
      // Captured before any marker statement resets $? / $LASTEXITCODE.
      expect(cmd, startsWith(r'$__omnyOk=$?;$__omnyLc=$LASTEXITCODE;'));
      expect(cmd, contains(r'+[char]9+$__omnyEc+[char]10'));
      // The full marker stays 4 fields.
      expect(dialect.fullMarker(marker), isNot(contains('__omnyEc')));
      // Otherwise identical to the full marker.
      final full = dialect.fullMarker(marker);
      final body = full.substring(
        full.indexOf(r'if($null -eq $__omnyGit)'),
        full.indexOf(r'+$pv'),
      );
      expect(cmd, contains(body));
    });

    test(r'both markers restore $LASTEXITCODE after their git call', () {
      for (final cmd in [
        dialect.fullMarker(marker),
        dialect.agentMarker(marker),
      ]) {
        final save = cmd.indexOf(r'$__omnyLc=$LASTEXITCODE;');
        final restore = cmd.indexOf(r'$global:LASTEXITCODE=$__omnyLc');
        expect(save, isNonNegative);
        expect(save, lessThan(cmd.indexOf('git status')));
        expect(restore, greaterThan(cmd.indexOf('git status')));
        expect(restore, greaterThan(cmd.indexOf(r'$o.Flush()')));
        // Unset before → the variable git created is removed again.
        expect(
          cmd,
          endsWith(
            'else{Remove-Variable LASTEXITCODE -Scope Global '
            '-ErrorAction Ignore}',
          ),
        );
      }
    });

    test('feed parses the PowerShell agent marker exit code', () {
      final m = CwdMarker('ps');
      final scan = m.feed(_b('${m.token}C:\\w\tmain\t\t\t3\n'));
      expect(scan.cwd, r'C:\w');
      expect(scan.branch, 'main');
      expect(scan.exitCode, 3);
    });

    test('ping marker emits only the token and newline', () {
      final cmd = dialect.pingMarker(marker);
      expect(cmd, isNot(contains(marker.token)));
      expect(cmd, isNot(contains('git')));
      expect(cmd, contains('[char]10'));
    });

    test('wrap chains the marker with a statement separator, no echo', () {
      final cmd = dialect.wrapCommand(
        'Get-ChildItem',
        interactive: true,
        tail: 'M',
      );
      // 256 blanks before the marker: Windows PowerShell 5.1 quotes about
      // 80 characters of a failing line in its error, which then hold only
      // the command and blanks, never the marker.
      expect(cmd, 'Get-ChildItem${' ' * 256} ; M');
      expect(cmd, isNot(contains('stty')));
    });

    test('the emitted marker line round-trips through CwdMarker', () {
      // The dialect promises this output line shape; verify the parser reads it.
      final out = '${marker.token}C:\\src\tmain\t+1 ~2 ?3\troot\n';
      final scan = marker.feed(_b(out));
      expect(scan.cwd, r'C:\src');
      expect(scan.branch, 'main');
      expect(scan.gitStatus, '+1 ~2 ?3');
      expect(scan.privilege, 'root');
      expect(scan.completed, isTrue);
    });
  });

  group('CmdShellDialect', () {
    const dialect = CmdShellDialect();
    final marker = CwdMarker('abc');

    test('init shrinks the prompt, with no chcp (it would break input)', () {
      expect(dialect.initLine, r'prompt $G');
    });

    test('full marker emits cwd via %CD%, token split across set /p', () {
      final cmd = dialect.fullMarker(marker);
      final (a, b) = marker.tokenHalves;
      expect(cmd, isNot(contains(marker.token)));
      expect(cmd, contains('%CD%'));
      expect(cmd, contains('"=$a"'));
      expect(cmd, contains('"=$b%CD%"'));
    });

    test('ping marker emits the token and a newline only', () {
      final cmd = dialect.pingMarker(marker);
      expect(cmd, isNot(contains(marker.token)));
      expect(cmd, isNot(contains('%CD%')));
      expect(cmd, contains('echo.'));
    });

    test('wrap chains the marker with & (runs regardless of exit)', () {
      final cmd = dialect.wrapCommand('dir', interactive: true, tail: 'M');
      expect(cmd, 'dir & M');
    });

    test('cwd-only output round-trips (no git/priv fields)', () {
      final out = '${marker.token}C:\\Users\\me\n';
      final scan = marker.feed(_b(out));
      expect(scan.cwd, r'C:\Users\me');
      expect(scan.branch, isNull);
      expect(scan.gitStatus, isNull);
      expect(scan.privilege, isNull);
      expect(scan.completed, isTrue);
    });
  });

  group('expandShortcut (`l`)', () {
    const posix = PosixShellDialect();
    const ps = PowerShellDialect();
    const cmd = CmdShellDialect();

    test('POSIX lists with ls -alh', () {
      expect(posix.expandShortcut('l'), 'ls -alh');
      expect(posix.expandShortcut('  l  '), 'ls -alh');
      expect(posix.expandShortcut('l /tmp'), 'ls -alh /tmp');
      expect(posix.expandShortcut('l  -t src'), 'ls -alh -t src');
    });

    test('PowerShell lists hidden items with human-readable sizes', () {
      final bare = ps.expandShortcut('l');
      expect(bare, startsWith('Get-ChildItem -Force | Format-Table '));
      expect(bare, contains("N='Size'"));
      expect(
        ps.expandShortcut(r'l C:\Temp'),
        startsWith(r'Get-ChildItem -Force C:\Temp | Format-Table '),
      );
    });

    test('cmd lists with dir /a', () {
      expect(cmd.expandShortcut('l'), 'dir /a');
      expect(cmd.expandShortcut(r'l C:\Temp'), r'dir /a C:\Temp');
    });

    test('any whitespace separates `l` from its arguments', () {
      expect(posix.expandShortcut('l\tsrc'), 'ls -alh src');
      expect(posix.expandShortcut('\tl'), 'ls -alh');
      expect(cmd.expandShortcut('l\t/q'), 'dir /a /q');
    });

    test('pipes after `l` stay in the pipeline', () {
      expect(posix.expandShortcut('l | grep foo'), 'ls -alh | grep foo');
      // PowerShell's own pipe stages run before the size formatting.
      expect(
        ps.expandShortcut('l | Where-Object Name -like f*'),
        startsWith(
          'Get-ChildItem -Force | Where-Object Name -like f* | Format-Table ',
        ),
      );
    });

    test('PowerShell sizes are 1024-based and blank for directories', () {
      final table = ps.listCommand('');
      expect(table, contains(r'$n -ge 1024'));
      expect(table, contains("'BKMGT'"));
      expect(table, contains(r"if($_.PSIsContainer){''}"));
      expect(table, contains("A='Right'"));
      expect(table, endsWith('Name -AutoSize'));
    });

    test('other lines are left unchanged', () {
      for (final line in [
        '',
        'ls',
        'll',
        'la',
        'L',
        'less f',
        'echo l',
        'lsblk',
        './l',
        'l.sh',
      ]) {
        expect(posix.expandShortcut(line), line);
        expect(ps.expandShortcut(line), line);
        expect(cmd.expandShortcut(line), line);
      }
    });
  });
}
