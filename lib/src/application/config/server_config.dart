/// Configuration files for `omnyshell hub start` and `omnyshell node start`.
///
/// Each role reads one YAML file, `hub.yaml` or `node.yaml` in the OmnyShell
/// home (see [lookupServerConfig]), holding the same settings as the start
/// flags. A file is parsed into [ServerFileConfig.values], keyed by the flag
/// each setting replaces, so the CLI can merge it under its flags: built-in
/// default < file < flag.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:tcp_tunnel/tcp_tunnel.dart' show PortRange;
import 'package:yaml/yaml.dart';

import '../../shared/utils/omnyshell_home.dart';
import '../../shared/utils/units.dart';

/// The server roles that read a configuration file.
enum ServerRole {
  hub,
  node;

  /// The default file name in the OmnyShell home (`hub.yaml`, `node.yaml`).
  String get fileName => '$name.yaml';

  /// The environment variable naming the file (`OMNYSHELL_HUB_CONFIG`, …).
  String get environmentVariable => 'OMNYSHELL_${name.toUpperCase()}_CONFIG';

  /// The role named [name] (`hub` or `node`), or `null`.
  static ServerRole? tryParse(String? name) {
    for (final role in values) {
      if (role.name == name) return role;
    }
    return null;
  }
}

/// A configuration file that cannot be used: unreadable, not YAML, an unknown
/// key, a wrong type, or a secret that cannot be read.
class ServerConfigException implements Exception {
  ServerConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One place [lookupServerConfig] looks, in order.
class ServerConfigLookupStep {
  ServerConfigLookupStep(this.label, this.path, {required this.exists});

  /// What the step is (`--config`, `$OMNYSHELL_HUB_CONFIG`, the default).
  final String label;

  /// The file it names, or `null` when the step does not apply.
  final String? path;

  /// Whether that file exists.
  final bool exists;
}

/// Where a role's configuration file was found.
class ServerConfigLookup {
  ServerConfigLookup({
    required this.role,
    required this.steps,
    required this.path,
    required this.source,
  });

  final ServerRole role;

  /// Every step, in order, for `omnyshell config path`.
  final List<ServerConfigLookupStep> steps;

  /// The file to read, or `null` when there is none (flags only).
  final String? path;

  /// The label of the step that chose [path], or `null`.
  final String? source;

  /// Whether [path] was named explicitly (`--config` or the variable): it
  /// must then exist, where a missing default file just means "flags only".
  bool get explicit => source != null && source != defaultLabel;

  /// The label of the default-location step.
  static const defaultLabel = 'default location';
}

/// Finds [role]'s configuration file: [explicit] (`--config`), else the
/// role's environment variable ([ServerRole.environmentVariable]), else
/// `<OmnyShell home>/<role>.yaml` when it exists.
///
/// An explicit or variable-named file is chosen even when missing, so the
/// caller reports it; a missing default file yields no path (flags only,
/// as before configuration files existed). [home] overrides the OmnyShell
/// home's base directory (as `OMNYSHELL_HOME` does).
ServerConfigLookup lookupServerConfig(
  ServerRole role, {
  String? explicit,
  Map<String, String>? environment,
  String? home,
}) {
  final env = environment ?? Platform.environment;
  bool exists(String path) => File(path).existsSync();
  String absolute(String path) => p.normalize(p.absolute(expandUserHome(path)));

  final steps = <ServerConfigLookupStep>[];
  String? path;
  String? source;
  void consider(String label, String? candidate, {required bool mustUse}) {
    final resolved = candidate == null || candidate.isEmpty
        ? null
        : absolute(candidate);
    final found = resolved != null && exists(resolved);
    steps.add(ServerConfigLookupStep(label, resolved, exists: found));
    if (path == null && resolved != null && (mustUse || found)) {
      path = resolved;
      source = label;
    }
  }

  consider('--config', explicit, mustUse: true);
  consider(
    '\$${role.environmentVariable}',
    env[role.environmentVariable],
    mustUse: true,
  );
  consider(
    ServerConfigLookup.defaultLabel,
    omnyshellPath([role.fileName], home: home ?? env['OMNYSHELL_HOME']),
    mustUse: false,
  );
  return ServerConfigLookup(
    role: role,
    steps: steps,
    path: path,
    source: source,
  );
}

/// A hub `auth.tokens` entry: [token] grants [principal] the [roles].
class HubTokenGrant {
  HubTokenGrant({
    required this.principal,
    required this.token,
    required this.roles,
  });

