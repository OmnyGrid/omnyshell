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
  }) => windowsUtf8Launch(
    ShellRequest(mode: mode, command: exe, args: requestArgs),
    exe,
    args,
    comspec: comspec,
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
      final l = launch(SessionMode.shell, 'cmd.exe', ['/Q'])!;
      expect(l.environment[utf8LaunchVariable], '"cmd.exe" /Q');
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
      final l = launch(SessionMode.exec, 'cmd.exe', [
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
        utf8ExecVariable: '"cmd.exe" /s /c "dir /b | findstr "a b""',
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
