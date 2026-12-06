@TestOn('!windows')
library;

import 'dart:io';

import 'package:omnyshell/src/shared/utils/utf8_locale.dart';
import 'package:test/test.dart';

void main() {
  group('withUtf8Locale', () {
    test('sets LC_CTYPE when no locale was chosen', () {
      final env = withUtf8Locale({'PATH': '/bin'}, locale: 'C.UTF-8');
      expect(env, {'PATH': '/bin', 'LC_CTYPE': 'C.UTF-8'});
    });

    for (final name in ['LC_ALL', 'LC_CTYPE', 'LANG']) {
      test('leaves a chosen $name alone, even C', () {
        final env = {'PATH': '/bin', name: 'C'};
        expect(withUtf8Locale(env, locale: 'C.UTF-8'), same(env));
      });
    }

    test('an empty variable is no choice', () {
      final env = withUtf8Locale({'LANG': ' '}, locale: 'C.UTF-8');
      expect(env['LC_CTYPE'], 'C.UTF-8');
    });

    test('looks for a choice in processEnvironment when given', () {
      final env = {'PATH': '/bin'};
      expect(
        withUtf8Locale(
          env,
          processEnvironment: {'LANG': 'pt_PT.UTF-8'},
          locale: 'C.UTF-8',
        ),
        same(env),
      );
    });

    test('no UTF-8 locale on the machine: unchanged', () {
      final env = {'PATH': '/bin'};
      expect(withUtf8Locale(env, locale: null), same(env));
    });
  });

  group('pickUtf8Locale', () {
    test('prefers C.UTF-8, then en_US.UTF-8, then any UTF-8 locale', () {
      expect(pickUtf8Locale(['C', 'POSIX', 'C.utf8', 'en_US.utf8']), 'C.utf8');
      expect(
        pickUtf8Locale(['C', 'en_US.UTF-8', 'pt_PT.UTF-8']),
        'en_US.UTF-8',
      );
      expect(pickUtf8Locale(['C', 'pt_PT.utf8', 'POSIX']), 'pt_PT.utf8');
    });

    test('is null when there is no UTF-8 locale', () {
      expect(pickUtf8Locale(['C', 'POSIX', 'en_US.ISO8859-1']), isNull);
    });
  });

  test('the locale probed on this machine is installed and UTF-8', () async {
    // A session in an empty environment, as a service gets: the locale chosen
    // for it must take, with no `setlocale` warning.
    final locale = await utf8Locale();
    if (locale == null) {
      markTestSkipped('this machine has no UTF-8 locale installed');
      return;
    }
    final r = await Process.run(
      '/bin/sh',
      ['-c', r'printf "%s" "ação" | wc -m; locale charmap'],
      environment: withUtf8Locale({'PATH': '/usr/bin:/bin'}, locale: locale),
      includeParentEnvironment: false,
    );
    expect('${r.stderr}', isEmpty);
    final lines = '${r.stdout}'.trim().split('\n');
    // 4 characters, not the 6 bytes the C locale counts.
    expect(lines.first.trim(), '4');
    expect(lines.last.trim().toUpperCase(), 'UTF-8');
  });
}