  final String principal;

  /// The token; a placeholder when secrets were not read (see
  /// [ServerFileConfig.secretsResolved]).
  final String token;
  final Set<String> roles;
}

/// One setting of a configuration file, for `omnyshell config show`.
class ServerConfigKey {
  const ServerConfigKey(this.yamlKey, this.flag, {this.defaultText});

  /// The dotted YAML key (`tunnels.port_range`).
  final String yamlKey;

  /// The start flag it replaces (`tunnel-port-range`).
  final String flag;

  /// The built-in default, when there is one.
  final String? defaultText;
}

/// Every setting of [role]'s file, in file order.
List<ServerConfigKey> serverConfigKeys(ServerRole role) => switch (role) {
  ServerRole.hub => const [
    ServerConfigKey('host', 'host', defaultText: '0.0.0.0'),
    ServerConfigKey('port', 'port', defaultText: '8443'),
    ServerConfigKey('tls.dir', 'tls-dir'),
    ServerConfigKey('tls.cert', 'cert'),
    ServerConfigKey('tls.key', 'key'),
    ServerConfigKey('auth.authorized_keys', 'authorized-keys'),
    ServerConfigKey('auth.tokens', 'grant-token'),
    ServerConfigKey('tunnels.port_range', 'tunnel-port-range'),
    ServerConfigKey('tunnels.public_host', 'tunnel-public-host'),
    ServerConfigKey('tunnels.tls_dir', 'tunnel-tls-dir'),
    ServerConfigKey(
      'tunnels.cache.max_per_tunnel',
      'tunnel-cache-max-per-tunnel',
      defaultText: '32MiB',
    ),
    ServerConfigKey(
      'tunnels.cache.max_total',
      'tunnel-cache-max-total',
      defaultText: '128MiB',
    ),
    ServerConfigKey('compression', 'no-compression', defaultText: 'true'),
    ServerConfigKey('ai_config', 'ai-config'),
  ],
  ServerRole.node => const [
    ServerConfigKey('hub', 'hub', defaultText: 'wss://127.0.0.1:8443'),
    ServerConfigKey('id', 'id'),
    ServerConfigKey('name', 'name'),
    ServerConfigKey('labels', 'label'),
    ServerConfigKey('auth.principal', 'principal'),
    ServerConfigKey('auth.token', 'token'),
    ServerConfigKey('auth.key_file', 'key'),
    ServerConfigKey('tls.ca', 'ca'),
    ServerConfigKey(
      'tls.insecure_skip_verify',
      'insecure-skip-verify',
      defaultText: 'false',
    ),
    ServerConfigKey('shell', 'shell'),
    ServerConfigKey('pty_backend', 'pty-backend', defaultText: 'script'),
    ServerConfigKey('profile', 'profile'),
    ServerConfigKey('profile_sync', 'no-profile-sync', defaultText: 'true'),
  ],
};

/// A parsed configuration file.
class ServerFileConfig {
  ServerFileConfig._({
    required this.role,
    required this.path,
    required this.values,
    required this.grants,
    required this.secretSources,
    required this.secretsResolved,
    required this.warnings,
  });

  final ServerRole role;

  /// The file it was read from.
  final String path;

  /// The settings, keyed by the start flag each replaces: a `String`, a
  /// `List<String>` (`label` as `key=value`), or a `bool` for flags.
  /// Paths are absolute.
  final Map<String, Object> values;

  /// A hub's `auth.tokens` (`--grant-token`); empty for a node.
  final List<HubTokenGrant> grants;

