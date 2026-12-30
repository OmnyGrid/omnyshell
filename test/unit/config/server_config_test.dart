import 'dart:io';

import 'package:omnyshell/src/application/config/server_config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late String configPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('server_config_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    configPath = p.join(dir.path, 'conf', 'hub.yaml');
  });

  ServerFileConfig hub(
    String text, {
    Map<String, String> env = const {},
    bool resolveSecrets = true,
  }) => parseServerConfig(
    ServerRole.hub,
    text,
    path: configPath,
    environment: env,
    resolveSecrets: resolveSecrets,
  );

  ServerFileConfig node(
    String text, {
    Map<String, String> env = const {},
    bool resolveSecrets = true,
  }) => parseServerConfig(
    ServerRole.node,
    text,
    path: p.join(dir.path, 'conf', 'node.yaml'),
    environment: env,
    resolveSecrets: resolveSecrets,
  );

  /// Expects [parse] to fail with a message containing every [parts].
  void fails(Object? Function() parse, List<String> parts) => expect(
    parse,
    throwsA(
      isA<ServerConfigException>().having(
        (e) => e.message,
        'message',
        allOf([for (final part in parts) contains(part)]),
      ),
    ),
  );

  group('ServerRole', () {
    test('file names, variables and parsing', () {
      expect(ServerRole.hub.fileName, 'hub.yaml');
      expect(ServerRole.node.environmentVariable, 'OMNYSHELL_NODE_CONFIG');
      expect(ServerRole.tryParse('node'), ServerRole.node);
      expect(ServerRole.tryParse('nope'), isNull);
      expect(ServerRole.tryParse(null), isNull);
    });
  });

  group('lookupServerConfig', () {
    late String home;
    late String defaultPath;

    setUp(() {
      home = p.join(dir.path, 'home');
      defaultPath = p.join(home, '.omnyshell', 'hub.yaml');
    });

    test('no file anywhere: flags only', () {
      final found = lookupServerConfig(
        ServerRole.hub,
        environment: const {},
        home: home,
      );
      expect(found.path, isNull);
      expect(found.source, isNull);
      expect(found.explicit, isFalse);
      expect(found.steps.map((s) => s.label), [
        '--config',
        r'$OMNYSHELL_HUB_CONFIG',
        ServerConfigLookup.defaultLabel,
      ]);
      expect(found.steps.last.path, defaultPath);
      expect(found.steps.last.exists, isFalse);
    });

    test('the default file is used when it exists', () {
      File(defaultPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('port: 1\n');
      final found = lookupServerConfig(
        ServerRole.hub,
        environment: const {},
        home: home,
      );
      expect(found.path, defaultPath);
      expect(found.source, ServerConfigLookup.defaultLabel);
      expect(found.explicit, isFalse);
    });

    test('OMNYSHELL_HOME places the default file', () {
      final found = lookupServerConfig(
        ServerRole.node,
        environment: {'OMNYSHELL_HOME': home},
      );
      expect(found.steps.last.path, p.join(home, '.omnyshell', 'node.yaml'));
    });

    test('the variable wins over the default, even when missing', () {
      File(defaultPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('');
      final named = p.join(dir.path, 'named.yaml');
      final found = lookupServerConfig(
        ServerRole.hub,
        environment: {'OMNYSHELL_HUB_CONFIG': named},
        home: home,
      );
      expect(found.path, named);
      expect(found.source, r'$OMNYSHELL_HUB_CONFIG');
      expect(found.explicit, isTrue);
    });

    test('--config wins over everything, as an absolute path', () {
      final found = lookupServerConfig(
        ServerRole.hub,
        explicit: 'relative/hub.yaml',
        environment: {'OMNYSHELL_HUB_CONFIG': '/elsewhere/hub.yaml'},
        home: home,
      );
      expect(found.path, p.normalize(p.absolute('relative/hub.yaml')));
      expect(found.source, '--config');
      expect(found.explicit, isTrue);
      // Every step is still reported, for `config path`.
      expect(found.steps[1].path, '/elsewhere/hub.yaml');
    });

    test('an empty --config or variable is ignored', () {
      final found = lookupServerConfig(
        ServerRole.hub,
        explicit: '',
        environment: {'OMNYSHELL_HUB_CONFIG': ''},
        home: home,
      );
      expect(found.path, isNull);
      expect(found.steps.first.path, isNull);
    });
  });

  group('hub file', () {
    test('every key maps to its start flag; paths are resolved', () {
      File(p.join(dir.path, 'conf', 'admin.token'))
        ..createSync(recursive: true)
        ..writeAsStringSync('from-file\n');
      final config = hub(
        '''
host: 127.0.0.1
port: 9443
tls:
  cert: certs/server.crt
  key: /abs/server.key
auth:
  authorized_keys: ../authorized_keys
  tokens:
    - principal: alice
      roles: [admin, ops]
      token: inline-secret
    - principal: bob
      roles: dev, ops
      token_env: BOB_TOKEN
    - principal: carol
      token_file: admin.token
tunnels:
  port_range: 20000-20100
  public_host: tunnels.example.com
  tls_dir: tls
  cache:
    max_per_tunnel: 16MiB
    max_total: 0
compression: false
ai_config: ai.yaml
''',
        env: {'BOB_TOKEN': ' bob-secret '},
      );
      final conf = p.join(dir.path, 'conf');
      expect(config.role, ServerRole.hub);
      expect(config.values, {
        'host': '127.0.0.1',
        'port': '9443',
        'cert': p.join(conf, 'certs', 'server.crt'),
        'key': '/abs/server.key',
        'authorized-keys': p.join(dir.path, 'authorized_keys'),
        'tunnel-port-range': '20000-20100',
        'tunnel-public-host': 'tunnels.example.com',
        'tunnel-tls-dir': p.join(conf, 'tls'),
        'tunnel-cache-max-per-tunnel': '16MiB',
        'tunnel-cache-max-total': '0',
        'no-compression': true,
        'ai-config': p.join(conf, 'ai.yaml'),
      });
      expect(
        [
          for (final g in config.grants)
            '${g.principal}:${g.token}:${(g.roles.toList()..sort()).join(',')}',
        ],
        [
          'alice:inline-secret:admin,ops',
          'bob:bob-secret:dev,ops',
          'carol:from-file:',
        ],
      );
      expect(config.secretSources, {
        'grant-token:0': 'inline',
        'grant-token:1': 'env BOB_TOKEN',
        'grant-token:2': 'file ${p.join(conf, 'admin.token')}',
      });
      expect(config.secretsResolved, isTrue);
      expect(config.has('grant-token'), isTrue);
      expect(config.has('tls-dir'), isFalse);
      expect(config.has('port'), isTrue);
    });

    test('a ~ path is under the home directory', () {
      final config = hub('tls:\n  dir: ~/certs\n');
      final home = Platform.environment['HOME'];
      if (home == null) return;
      expect(config.values['tls-dir'], p.join(home, 'certs'));
    });

    test('an empty file sets nothing', () {
      final config = hub('');
      expect(config.values, isEmpty);
      expect(config.grants, isEmpty);
      expect(config.has('grant-token'), isFalse);
    });

    test('without resolving secrets, sources are checked, not read', () {
      final config = hub('''
auth:
  tokens:
    - {principal: a, token_env: UNSET_VAR}
    - {principal: b, token_file: missing.token}
''', resolveSecrets: false);
      expect(config.secretsResolved, isFalse);
      expect(config.grants.map((g) => g.token), [
        '<env UNSET_VAR>',
        '<file ${p.join(dir.path, 'conf', 'missing.token')}>',
      ]);
    });

    group('rejects', () {
      test('an unknown key, naming it and the expected ones', () {
        fails(() => hub('prot: 1\n'), ['prot', 'unknown key', 'port']);
        fails(() => hub('tunnels:\n  port_rnage: 1-2\n'), [
          'tunnels.port_rnage',
          'unknown key',
        ]);
        fails(() => hub('tunnels:\n  cache:\n    max: 1\n'), [
          'tunnels.cache.max',
        ]);
      });

      test('values of the wrong shape', () {
        fails(() => hub('- a\n- b\n'), ['(top level)', 'expected a map']);
        fails(() => hub('tls: yes\n'), ['tls', 'expected a map']);
        fails(() => hub('host: [a]\n'), ['host', 'expected a value']);
        fails(() => hub('auth:\n  tokens: {a: 1}\n'), ['auth.tokens']);
        fails(() => hub('port: http\n'), ['port', 'port number']);
        fails(() => hub('port: 70000\n'), ['port']);
        fails(() => hub('tunnels:\n  port_range: lots\n'), [
          'tunnels.port_range',
          'lots',
        ]);
        fails(() => hub('tunnels:\n  cache:\n    max_total: huge\n'), [
          'tunnels.cache.max_total',
          'size',
        ]);
        fails(() => hub('a: [\n'), ['not valid YAML']);
        // The line is given, never the text (which could hold a token).
        fails(() => hub('host: a\nport: 1\nport: 2\n'), [
          'not valid YAML (line 3)',
        ]);
      });

      test('a token grant without a principal or a token', () {
        fails(() => hub('auth:\n  tokens:\n    - token: x\n'), [
          'auth.tokens[0].principal',
          'required',
        ]);
        fails(() => hub('auth:\n  tokens:\n    - principal: a\n'), [
          'auth.tokens[0]',
          'token, token_env, token_file',
        ]);
        fails(
          () => hub(
            'auth:\n  tokens:\n    - {principal: a, roles: {x: 1}, '
            'token: t}\n',
          ),
          ['auth.tokens[0].roles', 'list'],
        );
      });

      test('two token sources, or one that cannot be read', () {
        fails(
          () => hub(
            'auth:\n  tokens:\n    - {principal: a, token: x, token_env: Y}\n',
          ),
          ['auth.tokens[0]', 'only one of token, token_env'],
        );
        fails(
          () =>
              hub('auth:\n  tokens:\n    - {principal: a, token_env: NOPE}\n'),
          ['auth.tokens[0].token_env', 'NOPE is not set'],
        );
        fails(
          () => hub(
            'auth:\n  tokens:\n    - {principal: a, token_file: none.token}\n',
          ),
          ['auth.tokens[0].token_file', 'cannot read'],
        );
        File(p.join(dir.path, 'conf', 'empty.token'))
          ..createSync(recursive: true)
          ..writeAsStringSync('  \n');
        fails(
          () => hub(
            'auth:\n  tokens:\n    - {principal: a, token_file: empty.token}\n',
          ),
          ['empty.token is empty'],
        );
      });
    });
  });

  group('node file', () {
    test('every key maps to its start flag', () {
      final config = node(
        '''
hub: wss://hub.example.com:8443
id: web-01
name: Web 01
labels:
  env: prod
  tier: 2
auth:
  principal: svc
  token_env: NODE_TOKEN
tls:
  ca: ca.crt
  insecure_skip_verify: true
shell: /bin/zsh
pty_backend: none
profile: profile.yaml
profile_sync: false
''',
        env: {'NODE_TOKEN': 'n0de'},
      );
      final conf = p.join(dir.path, 'conf');
      expect(config.values, {
        'hub': 'wss://hub.example.com:8443',
        'id': 'web-01',
        'name': 'Web 01',
        'label': ['env=prod', 'tier=2'],
        'principal': 'svc',
        'token': 'n0de',
        'ca': p.join(conf, 'ca.crt'),
        'insecure-skip-verify': true,
        'shell': '/bin/zsh',
        'pty-backend': 'none',
        'profile': p.join(conf, 'profile.yaml'),
        'no-profile-sync': true,
      });
      expect(config.secretSources, {'token': 'env NODE_TOKEN'});
      expect(config.grants, isEmpty);
    });

    test('numbers keep their written text', () {
      final config = node(
        'id: 007\nname: 1.10\nlabels:\n  version: 1.10\n  build: 0042\n'
        '  empty:\n',
      );
      expect(config.values['id'], '007');
      expect(config.values['name'], '1.10');
      // A label with no value is left out.
      expect(config.values['label'], ['version=1.10', 'build=0042']);
    });

    test('a key file instead of a token', () {
      final config = node('auth:\n  principal: svc\n  key_file: node.key\n');
      expect(config.values['key'], p.join(dir.path, 'conf', 'node.key'));
      expect(config.values.containsKey('token'), isFalse);
      expect(config.secretSources, isEmpty);
    });

    test('profile_sync: true leaves syncing on', () {
      expect(node('profile_sync: true\n').values['no-profile-sync'], false);
    });

    group('rejects', () {
      test('a token and a key file together', () {
        fails(() => node('auth:\n  token: t\n  key_file: k\n'), [
          'auth',
          'only one of token, key_file',
        ]);
      });

      test('a Hub URL that is not ws:// or wss://', () {
        fails(() => node('hub: https://hub:8443\n'), ['hub', 'wss://']);
      });

      test('an unknown pty backend or a non-bool', () {
        fails(() => node('pty_backend: tmux\n'), ['pty_backend', 'script']);
        fails(() => node('profile_sync: maybe\n'), ['profile_sync', 'true']);
        fails(() => node('tls:\n  insecure_skip_verify: 1\n'), [
          'tls.insecure_skip_verify',
        ]);
      });

      test('a hub-only key', () {
        fails(() => node('port: 1\n'), ['port', 'unknown key']);
      });
    });
  });

  test('hub compression: true leaves it on; a non-bool is rejected', () {
    expect(hub('compression: true\n').values['no-compression'], false);
    expect(
      () => hub('compression: gzip\n'),
      throwsA(
        isA<ServerConfigException>().having(
          (e) => '$e',
          'message',
          contains('compression'),
        ),
      ),
    );
  });

  group('serverConfigKeys', () {
    test('cover every flag a file can set', () {
      final hubFlags = serverConfigKeys(ServerRole.hub).map((k) => k.flag);
      expect(hubFlags, containsAll(['host', 'grant-token', 'ai-config']));
      final nodeFlags = serverConfigKeys(ServerRole.node).map((k) => k.flag);
      expect(nodeFlags, containsAll(['token', 'no-profile-sync', 'label']));
    });
  });

  group('serverConfigTemplate', () {
    test('the hub starter shows the default of compression', () {
      // Commented out, so the line says what applies without it.
      final starter = serverConfigTemplate(ServerRole.hub);
      expect(starter, contains('\n# compression: true\n'));
      expect(hub('auth: {}\n').values, isNot(contains('no-compression')));
    });

    test('the starters parse, with and without values', () {
      for (final role in ServerRole.values) {
        expect(
          () => parseServerConfig(
            role,
            serverConfigTemplate(role),
            path: configPath,
            resolveSecrets: false,
          ),
          returnsNormally,
          reason: role.name,
        );
      }
      final hubConfig = parseServerConfig(
        ServerRole.hub,
        serverConfigTemplate(
          ServerRole.hub,
          values: {'host': '127.0.0.1', 'port': '9000', 'tls.dir': '/tls'},
        ),
        path: configPath,
        resolveSecrets: false,
      );
      expect(hubConfig.values['host'], '127.0.0.1');
      expect(hubConfig.values['port'], '9000');
      expect(hubConfig.values['tls-dir'], '/tls');
      expect(hubConfig.grants.single.principal, 'admin');
      expect(hubConfig.secretSources['grant-token:0'], startsWith('file '));

      final nodeConfig = parseServerConfig(
        ServerRole.node,
        serverConfigTemplate(
          ServerRole.node,
          values: {
            'hub': 'wss://h:1',
            'id': 'n1',
            'name': 'N 1',
            'auth.principal': 'svc',
          },
        ),
        path: configPath,
        resolveSecrets: false,
      );
      expect(nodeConfig.values['hub'], 'wss://h:1');
      expect(nodeConfig.values['id'], 'n1');
      expect(nodeConfig.values['name'], 'N 1');
      expect(nodeConfig.values['principal'], 'svc');
    });

    test('unset placeholders stay commented out', () {
      final config = parseServerConfig(
        ServerRole.node,
        serverConfigTemplate(ServerRole.node),
        path: configPath,
        resolveSecrets: false,
      );
      expect(config.values.keys, isNot(contains('hub')));
      expect(config.values.keys, isNot(contains('id')));
      expect(config.values.keys, isNot(contains('name')));
    });

    test('given values read back exactly', () {
      final config = parseServerConfig(
        ServerRole.node,
        serverConfigTemplate(
          ServerRole.node,
          values: {'id': '0123', 'name': 'Web #2 "x"', 'hub': 'wss://h:1'},
        ),
        path: configPath,
        resolveSecrets: false,
      );
      expect(config.values['id'], '0123');
      expect(config.values['name'], 'Web #2 "x"');
    });
  });

  group('renderServerConfig', () {
    test('a hub file reads back as the values it was rendered from', () {
      final values = <String, Object>{
        'host': '127.0.0.1',
        'port': '9443',
        'cert': '/etc/certs/server.crt',
        'key': '/etc/certs/server.key',
        'authorized-keys': '/etc/omny/authorized_keys',
        'tunnel-port-range': '20000-20100',
        'tunnel-public-host': 'tunnels.example.com',
        'tunnel-tls-dir': '/etc/tunnels',
        'tunnel-cache-max-per-tunnel': '16MiB',
        'tunnel-cache-max-total': '0',
        'no-compression': true,
        'ai-config': '/etc/omny/ai.yaml',
      };
      final text = renderServerConfig(
        ServerRole.hub,
        values,
        grants: [
          (
            principal: 'alice',
            roles: {'admin', 'ops'},
            token: (key: 'token', value: 'in"line #1'),
          ),
          (
            principal: 'bob',
            roles: <String>{},
            token: (key: 'token_env', value: 'BOB_TOKEN'),
          ),
        ],
        header: ['generated', ''],
      );
      expect(text, startsWith('# generated\n#\n\n'));
      final config = hub(text, env: {'BOB_TOKEN': 'b'});
      expect(config.values, values);
      expect(
        [for (final g in config.grants) '${g.principal}:${g.token}'],
        ['alice:in"line #1', 'bob:b'],
      );
      expect(config.grants.first.roles, {'admin', 'ops'});
    });

    test('a node file reads back, labels and flags included', () {
      final values = <String, Object>{
        'hub': 'wss://hub.example.com:8443',
        'id': '007',
        'name': 'Web #2: "edge"',
        'label': ['env=prod', 'note=a, b', 'version=1.10'],
        'principal': 'svc',
        'ca': '/etc/ca.crt',
        'insecure-skip-verify': true,
        'shell': '/bin/zsh',
        'pty-backend': 'none',
        'profile': '/etc/profile.yaml',
        'no-profile-sync': true,
      };
      final text = renderServerConfig(
        ServerRole.node,
        values,
        nodeToken: (key: 'token_file', value: 'node.token'),
      );
      File(p.join(dir.path, 'conf', 'node.token'))
        ..createSync(recursive: true)
        ..writeAsStringSync('n\n');
      final config = node(text);
      expect(config.values, {...values, 'token': 'n'});
    });

    test('built-in defaults, empty values and false are left out', () {
      final text = renderServerConfig(ServerRole.hub, {
        'host': '0.0.0.0',
        'port': '8443',
        'tunnel-cache-max-total': '128MiB',
        'tls-dir': '/tls',
        'no-compression': false,
        'ai-config': '',
      });
      expect(text, isNot(contains('compression')));
      expect(text, isNot(contains('host')));
      expect(text, isNot(contains('port')));
      expect(text, isNot(contains('tunnels')));
      expect(text, isNot(contains('ai_config')));
      expect(hub(text).values, {'tls-dir': '/tls'});
      final nodeText = renderServerConfig(ServerRole.node, {
        'hub': 'wss://127.0.0.1:8443',
        'pty-backend': 'script',
        'insecure-skip-verify': false,
        'id': 'n1',
      });
      expect(node(nodeText).values, {'id': 'n1'});
    });

    test('an odd port is quoted, so the parser reports it', () {
      final text = renderServerConfig(ServerRole.hub, {'port': 'http'});
      expect(text, contains('port: "http"'));
      fails(() => hub(text), ['port']);
    });

    test('a node key file goes under auth', () {
      final text = renderServerConfig(ServerRole.node, {
        'principal': 'svc',
        'key': '/etc/node.key',
      });
      expect(node(text).values, {'principal': 'svc', 'key': '/etc/node.key'});
    });

    test('nothing to say renders an empty (valid) file', () {
      expect(renderServerConfig(ServerRole.node, const {}), isEmpty);
      expect(node('').values, isEmpty);
    });
  });

  group('files on disk', () {
    test('loadServerConfig reports a missing file', () {
      fails(
        () => loadServerConfig(ServerRole.hub, p.join(dir.path, 'none.yaml')),
        ['no such file'],
      );
    });

    test('an inline token in a file others can read is warned about', () {
      final file = p.join(dir.path, 'hub.yaml');
      File(
        file,
      ).writeAsStringSync('auth:\n  tokens:\n    - {principal: a, token: t}\n');
      Process.runSync('chmod', ['644', file]);
      expect(
        loadServerConfig(ServerRole.hub, file).warnings.single,
        contains('chmod 600'),
      );
      Process.runSync('chmod', ['600', file]);
      expect(loadServerConfig(ServerRole.hub, file).warnings, isEmpty);
    }, testOn: '!windows');

    test('writePrivateFile creates a 600 file and its directory', () {
      final file = p.join(dir.path, 'deep', 'er', 'admin.token');
      writePrivateFile(file, 'secret\n');
      expect(File(file).readAsStringSync(), 'secret\n');
      expect(File(file).statSync().modeString(), 'rw-------');
      // The directory it made is private too, and no staging is left.
      expect(File(p.dirname(file)).statSync().modeString(), 'rwx------');
      expect(Directory(p.dirname(file)).listSync(), hasLength(1));
      // Replacing keeps the restriction.
      writePrivateFile(file, 'other\n');
      expect(File(file).readAsStringSync(), 'other\n');
      expect(File(file).statSync().modeString(), 'rw-------');
    }, testOn: '!windows');

    test('generateServerToken is 64 random hex digits', () {
      final a = generateServerToken();
      expect(a, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(generateServerToken(), isNot(a));
    });
  });
}
