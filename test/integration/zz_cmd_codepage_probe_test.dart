@TestOn('windows')
@Tags(['windows'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

// TEMPORARY diagnostic: how cmd.exe encodes over pipes. Remove before merge.
void main() {
  Future<void> probe(
    String label,
    List<String> args, {
    String? stdinText,
    Map<String, String>? env,
  }) async {
    final p = await Process.start('cmd.exe', args, environment: env);
    if (stdinText != null) {
      p.stdin.add(utf8.encode(stdinText));
    }
    await p.stdin.close();
    final out = <int>[];
    final err = <int>[];
    await Future.wait([
      p.stdout.forEach(out.addAll),
      p.stderr.forEach(err.addAll),
    ]);
    final code = await p.exitCode;
    // ignore: avoid_print
    print(
      'PROBE $label exit=$code out=${out.map((b) => b.toRadixString(16)).join(' ')}'
      ' text=${jsonEncode(utf8.decode(out, allowMalformed: true))}'
      ' err=${jsonEncode(utf8.decode(err, allowMalformed: true))}',
    );
  }

  test('cmd code page probe', () async {
    await probe('A-chcp-same', [
      '/d',
      '/c',
      'chcp 65001 >nul 2>nul& echo ação',
    ]);
    await probe('A2-chcp-report', ['/d', '/c', 'chcp& chcp 65001& chcp']);
    await probe(
      'B-nested',
      ['/d', '/v:on', '/s', '/c', 'chcp 65001 >nul 2>nul& !OMNY_P!'],
      env: {'OMNY_P': 'cmd.exe /d /s /c "echo ação"'},
    );
    await probe('C-unicode', ['/d', '/u', '/c', 'echo ação']);
    await probe(
      'D-interactive-after-chcp',
      ['/d', '/v:on', '/s', '/c', 'chcp 65001 >nul 2>nul& !OMNY_P!'],
      env: {'OMNY_P': 'cmd.exe /d /q'},
      stdinText: 'echo ação\r\nexit\r\n',
    );
    await probe('E-interactive-plain', [
      '/d',
      '/q',
    ], stdinText: 'chcp 65001\r\necho ação\r\nexit\r\n');
    await probe(
      'F-dir-nested',
      ['/d', '/v:on', '/s', '/c', 'chcp 65001 >nul 2>nul& !OMNY_P!'],
      env: {'OMNY_P': 'cmd.exe /d /s /c "echo ação| findstr a"'},
    );
  });
}