  /// Where each secret comes from, by flag (`token`, `grant-token:<n>`):
  /// "inline", "env NAME" or "file PATH". For `config show`.
  final Map<String, String> secretSources;

  /// Whether secret values were read; when not, they hold placeholders.
  final bool secretsResolved;

  /// Problems that do not stop the file being used (e.g. an inline token in
  /// a file others can read).
  final List<String> warnings;

  /// Whether the file sets a value for [flag].
  bool has(String flag) =>
      flag == 'grant-token' ? grants.isNotEmpty : values.containsKey(flag);
}

/// Reads and parses [role]'s file at [path] (see [parseServerConfig]),
/// adding a warning when it holds an inline secret and other users can read
/// it.
ServerFileConfig loadServerConfig(
  ServerRole role,
  String path, {
  Map<String, String>? environment,
  bool resolveSecrets = true,
}) {
  final file = File(path);
  if (!file.existsSync()) {
    throw ServerConfigException('$path: no such file');
  }
  final String text;
  try {
    text = file.readAsStringSync();
  } on FileSystemException catch (e) {
    throw ServerConfigException('$path: cannot read (${e.message})');
  }
  final config = parseServerConfig(
    role,
    text,
    path: path,
    environment: environment,
    resolveSecrets: resolveSecrets,
  );
  if (config.secretSources.values.contains('inline') &&
      _readableByOthers(file)) {
    config.warnings.add(
      '$path holds a token and other users can read it; '
      'run `chmod 600 $path`.',
    );
  }
  return config;
}

/// Whether users other than the owner may read [file] (POSIX; never on
/// Windows, where the mode bits do not apply).
bool _readableByOthers(File file) {
  if (Platform.isWindows) return false;
  // Group and other read bits (0o044).
  return file.statSync().mode & 0x24 != 0;
}

/// Parses [role]'s configuration [text], read from [path] (relative paths in
/// it resolve against that file's directory).
///
/// Every key is checked: an unknown key, a wrong type or an invalid value
/// throws a [ServerConfigException] naming the key. With [resolveSecrets],
/// tokens are read from the environment ([environment]) or their files;
/// without, each secret's source is still checked for shape and its value
/// is a placeholder (for `config show` and service installs, where the
/// variables may differ).
ServerFileConfig parseServerConfig(
  ServerRole role,
  String text, {
  required String path,
  Map<String, String>? environment,
  bool resolveSecrets = true,
}) {
  final YamlNode root;
  try {
    root = loadYamlNode(text);
  } on YamlException catch (e) {
    // The line only: the excerpt `toString` adds could show an inline token.
    final line = e.span == null ? '' : ' (line ${e.span!.start.line + 1})';
    throw ServerConfigException('$path: not valid YAML$line: ${e.message}');
  }
  final parser = _Parser(
    path: path,
    environment: environment ?? Platform.environment,
    resolveSecrets: resolveSecrets,
  );
  switch (role) {
    case ServerRole.hub:
      parser.parseHub(root);
    case ServerRole.node:
      parser.parseNode(root);
  }
  return ServerFileConfig._(
    role: role,
    path: path,
    values: parser.values,
    grants: parser.grants,
    secretSources: parser.secretSources,
    secretsResolved: resolveSecrets,
    warnings: [],
  );
}

/// Walks one file's YAML, filling [values], [grants] and [secretSources].
class _Parser {
  _Parser({
    required this.path,
    required this.environment,
    required this.resolveSecrets,
  });

  final String path;
  final Map<String, String> environment;
  final bool resolveSecrets;

  final values = <String, Object>{};
  final grants = <HubTokenGrant>[];
  final secretSources = <String, String>{};

  Never fail(String key, String message) =>
      throw ServerConfigException('$path: $key: $message');

  String join(String prefix, Object? key) =>
      prefix.isEmpty ? '$key' : '$prefix.$key';

