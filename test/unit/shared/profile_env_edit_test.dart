import 'package:omnyshell/src/shared/profile_env_edit.dart';
import 'package:test/test.dart';

void main() {
  group('readProfileEnv', () {
    test('reads env entries, empty for blank text or no env', () {
      expect(readProfileEnv('env:\n  A: 1\n  B:\n'), {'A': '1', 'B': ''});
      expect(readProfileEnv('  \n'), isEmpty);
      expect(readProfileEnv('other: 1\n'), isEmpty);
    });

    test('rejects invalid shapes, naming the source', () {
      expect(
        () => readProfileEnv('- a\n', source: 'p.yaml'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('p.yaml'),
          ),
        ),
      );
      expect(() => readProfileEnv('env: [1]\n'), throwsFormatException);
      expect(() => readProfileEnv('env: {\n'), throwsFormatException);
    });
  });

  group('setProfileEnv', () {
    test('starts a template from empty text', () {
      final t = setProfileEnv('', 'EDITOR', 'vi "x"');
      expect(t, startsWith('# ~/.omnyshell/profile.yaml'));
      expect(readProfileEnv(t), {'EDITOR': 'vi "x"'});
    });

    test('keeps comments and other entries when updating', () {
      const before = '# mine\nenv:\n  A: "1" # note\n';
      final t = setProfileEnv(before, 'B', '2');
      expect(t, contains('# mine'));
      expect(readProfileEnv(t), {'A': '1', 'B': '2'});
      expect(readProfileEnv(setProfileEnv(t, 'A', 'x')), {'A': 'x', 'B': '2'});
    });

    test('adds an env map to a mapping without one', () {
      expect(readProfileEnv(setProfileEnv('other: 1\n', 'A', 'b')), {'A': 'b'});
    });
  });

  group('removeProfileEnv', () {
    test('removes an entry and returns the text itself when absent', () {
      const before = 'env:\n  A: "1"\n  B: "2"\n';
      expect(readProfileEnv(removeProfileEnv(before, 'A')), {'B': '2'});
      expect(identical(removeProfileEnv(before, 'Z'), before), isTrue);
    });
  });
}
