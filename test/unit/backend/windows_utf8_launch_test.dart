import 'dart:io';

import 'package:omnyshell/omnyshell.dart';
import 'package:omnyshell/src/infrastructure/backend/windows_utf8_launch.dart';
import 'package:test/test.dart';

/// The invocation rewrite that makes Windows pipe sessions speak UTF-8. It is
/// pure string work, so it is checked on every OS; what the rewritten
/// processes do is covered on Windows by `windows_utf8_test.dart`.
void main() {
  const comspec = r'C:\Windows\system32\cmd.exe';
  const pwsh = r'C:\Program Files\PowerShell\7\pwsh.exe';

  ShellLaunch? launch(
    SessionMode mode,
    String exe,
    List<String> args, {
    List<String> requestArgs = const [],
    Map<String, String> nodeEnvironment = const {},
  }) => windowsUtf8Launch(
    ShellRequest(mode: mode, command: exe, args: requestArgs),
    exe,
    args,
    comspec: comspec,
    nodeEnvironment: nodeEnvironment,
  );

  group('an interactive shell', () {
    test('PowerShell starts under cmd, after chcp 65001', () {
      final l = launch(SessionMode.shell, pwsh, ['-NoLogo', '-NoProfile'])!;
      expect(l.executable, comspec);
      expect(l.args.take(3), ['/d', '/s', '/c']);
      expect(l.args.last, startsWith('chcp 65001 '));
      // The variable is cleared before the shell runs, then expanded.
      expect(
        l.args.last,
        endsWith('set $utf8LaunchVariable=& %$utf8LaunchVariable%'),
      );
      expect(l.environment, {utf8LaunchVariable: '"$pwsh" -NoLogo -NoProfile'});
      expect(l.wrapped, isTrue);
      // No quotes in the argument, so `Process.start` adds only the outer pair.
      expect(l.args.last, isNot(contains('"')));
    });

    test('cmd is wrapped too', () {
      final l = launch(SessionMode.shell, comspec, ['/Q'])!;
      expect(l.environment[utf8LaunchVariable], '"$comspec" /Q');
    });

    group('a shell given by bare name', () {
      late Directory bin;
      setUp(() {
        bin = Directory.systemTemp.createTempSync('omny_path');
        // `<dir>\pwsh.exe`, the path the lookup checks. On POSIX this is a file
        // whose name has a backslash, which is enough for the check.
        File('${bin.path}\\pwsh.exe').writeAsStringSync('');
      });
      tearDown(() => bin.deleteSync(recursive: true));

      test('is found on the node\'s PATH, and wrapped by full path', () {
        final l = launch(
          SessionMode.shell,
          'pwsh',
          ['-NoLogo'],
          nodeEnvironment: {
            'Path':
                r'C:\nowhere;'
                '${bin.path};',
          },
        )!;
        expect(
          l.environment[utf8LaunchVariable],
          '"${bin.path}\\pwsh.exe" -NoLogo',
        );
      });

      test('is not wrapped when the node\'s PATH lacks it', () {
        // The wrapper's cmd would search the session's PATH, client's
        // included, so a shell the node cannot place is left to
        // `Process.start`.
        expect(
          launch(
            SessionMode.shell,
            'pwsh.exe',
            [],
            nodeEnvironment: {'PATH': r'C:\nowhere'},
          ),
          isNull,
        );
      });
    });

    test('a POSIX shell is left alone', () {
      expect(launch(SessionMode.shell, r'C:\Git\bin\bash.exe', []), isNull);
    });

    test('arguments cmd would interpret are left alone', () {
      for (final arg in ['-Command', 'a&b', '50%', 'a|b', '"x"', 'a b']) {
        final l = launch(SessionMode.shell, pwsh, ['-NoLogo', arg]);
        expect(l == null, arg != '-Command', reason: arg);
      }
    });
  });

  group('an exec', () {
    test('cmd /c runs the command in a cmd started after the switch', () {
      final l = launch(SessionMode.exec, comspec, [
        '/c',
        'dir /b | findstr "a b"',
      ])!;
      expect(l.executable, comspec);
      expect(l.args, [
        '/d',
        '/v:on',
        '/s',
        '/c',
        'chcp 65001 >nul 2>nul& !$utf8ExecVariable!',
      ]);
      // The command travels in the variable, untouched by the outer parse.
      expect(l.environment, {
        utf8ExecVariable: '"$comspec" /s /c "dir /b | findstr "a b""',
      });
      expect(l.wrapped, isTrue);
    });

    test('PowerShell -Command gets the switch as its first statement', () {
      final l = launch(SessionMode.exec, pwsh, [
        '-NoLogo',
        '-NoProfile',
        '-Command',
        'Get-ChildItem',
      ])!;
      expect(l.args.take(3), ['-NoLogo', '-NoProfile', '-Command']);
      expect(
        l.args.last,
        '${ShellFamily.powershell.utf8Switch}; Get-ChildItem',
      );
    });

    test('PowerShell `using` and `param` keep their first place', () {
      for (final command in [
        'using namespace System.Text; [StringBuilder]::new()',
        '  Using module Foo',
        'param(\$x) \$x',
        'PARAM (\$x)',
      ]) {
        expect(
          launch(SessionMode.exec, pwsh, ['-Command', command]),
          isNull,
          reason: command,
        );
      }
      // Only as the opening statement.
      expect(
        launch(SessionMode.exec, pwsh, ['-Command', r'$using = 1']),
        isNotNull,
      );
    });

    test('a program run with its own arguments is left alone', () {
      expect(
        launch(
          SessionMode.exec,
          'cmd.exe',
          ['/c', 'x'],
          requestArgs: ['/c', 'x'],
        ),
        isNull,
      );
    });
  });
}