  /// [node] as a map (`null` = empty), its keys checked against [allowed].
  /// Its values are [plain]: a key with no value is left out.
  Map<String, Object?> map(
    Object? node,
    String key, [
    Set<String> allowed = const {},
  ]) {
    if (node == null || (node is YamlScalar && node.value == null)) return {};
    if (node is! YamlMap) {
      fail(key.isEmpty ? '(top level)' : key, 'expected a map');
    }
    final out = <String, Object?>{};
    for (final entry in node.nodes.entries) {
      final name = '${(entry.key as YamlNode).value}';
      if (allowed.isNotEmpty && !allowed.contains(name)) {
        fail(
          join(key, name),
          'unknown key (expected one of ${allowed.join(', ')})',
        );
      }
      final value = plain(entry.value);
      if (value != null) out[name] = value;
    }
    return out;
  }

  /// A YAML [node] as the parser reads it: a string, a `bool` or `null`
  /// as is; a number as written (`007` stays `007`, `1.10` stays `1.10`,
  /// where the parsed number would lose that); a map or list as its node.
  static Object? plain(YamlNode node) {
    if (node is! YamlScalar) return node;
    final value = node.value;
    return value is num ? node.span.text.trim() : value;
  }

  /// A scalar at [key] as a trimmed string, or `null` when absent or empty.
  String? string(Map<String, Object?> m, String name, String prefix) {
    final v = m[name];
    if (v == null) return null;
    if (v is Map || v is List) fail(join(prefix, name), 'expected a value');
    final s = '$v'.trim();
    return s.isEmpty ? null : s;
  }

  bool? boolean(Map<String, Object?> m, String name, String prefix) {
    final v = m[name];
    if (v == null) return null;
    if (v is bool) return v;
    fail(join(prefix, name), 'expected true or false');
  }

  /// A path at [key]: `~` expanded, relative to the file's directory.
  String? pathValue(Map<String, Object?> m, String name, String prefix) {
    final s = string(m, name, prefix);
    if (s == null) return null;
    final expanded = expandUserHome(s);
    return p.normalize(
      p.isAbsolute(expanded)
          ? expanded
          : p.join(p.dirname(p.absolute(path)), expanded),
    );
  }

  void set(String flag, Object? value) {
    if (value != null) values[flag] = value;
  }

  /// Reads a secret given as exactly one of `token`, `token_env` or
  /// `token_file` (plus [extra] alternatives, e.g. a node's `key_file`) in
  /// [m]; records its source under [sourceKey]. Returns the token (or a
  /// placeholder when secrets are not resolved), or `null` when none is set.
  String? secret(
    Map<String, Object?> m,
    String prefix,
    String sourceKey, {
    Set<String> extra = const {},
  }) {
    final given = [
      for (final k in ['token', 'token_env', 'token_file', ...extra])
        if (m[k] != null) k,
    ];
    if (given.length > 1) {
      fail(prefix, 'set only one of ${given.join(', ')}');
    }
    if (given.isEmpty || extra.contains(given.single)) return null;
    final key = join(prefix, given.single);
    switch (given.single) {
      case 'token':
        secretSources[sourceKey] = 'inline';
        return string(m, 'token', prefix) ?? fail(key, 'empty');
      case 'token_env':
        final name = string(m, 'token_env', prefix) ?? fail(key, 'empty');
        secretSources[sourceKey] = 'env $name';
        if (!resolveSecrets) return '<env $name>';
        final value = environment[name]?.trim() ?? '';
        if (value.isEmpty) fail(key, 'environment variable $name is not set');
        return value;
      default: // token_file
        final file = pathValue(m, 'token_file', prefix) ?? fail(key, 'empty');
        secretSources[sourceKey] = 'file $file';
        if (!resolveSecrets) return '<file $file>';
        try {
          final value = File(file).readAsStringSync().trim();
          if (value.isEmpty) fail(key, '$file is empty');
          return value;
        } on FileSystemException catch (e) {
          fail(key, 'cannot read $file (${e.osError?.message ?? e.message})');
        }
    }
  }

