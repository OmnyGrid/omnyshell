// `omnyshell config …`, `hub start` / `node start` from hub.yaml / node.yaml,
// and services installed from a config file. Each test runs the CLI in its
// own OmnyShell home, so the developer's ~/.omnyshell is never read.
@TestOn('!windows')
// Each test runs several `dart run` processes, seconds each on a busy CI
// runner: well past the default 30 s.
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:omnyshell/omnyshell_client.dart';
import 'package:omnyshell/omnyshell_node.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/fake_shell_backend.dart';

void main() {
  late Directory home;
  late String omnyHome;

  setUp(() {
    home = Directory.systemTemp.createTempSync('config_files_test');
    addTearDown(() => home.deleteSync(recursive: true));
    omnyHome = p.join(home.path, '.omnyshell');
  });

  /// The isolated environment: its own home, data dir and OmnyShell home.
  Map<String, String> env([Map<String, String> extra = const {}]) => {
    'HOME': home.path,
    'XDG_DATA_HOME': home.path,
    'OMNYSHELL_HOME': home.path,
    // Empty is ignored: a developer's own variables never point here.
    'OMNYSHELL_HUB_CONFIG': '',
    'OMNYSHELL_NODE_CONFIG': '',
    // Where Windows keeps the service registry.
    'LOCALAPPDATA': home.path,
    ...extra,
  };

  /// Runs `omnyshell <args>` to completion.
  Future<ProcessResult> omnyshell(
    List<String> args, {
    Map<String, String> extra = const {},
  }) => Process.run(Platform.resolvedExecutable, [
    'run',
    'bin/omnyshell.dart',
    ...args,
  ], environment: env(extra));

  /// Writes [text] as [name] in the OmnyShell home (mode 600).
  String writeConfig(String name, String text) {
    final file = File(p.join(omnyHome, name))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    Process.runSync('chmod', ['600', file.path]);
    return file.path;
  }

  String cert(String name) => p.absolute('test/support/certs/$name');

  group('config commands', () {
    test('init, path, show and check a hub file', () async {
      final tls = Directory(p.join(home.path, 'tls'))..createSync();
      File(p.join(tls.path, 'fullchain.pem')).writeAsStringSync('x');
      File(p.join(tls.path, 'privkey.pem')).writeAsStringSync('x');

      var r = await omnyshell(['config', 'path', 'hub']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('None: `hub start` uses its flags only'));

      r = await omnyshell([
        'config',
        'init',
        'hub',
        '--tls-dir',
        tls.path,
        '--port',
        '9443',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final file = p.join(omnyHome, 'hub.yaml');
      final token = File(p.join(omnyHome, 'admin.token'));
      expect(r.stdout, contains('Wrote $file'));
      expect(r.stdout, contains('Generated the admin token'));
      // Both private: the token, and the file where tokens may go.
      expect(File(file).statSync().modeString(), 'rw-------');
      expect(token.statSync().modeString(), 'rw-------');
      final secret = token.readAsStringSync().trim();
      expect(secret, matches(RegExp(r'^[0-9a-f]{64}$')));

      r = await omnyshell(['config', 'path', 'hub']);
      expect(r.stdout, contains('Using $file.'));
      expect(r.stdout, contains('* default location'));

      r = await omnyshell(['config', 'show', 'hub']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final shown = '${r.stdout}';
      expect(shown, contains('9443 (file)'));
      expect(shown, contains(tls.path));
      expect(shown, contains('32MiB (default)'));
      expect(shown, contains('admin [admin], token: file ${token.path}'));
      expect(shown, isNot(contains(secret)));

      r = await omnyshell(['config', 'check', 'hub']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('$file: OK'));

      // A second init refuses; --force keeps the old file as .bak, and the
      // token in use.
      r = await omnyshell(['config', 'init', 'hub']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('already exists'));
      r = await omnyshell(['config', 'init', 'hub', '--force']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(File('$file.bak').readAsStringSync(), contains('9443'));
      expect(r.stdout, contains('Kept the existing admin token'));
      expect(token.readAsStringSync().trim(), secret);
    });

    test('check reports every problem, and exits non-zero', () async {
      writeConfig('hub.yaml', '''
tls:
  cert: missing.crt
  key: missing.key
auth:
  authorized_keys: missing_keys
''');
      final r = await omnyshell(['config', 'check', 'hub']);
      expect(r.exitCode, 1);
      final err = '${r.stderr}';
      expect(err, contains('cert: '));
      expect(err, contains('missing.crt does not exist'));
      expect(err, contains('authorized-keys: '));
    });

    test('the variable names the file; show never prints a token', () async {
      final named = p.join(home.path, 'elsewhere', 'node.yaml');
      File(named)
        ..createSync(recursive: true)
        ..writeAsStringSync('''
hub: wss://h:1
id: n1
auth: {principal: svc, token: inline-n0de-s3cret}
''');
      Process.runSync('chmod', ['600', named]);
      final extra = {'OMNYSHELL_NODE_CONFIG': named};
      var r = await omnyshell(['config', 'path', 'node'], extra: extra);
      expect(r.stdout, contains(r'* $OMNYSHELL_NODE_CONFIG'));
      expect(r.stdout, contains('Using $named.'));
      r = await omnyshell(['config', 'show', 'node'], extra: extra);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('•••• (inline)'));
      expect('${r.stdout}${r.stderr}', isNot(contains('inline-n0de-s3cret')));
      r = await omnyshell(['config', 'check', 'node'], extra: extra);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}${r.stderr}', isNot(contains('inline-n0de-s3cret')));
    });

    test('a typo is reported with its key', () async {
      writeConfig('node.yaml', 'hub: wss://h:1\nlables:\n  a: b\n');
      final r = await omnyshell(['config', 'check', 'node']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('lables: unknown key'));
    });

    test('init node fills the given values; options are per role', () async {
      var r = await omnyshell([
        'config',
        'init',
        'node',
        '--hub',
        'wss://hub.example.com:8443',
        '--id',
        'web-01',
        '--principal',
        'svc',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('node.token'));
      r = await omnyshell(['config', 'show', 'node']);
      expect(r.stdout, contains('wss://hub.example.com:8443 (file)'));
      expect(r.stdout, contains('web-01 (file)'));
      expect(r.stdout, contains('svc (file)'));
      // The token file is named but not written yet.
      r = await omnyshell(['config', 'check', 'node']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('node.token'));

      r = await omnyshell(['config', 'init', 'hub', '--id', 'x']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('--id is for `config init node`'));
    });

    test('init writes values exactly, however they look', () async {
      final r = await omnyshell([
        'config',
        'init',
        'node',
        '--hub',
        'wss://h:1',
        '--id',
        '0123',
        '--name',
        'Web #2',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final shown = await omnyshell(['config', 'show', 'node']);
      expect(shown.stdout, contains('0123 (file)'));
      expect(shown.stdout, contains('Web #2 (file)'));
    });

    test('--force keeps a private .bak, even over a looser old one', () async {
      writeConfig('node.yaml', 'id: old\n');
      final bak = File(p.join(omnyHome, 'node.yaml.bak'))
        ..writeAsStringSync('older');
      Process.runSync('chmod', ['644', bak.path]);
      final r = await omnyshell(['config', 'init', 'node', '--force']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(bak.readAsStringSync(), 'id: old\n');
      expect(bak.statSync().modeString(), 'rw-------');
    });

    test('--config names another file, which must exist', () async {
      final other = p.join(home.path, 'etc', 'node.yaml');
      var r = await omnyshell(['config', 'show', 'node', '--config', other]);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('$other (from --config): no such file'));
      r = await omnyshell(['config', 'init', 'node', '--config', other]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('--config $other'));
      expect(File(other).existsSync(), isTrue);
    });
  });

  group('config generate', () {
    /// A hub service's recorded arguments, as `service install` stores them.
    String hubServiceArgs(List<String> extra) => jsonEncode([
      'hub',
      'start',
      '--host',
      '0.0.0.0',
      '--port',
      '9443',
      '--cert',
      cert('localhost.crt'),
      '--key',
      cert('localhost.key'),
      ...extra,
      '--no-config',
    ]);

    test('from a service: tokens into private files, then it checks', () async {
      var r = await omnyshell([
        'config',
        'generate',
        'hub',
        '--from-service-args',
        hubServiceArgs([
          '--grant-token',
          'alice:s3cret:admin,ops',
          '--grant-token',
          'alice:other:dev',
          '--tunnel-port-range',
          '20000-20100',
        ]),
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final file = p.join(omnyHome, 'hub.yaml');
      expect(r.stdout, contains('Wrote $file from the installed hub service.'));
      final text = File(file).readAsStringSync();
      // The default host is left out; the tokens are not in the file.
      expect(text, isNot(contains('\nhost:')));
      expect(text, contains('\nport: 9443'));
      expect(text, contains('roles: ["admin", "ops"]'));
      expect(text, isNot(contains('s3cret')));
      for (final (name, token) in [
        ('hub-alice.token', 's3cret'),
        ('hub-alice_2.token', 'other'),
      ]) {
        final tokenFile = File(p.join(omnyHome, name));
        expect(tokenFile.readAsStringSync().trim(), token);
        expect(tokenFile.statSync().modeString(), 'rw-------');
      }
      expect(File(file).statSync().modeString(), 'rw-------');

      r = await omnyshell(['config', 'check', 'hub']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      r = await omnyshell(['config', 'show', 'hub']);
      expect(r.stdout, contains('alice [admin, ops], token: file'));
      expect(r.stdout, contains('20000-20100 (file)'));
    });

    test('--dry-run prints it, tokens masked, and writes nothing', () async {
      final r = await omnyshell([
        'config',
        'generate',
        'hub',
        '--dry-run',
        '--inline-tokens',
        '--from-service-args',
        hubServiceArgs(['--grant-token', 'alice:s3cret:admin']),
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('token: "••••"'));
      expect('${r.stdout}${r.stderr}', isNot(contains('s3cret')));
      expect(Directory(omnyHome).existsSync(), isFalse);
    });

    test('a service given both --no-compression and --compression', () async {
      Future<Object?> generated(List<String> flags) async {
        final r = await omnyshell([
          'config',
          'generate',
          'hub',
          '--dry-run',
          '--from-service-args',
          hubServiceArgs(['--grant-token', 'alice:s3cret:admin', ...flags]),
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        return r.stdout;
      }

      const off = 'compression: false';
      expect(await generated(['--no-compression']), contains(off));
      // It runs compressed, so the file must not turn compression off.
      expect(
        await generated(['--no-compression', '--compression']),
        isNot(contains(off)),
      );
    });

    test('replaces nothing unless forced', () async {
      final args = [
        'config',
        'generate',
        'hub',
        '--from-service-args',
        hubServiceArgs(['--grant-token', 'alice:s3cret:admin']),
      ];
      expect((await omnyshell(args)).exitCode, 0);
      var r = await omnyshell(args);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('already exists'));

      // Another token in the file is never overwritten silently, and is
      // kept as .bak when forced.
      final tokenFile = File(p.join(omnyHome, 'hub-alice.token'));
      File(p.join(omnyHome, 'hub.yaml')).deleteSync();
      tokenFile.writeAsStringSync('in-use\n');
      r = await omnyshell(args);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('hub-alice.token holds another token'));
      r = await omnyshell([...args, '--force']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('hub-alice.token.bak'));
      expect(tokenFile.readAsStringSync().trim(), 's3cret');
      final bak = File('${tokenFile.path}.bak');
      expect(bak.readAsStringSync(), 'in-use\n');
      expect(bak.statSync().modeString(), 'rw-------');
    });

    test('principals differing only in case get their own files', () async {
      final r = await omnyshell([
        'config',
        'generate',
        'hub',
        '--from-service-args',
        hubServiceArgs([
          '--grant-token',
          'Alice:AAA:admin',
          '--grant-token',
          'alice:bbb:',
        ]),
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      // Distinct even where the file system ignores case.
      final names = [
        for (final f in Directory(omnyHome).listSync())
          if (f.path.endsWith('.token')) p.basename(f.path),
      ]..sort();
      expect(names, ['hub-Alice.token', 'hub-alice_2.token']);
      final check = await omnyshell(['config', 'show', 'hub']);
      expect(check.stdout, contains('Alice [admin]'));
    });

    test('a node with a token and a key keeps the token it uses', () async {
      final r = await omnyshell([
        'config',
        'generate',
        'node',
        '--from-service-args',
        jsonEncode([
          'node',
          'start',
          '--hub',
          'wss://h:1',
          '--id',
          'n1',
          '--principal',
          'svc',
          '--token',
          'T',
          '--key',
          '/k',
          '--label',
          'a=1',
          '--label',
          'a=2',
          '--label',
          'bare',
        ]),
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stderr, contains('unused --key is left out'));
      expect(r.stderr, contains('label "bare" has no key=value'));
      final shown = await omnyshell(['config', 'show', 'node']);
      // The node applies the last value of a repeated label.
      expect(shown.stdout, contains('a=2 (file)'));
      expect(shown.stdout, isNot(contains('a=1')));
      expect(shown.stdout, contains('•••• (file '));
    });

    test('--profile-sync is not written', () async {
      final r = await omnyshell([
        'config',
        'generate',
        'node',
        '--id',
        'n1',
        '--profile-sync',
      ]);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('--profile-sync is the default'));
    });

    test(
      'from the start flags given; a node token goes to node.token',
      () async {
        final r = await omnyshell([
          'config',
          'generate',
          'node',
          '--hub',
          'wss://hub.example.com:8443',
          '--id',
          '007',
          '--name',
          'Web #2',
          '--label',
          'note=a, b',
          '--principal',
          'svc',
          '--token',
          'n0de-s3cret',
          '--pty-backend',
          'none',
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        expect(r.stdout, contains('from the flags given'));
        expect(
          File(p.join(omnyHome, 'node.token')).readAsStringSync().trim(),
          'n0de-s3cret',
        );
        final shown = await omnyshell(['config', 'show', 'node']);
        final out = '${shown.stdout}';
        expect(out, contains('007 (file)'));
        expect(out, contains('Web #2 (file)'));
        expect(out, contains('note=a, b (file)'));
        expect(out, contains('none (file)'));
        expect(out, isNot(contains('n0de-s3cret')));
        final check = await omnyshell(['config', 'check', 'node']);
        expect(check.exitCode, 0, reason: '${check.stderr}');
      },
    );

    test('rejects flags of the other role, and --apply with flags', () async {
      var r = await omnyshell(['config', 'generate', 'node', '--port', '1']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('--port is not a node option'));
      r = await omnyshell([
        'config',
        'generate',
        'node',
        '--id',
        'n1',
        '--apply',
      ]);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('give no start flags'));
    });

    test(
      'a service already on a config file has nothing to generate',
      () async {
        final r = await omnyshell([
          'config',
          'generate',
          'node',
          '--from-service-args',
          jsonEncode(['node', 'start', '--config', '/etc/node.yaml']),
        ]);
        expect(r.exitCode, 1);
        expect(r.stderr, contains('already runs from /etc/node.yaml'));
      },
    );

    test('no service installed and no flags: says so', () async {
      final r = await omnyshell(['config', 'generate', 'node']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('not installed'));
    });
  });

  group('precedence and opting out', () {
    test('a TLS flag replaces the file\'s whole TLS choice', () async {
      final tls = Directory(p.join(home.path, 'tls'))..createSync();
      File(p.join(tls.path, 'fullchain.pem')).writeAsStringSync('x');
      File(p.join(tls.path, 'privkey.pem')).writeAsStringSync('x');
      writeConfig('hub.yaml', '''
tls:
  cert: ${cert('localhost.crt')}
  key: ${cert('localhost.key')}
auth:
  tokens:
    - {principal: a, token: t}
''');
      final r = await omnyshell([
        'service',
        'install',
        'hub',
        '--dry-run',
        '--tls-dir',
        tls.path,
      ]);
      // Not "use either --tls-dir or --cert/--key".
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('--tls-dir'));
      expect(r.stdout, contains('--config'));
    });

    test('--key replaces the file\'s token', () async {
      File(p.join(omnyHome, 'node.token'))
        ..createSync(recursive: true)
        ..writeAsStringSync('t\n');
      writeConfig('node.yaml', '''
hub: wss://127.0.0.1:9
id: n1
auth: {principal: svc, token_file: node.token}
''');
      final missing = p.join(home.path, 'missing.key');
      // The key is read (and missing) rather than the file's token used.
      final r = await omnyshell(['node', 'start', '--key', missing]);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains(missing));
    });

    test('--no-config ignores the file; not with --config', () async {
      writeConfig('node.yaml', 'id: from-file\n');
      var r = await omnyshell(['node', 'start', '--no-config']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('--id is required'));
      r = await omnyshell([
        'node',
        'start',
        '--no-config',
        '--config',
        p.join(omnyHome, 'node.yaml'),
      ]);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('either --config or --no-config'));
      r = await omnyshell(['node', 'start', '--config', '']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('--config needs a file'));
    });

    test('an explicit false overrides the file in a service', () async {
      writeConfig('node.yaml', '''
hub: wss://h:1
id: n1
auth: {principal: svc, token: t}
tls: {insecure_skip_verify: true}
''');
      final r = await omnyshell([
        'service',
        'install',
        'node',
        '--dry-run',
        '--no-insecure-skip-verify',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains('--no-insecure-skip-verify'));
    });

    test('a --data-dir service reads its own home\'s file', () async {
      final data = Directory(p.join(home.path, 'data'));
      final file = File(p.join(data.path, '.omnyshell', 'node.yaml'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'hub: wss://h:1\nid: n1\nauth: {principal: svc, token: t}\n',
        );
      Process.runSync('chmod', ['600', file.path]);
      final r = await omnyshell([
        'service',
        'install',
        'node',
        '--dry-run',
        '--data-dir',
        data.path,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stdout, contains(file.path));
    });

    test('a failed flags-only install points at --config', () async {
      final r = await omnyshell(['service', 'install', 'hub', '--dry-run']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('--config <file>'));
    });
  });

  group('service install --dry-run from a config file', () {
    test('runs `--config <file>`, never the tokens', () async {
      final file = writeConfig('hub.yaml', '''
tls:
  cert: ${cert('localhost.crt')}
  key: ${cert('localhost.key')}
auth:
  tokens:
    - {principal: alice, roles: [admin], token: inline-s3cret}
''');
      final r = await omnyshell([
        'service',
        'install',
        'hub',
        '--dry-run',
        '--port',
        '9999',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final out = '${r.stdout}';
      expect(out, contains('--config'));
      expect(out, contains(file));
      // An explicit flag is kept as an override.
      expect(out, contains('9999'));
      // Nothing else is baked in: no certificate flags, no token.
      expect(out, isNot(contains('--cert')));
      expect(out, isNot(contains('inline-s3cret')));
    });

    test('warns that a service does not inherit token_env', () async {
      writeConfig('node.yaml', '''
hub: wss://hub.example.com:8443
id: web-01
auth:
  principal: svc
  token_env: NODE_TOKEN
''');
      final r = await omnyshell(
        ['service', 'install', 'node', '--dry-run'],
        extra: {'NODE_TOKEN': 'set-here'},
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stderr, contains(r'reads a token from $NODE_TOKEN'));
      expect(r.stdout, isNot(contains('set-here')));
    });

    test('validates the merged settings', () async {
      writeConfig('node.yaml', 'hub: wss://hub.example.com:8443\n');
      final r = await omnyshell(['service', 'install', 'node', '--dry-run']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('--id is required (in node.yaml: id)'));
    });

    test('a broken file stops the install', () async {
      writeConfig('hub.yaml', 'tunnels:\n  port_range: nope\n');
      final r = await omnyshell(['service', 'install', 'hub', '--dry-run']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('tunnels.port_range'));
    });
  });

  group('hub start and node start from config files', () {
    /// Starts `omnyshell <args>` and waits for a stdout line matching
    /// [ready]; the process is killed at tear-down. [onLine] gets every line.
    Future<(Process, RegExpMatch)> start(
      List<String> args,
      RegExp ready, {
      void Function(String line)? onLine,
    }) async {
      final process = await Process.start(Platform.resolvedExecutable, [
        'run',
        'bin/omnyshell.dart',
        ...args,
      ], environment: env());
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      final output = StringBuffer();
      final found = Completer<RegExpMatch>();
      void watch(Stream<List<int>> stream) => stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            output.writeln(line);
            onLine?.call(line);
            final match = ready.firstMatch(line);
            if (match != null && !found.isCompleted) found.complete(match);
          });
      watch(process.stdout);
      watch(process.stderr);
      unawaited(
        process.exitCode.then((code) {
          if (!found.isCompleted) {
            found.completeError(StateError('exited $code:\n$output'));
          }
        }),
      );
      final match = await found.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => throw StateError('not ready:\n$output'),
      );
      return (process, match);
    }

    test('a node connects with a config file; flags override it', () async {
      File(p.join(omnyHome, 'alice.token'))
        ..createSync(recursive: true)
        ..writeAsStringSync('alice-s3cret\n');
      writeConfig('hub.yaml', '''
host: 127.0.0.1
port: 0
tls:
  cert: ${cert('localhost.crt')}
  key: ${cert('localhost.key')}
auth:
  tokens:
    - principal: alice
      roles: [admin]
      token_file: alice.token
''');
      final (_, listening) = await start([
        'hub',
        'start',
      ], RegExp(r'listening on wss://127\.0\.0\.1:(\d+)'));
      final port = listening.group(1);

      writeConfig('node.yaml', '''
hub: wss://127.0.0.1:$port
id: from-file
auth:
  principal: alice
  token_file: alice.token
tls:
  insecure_skip_verify: true
pty_backend: none
profile: profile.yaml
profile_sync: false
''');
      final (_, registered) = await start([
        'node',
        'start',
      ], RegExp(r'Node "([^"]+)" registered'));
      expect(registered.group(1), 'from-file');

      // A flag wins over the file's value.
      final (_, overridden) = await start([
        'node',
        'start',
        '--id',
        'from-flag',
      ], RegExp(r'Node "([^"]+)" registered'));
      expect(overridden.group(1), 'from-flag');
    }, timeout: const Timeout(Duration(minutes: 4)));

    test('the hub applies compression from its file and flags', () async {
      writeConfig('hub.yaml', '''
host: 127.0.0.1
port: 0
tls:
  cert: ${cert('localhost.crt')}
  key: ${cert('localhost.key')}
auth:
  tokens:
    - {principal: node, roles: [node], token: n}
    - {principal: alice, roles: [admin], token: a}
compression: false
''');

      /// Starts the hub with [flags]; returns what it says about compression
      /// and whether a session really gets it.
      Future<(String?, bool)> compressionWith(List<String> flags) async {
        final said = Completer<String?>();
        final (process, listening) = await start(
          ['hub', 'start', ...flags],
          RegExp(r'listening on (wss://127\.0\.0\.1:\d+)'),
          onLine: (line) {
            final match = RegExp(r'Output compression: (\w+)').firstMatch(line);
            if (match != null && !said.isCompleted) {
              said.complete(match.group(1));
            }
          },
        );
        final hubUri = Uri.parse(listening.group(1)!);
        final node = NodeRuntime(
          NodeConfig(
            hubUri: hubUri,
            nodeId: NodeId('n1'),
            credentials: TokenCredentialProvider(principal: 'node', token: 'n'),
            backend: FakeShellBackend(),
            onBadCertificate: (_, _, _) => true,
          ),
        );
        await node.connect();
        final client = ClientRuntime(
          ClientConfig(
            hubUri: hubUri,
            credentials: TokenCredentialProvider(
              principal: 'alice',
              token: 'a',
            ),
            connectionFactory: ioConnectionFactory(
              onBadCertificate: (_, _, _) => true,
            ),
          ),
        );
        await client.connect();
        final session = await client.openSession(nodeId: 'n1', command: 'x');
        final compressed = session.outputCompressed;
        await client.close();
        await node.shutdown();
        process.kill();
        return (
          await said.future.timeout(const Duration(seconds: 10)),
          compressed,
        );
      }

      expect(await compressionWith([]), ('disabled', false));
      expect(await compressionWith(['--compression']), ('enabled', true));
    }, timeout: const Timeout(Duration(minutes: 4)));

    test('hub start names the bad key of its file', () async {
      final file = writeConfig('hub.yaml', 'tls:\n  cetr: x\n');
      final r = await omnyshell(['hub', 'start']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('$file: tls.cetr: unknown key'));
    });

    test('node start --config with a missing file fails', () async {
      final missing = p.join(home.path, 'none.yaml');
      final r = await omnyshell(['node', 'start', '--config', missing]);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('$missing: no such file'));
    });
  });
}