  void parseHub(YamlNode document) {
    const top = {
      'host',
      'port',
      'tls',
      'auth',
      'tunnels',
      'compression',
      'ai_config',
    };
    final root = map(document, '', top);
    set('host', string(root, 'host', ''));
    if (root['port'] != null) {
      final port = int.tryParse('${root['port']}');
      if (port == null || port < 0 || port > 65535) {
        fail('port', 'expected a port number (0-65535)');
      }
      set('port', '$port');
    }

    final tls = map(root['tls'], 'tls', {'dir', 'cert', 'key'});
    set('tls-dir', pathValue(tls, 'dir', 'tls'));
    set('cert', pathValue(tls, 'cert', 'tls'));
    set('key', pathValue(tls, 'key', 'tls'));

    final auth = map(root['auth'], 'auth', {'authorized_keys', 'tokens'});
    set('authorized-keys', pathValue(auth, 'authorized_keys', 'auth'));
    final tokens = auth['tokens'];
    if (tokens != null) {
      if (tokens is! YamlList) fail('auth.tokens', 'expected a list');
      for (var i = 0; i < tokens.length; i++) {
        final prefix = 'auth.tokens[$i]';
        final entry = map(tokens.nodes[i], prefix, {
          'principal',
          'roles',
          'token',
          'token_env',
          'token_file',
        });
        final principal =
            string(entry, 'principal', prefix) ??
            fail('$prefix.principal', 'required');
        final token =
            secret(entry, prefix, 'grant-token:$i') ??
            fail(prefix, 'set one of token, token_env, token_file');
        final rolesRaw = entry['roles'];
        final roles = switch (rolesRaw) {
          null => <String>{},
          final List<Object?> list => {
            for (final r in list)
              if ('$r'.trim().isNotEmpty) '$r'.trim(),
          },
          final Map<Object?, Object?> _ => fail(
            '$prefix.roles',
            'expected a list',
          ),
          final Object one => {
            for (final r in '$one'.split(','))
              if (r.trim().isNotEmpty) r.trim(),
          },
        };
        grants.add(
          HubTokenGrant(principal: principal, token: token, roles: roles),
        );
      }
    }

    final tunnels = map(root['tunnels'], 'tunnels', {
      'port_range',
      'public_host',
      'tls_dir',
      'cache',
    });
    final range = string(tunnels, 'port_range', 'tunnels');
    if (range != null) {
      try {
        PortRange.parse(range);
      } on Object catch (e) {
        fail('tunnels.port_range', 'invalid range "$range" ($e)');
      }
      set('tunnel-port-range', range);
    }
    set('tunnel-public-host', string(tunnels, 'public_host', 'tunnels'));
    set('tunnel-tls-dir', pathValue(tunnels, 'tls_dir', 'tunnels'));
    final cache = map(tunnels['cache'], 'tunnels.cache', {
      'max_per_tunnel',
      'max_total',
    });
    for (final (key, flag) in const [
      ('max_per_tunnel', 'tunnel-cache-max-per-tunnel'),
      ('max_total', 'tunnel-cache-max-total'),
    ]) {
      final size = string(cache, key, 'tunnels.cache');
      if (size == null) continue;
      if (parseByteSize(size) == null) {
        fail('tunnels.cache.$key', 'expected a size (e.g. 32MiB, 0)');
      }
      set(flag, size);
    }
    final compression = boolean(root, 'compression', '');
    if (compression != null) set('no-compression', !compression);
    set('ai-config', pathValue(root, 'ai_config', ''));
  }

  void parseNode(YamlNode document) {
    const top = {
      'hub',
      'id',
      'name',
      'labels',
      'auth',
      'tls',
      'shell',
      'pty_backend',
      'profile',
      'profile_sync',
    };
    final root = map(document, '', top);
    final hub = string(root, 'hub', '');
    if (hub != null) {
      final uri = Uri.tryParse(hub);
      if (uri == null || !const {'ws', 'wss'}.contains(uri.scheme)) {
        fail('hub', 'expected a ws:// or wss:// URL');
      }
      set('hub', hub);
    }
    set('id', string(root, 'id', ''));
    set('name', string(root, 'name', ''));
    final labels = map(root['labels'], 'labels');
    if (labels.isNotEmpty) {
      set('label', [
        for (final e in labels.entries)
          '${e.key}=${string(labels, e.key, 'labels') ?? ''}',
      ]);
    }

    final auth = map(root['auth'], 'auth', {
      'principal',
      'token',
      'token_env',
      'token_file',
      'key_file',
    });
    set('principal', string(auth, 'principal', 'auth'));
    set('token', secret(auth, 'auth', 'token', extra: {'key_file'}));
    set('key', pathValue(auth, 'key_file', 'auth'));

    final tls = map(root['tls'], 'tls', {'ca', 'insecure_skip_verify'});
    set('ca', pathValue(tls, 'ca', 'tls'));
    set('insecure-skip-verify', boolean(tls, 'insecure_skip_verify', 'tls'));

    set('shell', string(root, 'shell', ''));
    final pty = string(root, 'pty_backend', '');
    if (pty != null) {
      if (!const {'script', 'native', 'none'}.contains(pty)) {
        fail('pty_backend', 'expected script, native or none');
      }
      set('pty-backend', pty);
    }
    set('profile', pathValue(root, 'profile', ''));
    final sync = boolean(root, 'profile_sync', '');
    if (sync != null) set('no-profile-sync', !sync);
  }
}

/// How a generated file gives a token: [key] is `token`, `token_env` or
/// `token_file`, [value] the token, variable name or file path.
typedef ServerTokenRef = ({String key, String value});

/// A Hub token grant to render: its token given by [token].
typedef ServerGrantSpec = ({
  String principal,
  Set<String> roles,
  ServerTokenRef token,
});

/// Renders [role]'s configuration file from [values] (keyed by start flag,
/// as [ServerFileConfig.values] holds them), the Hub's [grants], and a
/// Node's [nodeToken]. [header] is written as comment lines at the top.
///
/// Every string is written JSON-quoted (a valid YAML double-quoted string),
/// so it reads back exactly; a value equal to its built-in default
/// ([serverConfigKeys]) is left out, so the file follows a later default
/// rather than pinning today's. Parsing the result gives back [values]
/// (minus those defaults).
String renderServerConfig(
  ServerRole role,
  Map<String, Object> values, {
  List<ServerGrantSpec> grants = const [],
  ServerTokenRef? nodeToken,
  List<String> header = const [],
}) {
  final defaults = {
    for (final key in serverConfigKeys(role))
      if (key.defaultText != null) key.flag: key.defaultText,
  };

  /// [flag]'s value unless absent, empty or its default.
  Object? valueOf(String flag) {
    final value = values[flag];
    if (value == null || value == '' || value == false) return null;
    if (value is List && value.isEmpty) return null;
    if (value is String && defaults[flag] == value) return null;
    return value;
  }

  final out = StringBuffer();
  for (final line in header) {
    out.writeln(line.isEmpty ? '#' : '# $line');
  }
  if (header.isNotEmpty) out.writeln();

  String q(Object value) => jsonEncode('$value');

  /// Writes `key: value` lines at [indent] for the present [entries]
  /// (YAML key, flag), under [section] when given (only if any is present).
  void scalars(
    List<(String, String)> entries, {
    String? section,
    int indent = 0,
  }) {
    final present = [
      for (final (key, flag) in entries)
        if (valueOf(flag) case final value?) (key, value),
    ];
    if (present.isEmpty) return;
    final pad = ' ' * indent;
    var inner = pad;
    if (section != null) {
      out.writeln('$pad$section:');
      inner = '$pad  ';
    }
    for (final (key, value) in present) {
      out.writeln('$inner$key: ${value is bool ? value : q(value)}');
    }
  }

  void token(ServerTokenRef ref, String pad) =>
      out.writeln('$pad${ref.key}: ${q(ref.value)}');

  switch (role) {
    case ServerRole.hub:
      // A port as a number, the way the starter writes it.
      final port = valueOf('port');
      scalars([('host', 'host')]);
      if (port != null) {
        out.writeln(
          'port: ${RegExp(r'^\d+$').hasMatch('$port') ? port : q(port)}',
        );
      }
      scalars([
        ('dir', 'tls-dir'),
        ('cert', 'cert'),
        ('key', 'key'),
      ], section: 'tls');
      final keys = valueOf('authorized-keys');
      if (keys != null || grants.isNotEmpty) {
        out.writeln('auth:');
        if (keys != null) out.writeln('  authorized_keys: ${q(keys)}');
        if (grants.isNotEmpty) {
          out.writeln('  tokens:');
          for (final grant in grants) {
            out.writeln('    - principal: ${q(grant.principal)}');
            if (grant.roles.isNotEmpty) {
              out.writeln('      roles: [${grant.roles.map(q).join(', ')}]');
            }
            token(grant.token, '      ');
          }
        }
      }
      final tunnelFlags = [
        ('port_range', 'tunnel-port-range'),
        ('public_host', 'tunnel-public-host'),
        ('tls_dir', 'tunnel-tls-dir'),
      ];
      final cacheFlags = [
        ('max_per_tunnel', 'tunnel-cache-max-per-tunnel'),
        ('max_total', 'tunnel-cache-max-total'),
      ];
      if ([...tunnelFlags, ...cacheFlags].any((e) => valueOf(e.$2) != null)) {
        out.writeln('tunnels:');
        scalars(tunnelFlags, indent: 2);
        scalars(cacheFlags, section: 'cache', indent: 2);
      }
      if (values['no-compression'] == true) out.writeln('compression: false');
      scalars([('ai_config', 'ai-config')]);
    case ServerRole.node:
      scalars([('hub', 'hub'), ('id', 'id'), ('name', 'name')]);
      final labels = valueOf('label');
      if (labels is List) {
        out.writeln('labels:');
        for (final label in labels) {
          final text = '$label';
          final i = text.indexOf('=');
          if (i <= 0) continue;
          out.writeln(
            '  ${q(text.substring(0, i))}: ${q(text.substring(i + 1))}',
          );
        }
      }
      final principal = valueOf('principal');
      final keyFile = valueOf('key');
      if (principal != null || nodeToken != null || keyFile != null) {
        out.writeln('auth:');
        if (principal != null) out.writeln('  principal: ${q(principal)}');
        if (nodeToken != null) token(nodeToken, '  ');
        if (keyFile != null) out.writeln('  key_file: ${q(keyFile)}');
      }
      scalars([
        ('ca', 'ca'),
        ('insecure_skip_verify', 'insecure-skip-verify'),
      ], section: 'tls');
      scalars([
        ('shell', 'shell'),
        ('pty_backend', 'pty-backend'),
        ('profile', 'profile'),
      ]);
      if (values['no-profile-sync'] == true) {
        out.writeln('profile_sync: false');
      }
  }
  return out.toString();
}

/// A new random token: 32 bytes from a secure source, as 64 hex digits.
String generateServerToken() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 32; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// Writes [text] to [path] readable by its owner only, replacing any file
/// there.
///
/// On POSIX it is written in a fresh private directory (mode 700) beside
/// [path], restricted to mode 600, then renamed into place: no other user
/// can open it at any point, as one could between creating a file with the
/// usual mode and restricting it. A directory it has to create is made
/// private (700) too.
void writePrivateFile(String path, String text) {
  final file = File(path);
  final parent = file.parent;
  if (!parent.existsSync()) {
    parent.createSync(recursive: true);
    _chmod('700', parent.path);
  }
  if (Platform.isWindows) {
    file.writeAsStringSync(text);
    return;
  }
  // createTemp makes a 700 directory (mkdtemp), on the same file system as
  // [path], so the rename below is atomic.
  final staging = parent.createTempSync('.${p.basename(path)}.');
  try {
    final staged = File(p.join(staging.path, p.basename(path)));
    staged.writeAsStringSync('');
    _chmod('600', staged.path);
    staged.writeAsStringSync(text);
    staged.renameSync(path);
  } finally {
    staging.deleteSync(recursive: true);
  }
}

/// Sets [mode] on [path] (POSIX), or throws a [ServerConfigException].
void _chmod(String mode, String path) {
  if (Platform.isWindows) return;
  final result = Process.runSync('chmod', [mode, path]);
  if (result.exitCode != 0) {
    throw ServerConfigException(
      '$path: cannot restrict it to its owner (${result.stderr})',
    );
  }
}

/// A commented starter file for [role], with [values] (by YAML key: `host`,
/// `port`, `tls.dir`, `hub`, `id`, `name`, `auth.principal`) filled in.
String serverConfigTemplate(
  ServerRole role, {
  Map<String, String> values = const {},
}) {
  /// The value for [key], else the example [fallback]. A given value is
  /// written JSON-quoted, which is a valid YAML double-quoted string: a `#`
  /// or a number-like id (`0123`) then reads back exactly as given.
  String v(String key, String fallback) {
    final value = values[key];
    return value == null ? fallback : jsonEncode(value);
  }

  /// Comments out a line whose value was not given (its example stays).
  String opt(String key) => values.containsKey(key) ? '' : '# ';
  switch (role) {
    case ServerRole.hub:
      return '''
# omnyshell Hub configuration, read by `omnyshell hub start` (and the
# `hub` service). Command-line flags override these values.
# Relative paths are relative to this file. Check it with:
#   omnyshell config check hub

host: ${v('host', '0.0.0.0')}
port: ${v('port', '8443')}

# The listener's TLS certificate: a Let's Encrypt-style directory
# (fullchain.pem + privkey.pem, reloaded on renewal), or cert + key.
tls:
  ${opt('tls.dir')}dir: ${v('tls.dir', '/etc/letsencrypt/live/hub.example.com')}
  # cert: server.crt
  # key: server.key

# Who may connect: an authorized_keys file and/or tokens. Give each token
# with token_file (a private file), token_env (a variable; a service sees
# few of them) or token (inline; keep this file private).
auth:
  # authorized_keys: authorized_keys
  tokens:
    - principal: admin
      roles: [admin]
      token_file: admin.token

# TCP/HTTP tunnels (omit port_range to disable them).
# tunnels:
#   port_range: 20000-20100
#   public_host: tunnels.example.com
#   tls_dir: /etc/letsencrypt/live/tunnels.example.com
#   cache:
#     max_per_tunnel: 32MiB
#     max_total: 128MiB

# Whether nodes may compress shell and command output sent to clients.
# compression: true

# The AI provider config the Hub proxies for web clients.
# ai_config: ~/.omnyshell/ai.yaml
''';
    case ServerRole.node:
      return '''
# omnyshell Node configuration, read by `omnyshell node start` (and the
# `node` service). Command-line flags override these values.
# Relative paths are relative to this file. Check it with:
#   omnyshell config check node

${opt('hub')}hub: ${v('hub', 'wss://hub.example.com:8443')}
${opt('id')}id: ${v('id', 'my-node')}
${opt('name')}name: ${v('name', 'My node')}
# labels:
#   env: prod

# How the node logs in: a principal with a token (token_file, a private
# file; token_env, a variable, though a service sees few of them; or an
# inline token, keeping this file private) or an Ed25519 key_file.
auth:
  principal: ${v('auth.principal', 'node-account')}
  token_file: node.token
  # token_env: OMNYSHELL_NODE_TOKEN
  # key_file: node.key

# Trust a self-signed Hub by its CA certificate.
# tls:
#   ca: server.crt

# shell: /bin/bash
# pty_backend: script
# profile: ~/.omnyshell/profile.yaml
# profile_sync: true
''';
  }
}
