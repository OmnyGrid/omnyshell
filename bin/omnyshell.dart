import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:cryptography/cryptography.dart';
import 'package:dart_service_manager/dart_service_manager.dart' as svc;
import 'package:http/http.dart' as http;
import 'package:omnydrive/omnydrive.dart'
    show
        GitCredential,
        GitCredentialStore,
        GitPat,
        GitSshKey,
        GitUserPass,
        PathFilter,
        SyncDirection,
        loadOmnyIgnore,
        omnyIgnoreFileName;
import 'package:path/path.dart' as p;
import 'package:omnyshell/omnyshell_client.dart';
import 'package:omnyshell/omnyshell_hub.dart';
import 'package:omnyshell/omnyshell_node.dart';
import 'package:omnyshell/src/application/client/drive/workspace_layout.dart';
import 'package:omnyshell/src/application/client/hub_info_view.dart';
import 'package:omnyshell/src/application/client/system/path_command.dart'
    show addPathEntry, removePathEntry, splitPathValue;
import 'package:omnyshell/src/application/client/system/system_support.dart'
    show NodeOs;
import 'package:omnyshell/src/application/client/tunnel_http_options.dart';
import 'package:omnyshell/src/application/config/server_config.dart';
import 'package:omnyshell/src/application/update/installation.dart';
import 'package:omnyshell/src/application/update/latest_version.dart';
import 'package:omnyshell/src/application/update/service_targets.dart';
import 'package:omnytui/omnytui_io.dart' show Terminal;
import 'package:omnyshell/src/domain/entities/platform_info_io.dart';
import 'package:omnyshell/src/infrastructure/auth/node_git_credentials.dart';
import 'package:omnyshell/src/infrastructure/identity/certificate_names.dart';
import 'package:omnyshell/src/infrastructure/tls/ca_pinning.dart';
import 'package:omnyshell/src/shared/utils/omnyshell_home.dart';
import 'package:omnyshell/src/shared/utils/units.dart';

Future<void> main(List<String> args) async {
  final runner =
      CommandRunner<void>(
          'omnyshell',
          'OmnyShell v$omnyShellVersion — Secure, Hub-centric remote shell.',
        )
        ..argParser.addFlag(
          'version',
          abbr: 'V',
          negatable: false,
          help: 'Print the omnyshell version and exit.',
        )
        ..addCommand(LoginCommand())
        ..addCommand(LogoutCommand())
        ..addCommand(HubCommand())
        ..addCommand(NodeCommand())
        ..addCommand(ServiceCommand())
        ..addCommand(ConfigCommand())
        ..addCommand(UpdateCommand())
        ..addCommand(CertCommand())
        ..addCommand(ConnectCommand())
        ..addCommand(LocalShellCommand())
        ..addCommand(IdeCliCommand())
        ..addCommand(ExecCommand())
        ..addCommand(RunCommand())
        ..addCommand(DriveCommand())
        ..addCommand(NodesCommand())
        ..addCommand(SessionsCommand())
        ..addCommand(DashboardCommand())
        ..addCommand(TunnelCommand())
        ..addCommand(WhoamiCommand())
        ..addCommand(AiCliCommand());
  try {
    if (runner.parse(args)['version'] as bool) {
      stdout.writeln('omnyshell $omnyShellVersion');
      return;
    }
    await runner.run(args);
  } on UsageException catch (e) {
    stderr.writeln(e);
    exitCode = 64;
  } on _CliError catch (e) {
    stderr.writeln('error: ${e.message}');
    exitCode = 1;
  }
}

class _CliError implements Exception {
  final String message;

  _CliError(this.message);

  @override
  String toString() => message;
}

// --- Start settings: flags over the role's config file -------------------------

/// Option values by flag name, as [ArgResults] gives them. Implemented by the
/// parsed flags alone ([_ArgOptions]) and by a role's start settings, which
/// add its config file ([_StartSettings]), so the start, validation and
/// service helpers read either.
abstract interface class _Options {
  /// The value of option [name] (a `String?`, `List<String>` or `bool`), or
  /// `null` when it has none.
  Object? operator [](String name);
}

/// The parsed flags alone.
class _ArgOptions implements _Options {
  _ArgOptions(this.args);

  final ArgResults args;

  @override
  Object? operator [](String name) =>
      args.options.contains(name) ? args[name] : null;
}

/// Only the flags given on the command line: an option left at its default
/// reads as unset (`null`, or an empty list), so a flag given as false
/// (`--no-insecure-skip-verify`) is told from one not given. Used to add
/// explicit overrides to a service that otherwise runs from its config file.
class _GivenOptions implements _Options {
  _GivenOptions(this.args);

  final ArgResults args;

  @override
  Object? operator [](String name) {
    if (!args.options.contains(name)) return null;
    if (args.wasParsed(name)) return args[name];
    return args[name] is List ? const <String>[] : null;
  }
}

/// A role's start settings: a flag given on the command line, else the
/// role's config file (`hub.yaml` / `node.yaml`, see [lookupServerConfig]),
/// else the flag's built-in default.
class _StartSettings implements _Options {
  _StartSettings._(this.role, this.args, this.lookup, this.file);

  /// Loads [role]'s config file for [args]: `--config` when [args] has it,
  /// else the role's variable, else the default location when it exists.
  /// With [resolveSecrets] false, tokens are only checked for shape (a
  /// service install, whose environment may differ). Warnings go to stderr.
  ///
  /// [home] overrides the base of the default location (a service's own
  /// `OMNYSHELL_HOME`). `--no-config` skips the file: what a service
  /// installed from flags alone runs, so a file created later never changes
  /// it.
  factory _StartSettings.load(
    ServerRole role,
    ArgResults args, {
    bool resolveSecrets = true,
    String? home,
  }) {
    final explicit = args.options.contains('config')
        ? (args['config'] as String?)?.trim()
        : null;
    if (explicit != null && explicit.isEmpty) {
      throw _CliError('--config needs a file');
    }
    final noConfig =
        args.options.contains('no-config') && args['no-config'] as bool;
    if (noConfig && explicit != null) {
      throw _CliError('use either --config or --no-config, not both');
    }
    final lookup = lookupServerConfig(role, explicit: explicit, home: home);
    final path = noConfig ? null : lookup.path;
    ServerFileConfig? file;
    if (path != null) {
      try {
        file = loadServerConfig(role, path, resolveSecrets: resolveSecrets);
      } on ServerConfigException catch (e) {
        throw _CliError(e.message);
      }
      for (final warning in file.warnings) {
        stderr.writeln('warning: $warning');
      }
    }
    return _StartSettings._(role, args, lookup, file);
  }

  final ServerRole role;
  final ArgResults args;

  /// Options that are one choice between them: the Hub's TLS source
  /// (`--tls-dir`, or `--cert` + `--key`) and the Node's credential
  /// (`--token` or `--key`). A flag given for any of them replaces the
  /// file's whole group, so `--tls-dir` overrides a file's `cert`/`key`
  /// rather than conflicting with them.
  static const _exclusiveGroups = {
    ServerRole.hub: [
      {'tls-dir', 'cert', 'key'},
    ],
    ServerRole.node: [
      {'token', 'key'},
    ],
  };

  /// Whether [name]'s value must come from the command line: it, or
  /// another option of its group, was given there.
  bool _fromFlags(String name) =>
      given(name) ||
      _exclusiveGroups[role]!.any(
        (group) => group.contains(name) && group.any(given),
      );

  /// Where the config file was looked for.
  final ServerConfigLookup lookup;

  /// The config file read, or `null` when there is none (flags only).
  final ServerFileConfig? file;

  /// Whether option [name] was given on the command line.
  bool given(String name) =>
      args.options.contains(name) && args.wasParsed(name);

  /// A list option given on the command line (`--label`, `--grant-token`)
  /// replaces the file's whole list.
  @override
  Object? operator [](String name) {
    if (!_fromFlags(name)) {
      final fromFile = file?.values[name];
      if (fromFile != null) return fromFile;
    }
    return args.options.contains(name) ? args[name] : null;
  }

  /// The Hub's token grants: the `--grant-token` flags when given (they
  /// replace the file's list), else the file's `auth.tokens`.
  List<HubTokenGrant> get grants {
    final file = this.file;
    if (given('grant-token') || file == null) {
      return _parseGrantFlags(
        args.options.contains('grant-token')
            ? args['grant-token'] as List<String>
            : const [],
      );
    }
    return file.grants;
  }
}

/// Parses `--grant-token "principal:token:role1,role2"` flags; malformed
/// entries (no token) are skipped, as before.
List<HubTokenGrant> _parseGrantFlags(List<String> entries) => [
  for (final entry in entries)
    if (entry.split(':') case final parts when parts.length >= 2)
      HubTokenGrant(
        principal: parts[0],
        token: parts[1],
        roles: parts.length >= 3
            ? parts[2].split(',').where((r) => r.isNotEmpty).toSet()
            : <String>{},
      ),
];

/// Adds `--config` and `--no-config` for [role] to [parser].
void _addConfigOption(ArgParser parser, String role) {
  parser
    ..addOption(
      'config',
      abbr: 'c',
      help:
          'The $role configuration file (YAML). Default: '
          '\$OMNYSHELL_${role.toUpperCase()}_CONFIG, else '
          '~/.omnyshell/$role.yaml when it exists. Flags override its values '
          '(a list flag such as --label replaces its whole list). See '
          '`omnyshell config init $role`.',
    )
    ..addFlag(
      'no-config',
      negatable: false,
      help: 'Ignore any configuration file: use the flags alone.',
    );
}

// --- Shared option helpers ---------------------------------------------------

void _addConnectionOptions(ArgParser parser, {bool includeKey = true}) {
  parser
    ..addOption('hub', help: 'Hub wss URL', defaultsTo: 'wss://127.0.0.1:8443')
    ..addOption('principal', abbr: 'u', help: 'Login name')
    ..addOption('token', abbr: 't', help: 'Bearer token');
  if (includeKey) {
    parser.addOption(
      'key',
      help: 'Path to a base64 Ed25519 seed file (32 bytes)',
    );
  }
  parser
    ..addOption(
      'ca',
      help:
          'Path to the Hub CA/cert PEM to trust. The Hub certificate is '
          'verified against it; hostname mismatches are tolerated, so '
          'self-signed/dev hubs reached by IP need no --insecure-skip-verify.',
    )
    ..addFlag(
      'insecure-skip-verify',
      help:
          'Skip ALL TLS verification (trusts any cert, ignores hostname). '
          'Insecure — prefer --ca; use only when no CA is available. '
          '--no-insecure-skip-verify overrides a config file that sets it.',
    );
}

/// The mount-lifecycle options shared by `exec` (when `--mount` is used) and
/// `run`. They let a command mount a local directory onto the node, run inside
/// it, and sync the node's modifications back to local afterwards.
void _addExecMountOptions(ArgParser parser, {bool includeMount = true}) {
  parser.addOption(
    'cwd',
    abbr: 'C',
    help: 'Working directory for the remote command.',
  );
  if (includeMount) {
    parser.addOption(
      'mount',
      help:
          'Local directory to mount on the node before running, then sync back.',
    );
  }
  parser
    ..addOption(
      'mount-path',
      help: 'Remote path to mount to (default: an ephemeral path on the node).',
    )
    ..addOption(
      'mount-name',
      help: 'Mount name (defaults to the local directory name).',
    )
    ..addFlag(
      'initial-sync',
      defaultsTo: true,
      help: 'Push the local directory to the node before running.',
    )
    ..addOption(
      'sync-interval',
      defaultsTo: '0',
      help:
          'Seconds between periodic sync-backs while running (0 = only at end).',
    )
    ..addFlag(
      'unmount',
      negatable: false,
      help: 'Tear the mount down after the run (default: keep it registered).',
    )
    ..addFlag(
      'clean-remote',
      negatable: false,
      help: 'On --unmount, also delete the remote mounted files.',
    )
    ..addFlag(
      'fresh',
      negatable: false,
      help:
          'Always create a new mount instead of reusing a matching one '
          '(same node + local dir).',
    )
    ..addOption(
      'ignore-file',
      help:
          'Name of the default-ignore file read from the mounted directory for '
          'its default exclude set (skipped when a sub-path filter is otherwise '
          'set). Defaults to "$omnyIgnoreFileName".',
    );
}

/// The Hub `start` options, shared by `hub start` and `service install hub`.
void _addHubOptions(ArgParser parser, {bool includeKey = true}) {
  parser
    ..addOption('host', defaultsTo: '0.0.0.0', help: 'Bind address')
    ..addOption('port', defaultsTo: '8443', help: 'Listen port')
    ..addOption(
      'cert',
      help: 'Server certificate chain PEM (required unless --tls-dir is set)',
    );
  if (includeKey) {
    parser.addOption(
      'key',
      help: 'Server private key PEM (required unless --tls-dir is set)',
    );
  }
  parser.addOption(
    'tls-dir',
    help:
        'Directory holding the main listener TLS certificate (fullchain.pem + '
        'privkey.pem, LetsEncrypt layout), as an alternative to --cert/--key. '
        'Re-checked periodically and reloaded automatically when the files '
        'change (e.g. on renewal). When set, defaults --tunnel-tls-dir to the '
        'same directory and --tunnel-public-host to the certificate name.',
  );
  parser
    ..addOption(
      'authorized-keys',
      help: 'authorized_keys file (principal key roles ...)',
    )
    ..addMultiOption(
      'grant-token',
      help: 'Token grant as "principal:token:role1,role2"',
      // Its roles are comma-separated: one flag is one grant.
      splitCommas: false,
    )
    ..addOption(
      'tunnel-port-range',
      help:
          'Public TCP port range tunnels may bind, e.g. 20000-20100 '
          '(omit to disable tunneling). Align with firewall rules.',
    )
    ..addOption(
      'tunnel-public-host',
      help:
          'Host advertised to clients for tunnel public ports. Defaults to the '
          "server certificate's DNS name (its SAN, falling back to the subject "
          'CN), or the hub host when it cannot be derived.',
    )
    ..addOption(
      'tunnel-tls-dir',
      help:
          'Directory holding the TLS certificate (fullchain.pem + privkey.pem) '
          'used to terminate TLS on tunnels opened with --secure. The cert '
          'should match --tunnel-public-host. Re-checked periodically and '
          'reloaded automatically when the files change (e.g. on renewal). '
          'Defaults to --tls-dir when that is set.',
    )
    ..addOption(
      'tunnel-cache-max-per-tunnel',
      defaultsTo: '32MiB',
      help:
          'Memory one HTTP tunnel opened with --cache may use for its '
          'in-memory response cache (e.g. 32MiB, 512KiB). A larger '
          '--cache-size is lowered to this. 0 disables tunnel caching.',
    )
    ..addOption(
      'tunnel-cache-max-total',
      defaultsTo: '128MiB',
      help:
          'Memory all tunnel caches may use together; past it the least '
          'recently used entries across all tunnels are evicted. Caches are '
          'in memory only (lost on restart). 0 disables tunnel caching.',
    )
    ..addFlag(
      'no-compression',
      negatable: false,
      help:
          'Do not let nodes compress shell and command output sent to '
          'clients. By default they do when both are 1.73.0 or newer. '
          'Transfers, drives and tunnels are never compressed by this.',
    )
    ..addFlag(
      'compression',
      negatable: false,
      help:
          'Allow compressed output even when the config file sets '
          'compression: false.',
    )
    ..addOption(
      'ai-config',
      help:
          'Path to the AI provider config the Hub uses to proxy AI requests '
          'for web clients (provider/model/key). Defaults to the same file '
          'written by "omnyshell ai config" (~/.omnyshell/ai.yaml); provider '
          'API keys may also come from the environment (ANTHROPIC_API_KEY / '
          'OPENAI_API_KEY / GEMINI_API_KEY). When no provider/key resolves, '
          'the Hub proxies only with client-supplied keys.',
    );
}

/// The Node-specific `start` options (beyond the shared connection options),
/// shared by `node start` and `service install node`.
void _addNodeExtraOptions(ArgParser parser) {
  parser
    ..addOption('id', help: 'Node id (required)')
    ..addOption('name', help: 'Display name')
    ..addMultiOption(
      'label',
      help: 'Label as key=value',
      // A value may hold commas: one flag is one label.
      splitCommas: false,
    )
    ..addOption('shell', help: 'Default shell override')
    ..addOption(
      'profile',
      help:
          'Path to the node env profile (default ~/.omnyshell/profile.yaml). '
          'Its env (notably PATH) is applied to every session.',
    )
    ..addFlag(
      'no-profile-sync',
      negatable: false,
      help:
          'Do not derive PATH from your shell rc on an interactive start; use '
          'the existing profile as-is.',
    )
    ..addFlag(
      'profile-sync',
      negatable: false,
      help:
          'Derive PATH from your shell rc on an interactive start even when '
          'the config file sets profile_sync: false.',
    )
    ..addOption(
      'pty-backend',
      allowed: ['script', 'native', 'none'],
      defaultsTo: 'script',
      help:
          'PTY backend for interactive shells:\n'
          '"script" (default) uses the system script(1) utility — no native '
          'lib, no live resize;\n'
          '"native" uses portable_pty (FFI) — supports live resize but is '
          'temporarily deprecated (intermittent native crash);\n'
          '"none" disables the PTY (pipe shell with env-var geometry).',
    );
}

/// The union of Hub and Node `start` options for `service install`/`reconfigure`,
/// which must parse either role. `key` is shared (Hub private key PEM or Node
/// seed file) so it is registered exactly once here.
void _addServiceRoleOptions(ArgParser parser) {
  parser.addOption(
    'key',
    help: 'Hub private key PEM, or Node base64 Ed25519 seed file (32 bytes)',
  );
  _addHubOptions(parser, includeKey: false);
  _addConnectionOptions(parser, includeKey: false);
  _addNodeExtraOptions(parser);
}

/// Validates the Hub TLS source: exactly one of `--tls-dir` or (`--cert` +
/// `--key`) must be provided. Returns the trimmed `--tls-dir` when in directory
/// mode, otherwise `null`.
String? _validateHubTls(_Options args) {
  final tlsDir = (args['tls-dir'] as String?)?.trim();
  final cert = args['cert'] as String?;
  final key = args['key'] as String?;
  final hasDir = tlsDir != null && tlsDir.isNotEmpty;
  final hasCertOrKey =
      (cert != null && cert.isNotEmpty) || (key != null && key.isNotEmpty);
  if (hasDir) {
    if (hasCertOrKey) {
      throw _CliError('use either --tls-dir or --cert/--key, not both');
    }
    if (!File('$tlsDir/fullchain.pem').existsSync() ||
        !File('$tlsDir/privkey.pem').existsSync()) {
      throw _CliError(
        '--tls-dir "$tlsDir" must contain fullchain.pem and privkey.pem',
      );
    }
    return tlsDir;
  }
  if (cert == null || cert.isEmpty || key == null || key.isEmpty) {
    throw _CliError(
      '--cert and --key are required unless --tls-dir is set (no insecure mode)',
    );
  }
  return null;
}

/// Validates that [args] carries the flags a Hub needs to start.
void _validateHubArgs(_StartSettings args) {
  _validateHubTls(args);
  final hasAuth =
      ((args['authorized-keys'] as String?)?.isNotEmpty ?? false) ||
      args.grants.isNotEmpty;
  if (!hasAuth) throw _CliError(_hubAuthRequired);
}

/// The error for a Hub with no way to authenticate anyone.
const _hubAuthRequired =
    'configure at least one of --authorized-keys or --grant-token (in '
    'hub.yaml: auth.authorized_keys or auth.tokens)';

/// Validates that [args] carries the flags a Node needs to start.
void _validateNodeArgs(_Options args) {
  final id = args['id'] as String?;
  if (id == null || id.isEmpty) {
    throw _CliError('--id is required (in node.yaml: id)');
  }
  if (!_hasExplicitCredentials(args)) {
    throw _CliError(
      'provide --principal and --token (or --key) for the node (in '
      'node.yaml: auth.principal and auth.token, token_env, token_file or '
      'key_file)',
    );
  }
}

/// Appends `--name value` to [out] when [value] is non-empty.
void _emitOption(List<String> out, String name, Object? value) {
  if (value == null) return;
  final s = value.toString();
  if (s.isEmpty) return;
  out
    ..add('--$name')
    ..add(s);
}

/// Like [_emitOption] but resolves a path-valued option to an absolute path, so
/// the installed service finds it regardless of working directory.
void _emitPathOption(List<String> out, String name, Object? value) {
  if (value == null) return;
  final s = value.toString();
  if (s.isEmpty) return;
  out
    ..add('--$name')
    ..add(File(s).absolute.path);
}

/// Appends `--name value` for each entry of a multi-option.
void _emitMultiOption(List<String> out, String name, List<String> values) {
  for (final v in values) {
    out
      ..add('--$name')
      ..add(v);
  }
}

/// Reconstructs the `omnyshell <role> start …` argument vector from [args],
/// absolutizing path-valued options so the baked-in service command is portable.
List<String> _serviceStartArgs(String role, _Options args) {
  final out = <String>[role, 'start'];
  if (role == 'hub') {
    _emitOption(out, 'host', args['host']);
    _emitOption(out, 'port', args['port']);
    _emitPathOption(out, 'cert', args['cert']);
    _emitPathOption(out, 'key', args['key']);
    _emitPathOption(out, 'tls-dir', args['tls-dir']);
    _emitPathOption(out, 'authorized-keys', args['authorized-keys']);
    _emitMultiOption(out, 'grant-token', args['grant-token'] as List<String>);
    _emitOption(out, 'tunnel-port-range', args['tunnel-port-range']);
    _emitOption(out, 'tunnel-public-host', args['tunnel-public-host']);
    _emitPathOption(out, 'tunnel-tls-dir', args['tunnel-tls-dir']);
    // Only a limit other than the default: the service then follows a
    // later release's default rather than pinning today's.
    for (final (flag, defaultSize) in const [
      ('tunnel-cache-max-per-tunnel', '32MiB'),
      ('tunnel-cache-max-total', '128MiB'),
    ]) {
      if (args[flag] case final String size when size != defaultSize) {
        _emitOption(out, flag, size);
      }
    }
    for (final flag in const ['no-compression', 'compression']) {
      if (args[flag] == true) out.add('--$flag');
    }
    _emitPathOption(out, 'ai-config', args['ai-config']);
  } else {
    _emitOption(out, 'hub', args['hub']);
    _emitOption(out, 'principal', args['principal']);
    _emitOption(out, 'token', args['token']);
    _emitPathOption(out, 'key', args['key']);
    _emitPathOption(out, 'ca', args['ca']);
    switch (args['insecure-skip-verify']) {
      case true:
        out.add('--insecure-skip-verify');
      // Given as false over a config file that sets it (only _GivenOptions
      // tells a false from an unset flag).
      case false when args is _GivenOptions:
        out.add('--no-insecure-skip-verify');
    }
    _emitOption(out, 'id', args['id']);
    _emitOption(out, 'name', args['name']);
    _emitMultiOption(out, 'label', args['label'] as List<String>);
    _emitOption(out, 'shell', args['shell']);
    _emitOption(out, 'pty-backend', args['pty-backend']);
    _emitPathOption(out, 'profile', args['profile']);
    for (final flag in const ['no-profile-sync', 'profile-sync']) {
      if (args[flag] == true) out.add('--$flag');
    }
  }
  return out;
}

Future<CredentialProvider> _credentialsFrom(_Options args) async {
  final principal = args['principal'] as String?;
  if (principal == null || principal.isEmpty) {
    throw _CliError('--principal is required');
  }
  final token = args['token'] as String?;
  final keyPath = args['key'] as String?;
  if (token != null && token.isNotEmpty) {
    return TokenCredentialProvider(principal: principal, token: token);
  }
  if (keyPath != null && keyPath.isNotEmpty) {
    final seed = base64.decode(
      base64.normalize(File(keyPath).readAsStringSync().trim()),
    );
    final keyPair = await Ed25519().newKeyPairFromSeed(seed);
    return PublicKeyCredentialProvider(principal: principal, keyPair: keyPair);
  }
  throw _CliError('provide --token or --key for authentication');
}

SecurityContext? _trustContext(_Options args) =>
    _trustContextFromCa(args['ca'] as String?);

SecurityContext? _trustContextFromCa(String? ca) {
  if (ca == null || ca.isEmpty) return null;
  final context = SecurityContext(withTrustedRoots: true);
  context.setTrustedCertificates(ca);
  return context;
}

/// Builds the TLS bad-certificate policy from CLI/session settings, reading
/// `--insecure-skip-verify` and `--ca` off [args].
bool Function(X509Certificate, String, int)? _badCertCallbackFromArgs(
  _Options args,
) => _badCertCallback(
  insecure: args['insecure-skip-verify'] as bool? ?? false,
  ca: args['ca'] as String?,
);

/// Resolves how a connection treats a certificate Dart's stack would otherwise
/// reject.
///
/// `--insecure-skip-verify` ([insecure]) wins and accepts any certificate (with
/// a loud stderr warning). Otherwise, when a [ca] is pinned, the Hub certificate
/// is accepted only if it is issued by that CA — ignoring the hostname — so
/// self-signed/dev hubs reached by IP or an alias not in the certificate's SANs
/// verify without dropping to insecure (see [caPinnedBadCertificateCallback]).
/// With neither, returns null and standard verification (chain + hostname)
/// applies.
bool Function(X509Certificate, String, int)? _badCertCallback({
  required bool insecure,
  required String? ca,
}) {
  if (insecure) {
    stderr.writeln(
      '[security] WARNING: TLS certificate and hostname verification are '
      'DISABLED (insecure-skip-verify). Connection is vulnerable to MITM. '
      'Use only for trusted self-signed/dev hubs.',
    );
    return (_, _, _) => true;
  }
  if (ca != null && ca.isNotEmpty) {
    return caPinnedBadCertificateCallback(ca);
  }
  return null;
}

/// Asks whether to persist `--insecure-skip-verify` for [hubUri] on the saved
/// session. Returns false without prompting when there is no TTY (the safer
/// default), so future commands verify normally unless the flag is re-passed.
bool _confirmRememberInsecure(Uri hubUri) {
  if (!(stdin.hasTerminal && stdout.hasTerminal)) {
    stderr.writeln(
      'note: not storing --insecure-skip-verify (no TTY to confirm); pass it '
      'again on future commands to $hubUri, or re-run login interactively.',
    );
    return false;
  }
  stdout.write(
    'Store --insecure-skip-verify so future commands to $hubUri also skip TLS '
    'verification? [y/N] ',
  );
  final answer = stdin.readLineSync()?.trim().toLowerCase();
  return answer == 'y' || answer == 'yes';
}

/// A resolved Hub connection: where to connect, how to authenticate, and which
/// CA to trust.
typedef _Connection = ({
  Uri hubUri,
  CredentialProvider credentials,
  SecurityContext? security,
  bool Function(X509Certificate, String, int)? onBadCertificate,
});

/// Whether [args] carries explicit credentials on the command line.
bool _hasExplicitCredentials(_Options args) {
  final principal = args['principal'] as String?;
  if (principal == null || principal.isEmpty) return false;
  final token = args['token'] as String?;
  final key = args['key'] as String?;
  return (token != null && token.isNotEmpty) || (key != null && key.isNotEmpty);
}

/// Resolves the Hub URL for [args]: an explicit `--hub` wins, otherwise the
/// saved default Hub, otherwise the built-in default.
Uri _resolveHubUri(ArgResults args, CredentialStore store) {
  if (args.wasParsed('hub')) return Uri.parse(args['hub'] as String);
  return Uri.parse(store.defaultHub ?? args['hub'] as String);
}

/// Resolves how to connect a client command: explicit credential flags take
/// precedence, otherwise the saved session for the target Hub is used.
Future<_Connection> _resolveConnection(ArgResults args) async {
  final store = await CredentialStore.load();
  final hubUri = _resolveHubUri(args, store);

  final options = _ArgOptions(args);
  if (_hasExplicitCredentials(options)) {
    return (
      hubUri: hubUri,
      credentials: await _credentialsFrom(options),
      security: _trustContext(options),
      onBadCertificate: _badCertCallbackFromArgs(options),
    );
  }

  final session = store.sessions[hubUri.toString()];
  if (session == null) {
    throw _CliError(
      'not logged in to $hubUri — run: '
      'omnyshell login --hub $hubUri --principal <user> --token <token>',
    );
  }
  final ca = (args['ca'] as String?) ?? session.ca;
  final insecure =
      (args['insecure-skip-verify'] as bool? ?? false) ||
      session.insecureSkipVerify;
  return (
    hubUri: hubUri,
    credentials: await session.toCredentialProvider(),
    security: _trustContextFromCa(ca),
    onBadCertificate: _badCertCallback(insecure: insecure, ca: ca),
  );
}

/// Formats one or more example invocations into a help footer that the `args`
/// package appends to a command's `--help` output via [Command.usageFooter].
String _usageExamples(List<String> examples) =>
    'Examples:\n${examples.map((e) => '  $e').join('\n')}';

// --- login -------------------------------------------------------------------

/// Collapses an error to a single line, so a failed check stays one table row.
String _oneLine(Object error) =>
    error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();

/// Formats the saved sessions as an indented listing, marking the default with
/// `*` and numbering the entries when [numbered] (the interactive picker).
String _sessionListing(CredentialStore store, {bool numbered = false}) {
  final hubs = store.hubs;
  final width = hubs.fold<int>(0, (w, h) => h.length > w ? h.length : w);
  final lines = <String>['Saved Hub sessions (* = default):'];
  for (var i = 0; i < hubs.length; i++) {
    final hub = hubs[i];
    final session = store.sessions[hub]!;
    final label = numbered ? '[${i + 1}] ' : '';
    final mark = store.defaultHub == hub ? '*' : ' ';
    lines.add(
      '  $mark $label${hub.padRight(width)}  ${session.principal} '
      '(${session.method})',
    );
  }
  return lines.join('\n');
}

/// Resolves [hub] to exactly one saved session key, failing with a listing of
/// the alternatives when it names none of them or more than one.
String _requireSavedHub(CredentialStore store, String hub) {
  final matches = store.matchHubs(hub);
  if (matches.length == 1) return matches.first;
  if (matches.isEmpty) {
    throw _CliError(
      'no saved session for $hub.\n${_sessionListing(store)}\n'
      'Log in to it with: omnyshell login --hub $hub --principal <user> '
      '--token <token>',
    );
  }
  throw _CliError(
    '"$hub" matches ${matches.length} saved sessions — be more specific:\n'
    '${matches.map((m) => '  $m').join('\n')}',
  );
}

class LoginCommand extends Command<void> {
  LoginCommand() {
    _addConnectionOptions(argParser);
    argParser
      ..addFlag(
        'list',
        negatable: false,
        help: 'List the saved sessions and the default Hub, then exit.',
      )
      ..addFlag(
        'all',
        negatable: false,
        help: 'With the "validate" subcommand: check every saved session.',
      );
  }

  /// The `default` subcommand, and the verb people reach for instead of it.
  static const _defaultNames = {'default', 'use'};

  @override
  String get name => 'login';

  @override
  String get description =>
      'Authenticate to a Hub and save the session for later commands.\n'
      'Subcommands: "default [<hub>]" makes a saved session the default Hub; '
      '"validate [<hub>]" re-checks saved sessions against their Hub.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell login --hub wss://hub.example.com:8443 --principal alice --token s3cr3t',
    'omnyshell login --hub wss://hub.example.com:8443 --principal alice --key ./alice.seed',
    'omnyshell login --list',
    'omnyshell login default hub.example  # make a saved session the default',
    'omnyshell login default              # or pick it from a list',
    'omnyshell login validate             # re-check the default Hub session',
    'omnyshell login validate wss://hub.example.com:8443',
    'omnyshell login validate --all',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final rest = args.rest;
    if (rest.isNotEmpty) {
      final sub = rest.first;
      final positional = rest.skip(1).toList();
      if (sub == 'validate') return _validate(args, positional);
      if (_defaultNames.contains(sub)) return _default(args, positional);
      throw _CliError(
        'unknown "login" subcommand "$sub" (expected: default or validate)',
      );
    }
    _rejectAll(args);
    final store = await CredentialStore.load();
    if (args['list'] as bool) {
      stdout.writeln(
        store.sessions.isEmpty ? 'No saved sessions.' : _sessionListing(store),
      );
      return;
    }
    // A bare `login` with nothing to log in with is asking about the sessions
    // it already saved, so it offers the same choice `login default` does.
    if (!_hasExplicitCredentials(_ArgOptions(args))) {
      return _selectDefault(args, store);
    }
    return _login(args);
  }

  /// `omnyshell login default [<hub>]`: makes an already-saved session the
  /// default Hub, naming it as an argument, with `--hub`, or by picking it
  /// from the list.
  Future<void> _default(ArgResults args, List<String> positional) async {
    if (positional.length > 1) {
      throw _CliError('default takes at most one Hub URL');
    }
    _rejectAll(args);
    return _selectDefault(
      args,
      await CredentialStore.load(),
      hub: positional.isNotEmpty ? positional.first : null,
    );
  }

  /// Rejects `--all` outside the one subcommand that has a use for it.
  void _rejectAll(ArgResults args) {
    if (args['all'] as bool) {
      throw _CliError('--all applies to: omnyshell login validate --all');
    }
  }

  /// Makes a saved session the default Hub: [hub] when the caller named one,
  /// otherwise `--hub`, otherwise whichever the user picks from the list.
  Future<void> _selectDefault(
    ArgResults args,
    CredentialStore store, {
    String? hub,
  }) async {
    if (store.sessions.isEmpty) {
      throw _CliError('provide --principal and --token (or --key) to log in');
    }

    final requested =
        hub ?? (args.wasParsed('hub') ? args['hub'] as String : null);
    final String target;
    if (requested != null) {
      target = _requireSavedHub(store, requested);
    } else {
      final picked = await _pickHub(store);
      if (picked == null) return;
      target = picked;
    }

    // A --principal that disagrees with the saved session is a login attempt
    // missing its secret, not a request to switch defaults.
    final session = store.sessions[target]!;
    final principal = args['principal'] as String?;
    if (principal != null &&
        principal.isNotEmpty &&
        principal != session.principal) {
      throw _CliError(
        'the saved session for $target is ${session.principal}, not '
        '$principal — pass --token or --key to log in as $principal',
      );
    }

    if (store.defaultHub == target) {
      stdout.writeln('Default Hub is already $target (${session.principal}).');
      return;
    }
    store.defaultHub = target;
    await store.save();
    stdout.writeln('Default Hub is now $target (${session.principal}).');
  }

  /// Prompts for one of the saved Hubs. Returns null when the selection was
  /// declined, or when there is no terminal to prompt on — in which case the
  /// sessions are listed instead, since a bare `login` asked to see them.
  Future<String?> _pickHub(CredentialStore store) async {
    if (!(stdin.hasTerminal && stdout.hasTerminal)) {
      stdout
        ..writeln(_sessionListing(store))
        ..writeln(
          'Run "omnyshell login default <hub>" to make one of them the '
          'default, or log in to a new Hub with --principal and --token/--key.',
        );
      return null;
    }
    final hubs = store.hubs;
    stdout.writeln(_sessionListing(store, numbered: true));
    stdout.write(
      'Default Hub [1-${hubs.length}, Enter to keep '
      '${store.defaultHub ?? 'none'}]: ',
    );
    final answer = stdin.readLineSync()?.trim() ?? '';
    if (answer.isEmpty) {
      stdout.writeln('Default Hub unchanged.');
      return null;
    }
    final choice = int.tryParse(answer);
    if (choice == null || choice < 1 || choice > hubs.length) {
      throw _CliError('not one of the listed choices: "$answer"');
    }
    return hubs[choice - 1];
  }

  /// `omnyshell login validate [<hub>]`: replays the real auth handshake for
  /// the saved sessions, so a revoked token or a rotated key is found here
  /// rather than in the middle of the next command.
  Future<void> _validate(ArgResults args, List<String> positional) async {
    if (positional.length > 1) {
      throw _CliError('validate takes at most one Hub URL');
    }
    final store = await CredentialStore.load();
    if (store.sessions.isEmpty) throw _CliError('no saved sessions to check');

    final all = args['all'] as bool;
    final requested = positional.isNotEmpty
        ? positional.first
        : (args.wasParsed('hub') ? args['hub'] as String : null);
    if (all && requested != null) {
      throw _CliError('use either --all or a Hub URL, not both');
    }

    final List<String> targets;
    if (all) {
      targets = store.hubs;
    } else if (requested != null) {
      targets = [_requireSavedHub(store, requested)];
    } else {
      final fallback = store.defaultHub;
      if (fallback == null || !store.sessions.containsKey(fallback)) {
        throw _CliError(
          'no default Hub to check — name one or pass --all.\n'
          '${_sessionListing(store)}',
        );
      }
      targets = [fallback];
    }

    final width = targets.fold<int>(0, (w, h) => h.length > w ? h.length : w);
    final nameWidth = targets.fold<int>(
      0,
      (w, h) => store.sessions[h]!.principal.length > w
          ? store.sessions[h]!.principal.length
          : w,
    );
    var failed = 0;
    for (final hub in targets) {
      final session = store.sessions[hub]!;
      final mark = store.defaultHub == hub ? '*' : ' ';
      stdout.write(
        '$mark ${hub.padRight(width)}  '
        '${session.principal.padRight(nameWidth)}  ',
      );
      await stdout.flush();
      String outcome;
      try {
        final principal = await _checkSession(hub, session, args);
        final roles = principal == null
            ? const <String>[]
            : (principal.roles.toList()..sort());
        outcome = roles.isEmpty ? 'OK' : 'OK (roles: ${roles.join(', ')})';
      } on Object catch (e) {
        failed++;
        outcome = 'FAILED: ${_oneLine(e)}';
      }
      stdout.writeln(outcome);
    }

    if (failed > 0) {
      throw _CliError(
        targets.length == 1
            ? 'the saved session for ${targets.first} did not validate — '
                  'log in again, or check that the Hub is reachable'
            : '$failed of ${targets.length} saved sessions did not validate',
      );
    }
  }

  /// Connects to [hub] with [session] and returns the principal the Hub
  /// authenticated, or throws when the session no longer authenticates.
  /// Command-line `--ca` / `--insecure-skip-verify` override what the session
  /// remembers, so a moved CA can be checked without logging in again.
  Future<Principal?> _checkSession(
    String hub,
    StoredSession session,
    ArgResults args,
  ) async {
    final ca = args.wasParsed('ca') ? args['ca'] as String? : session.ca;
    final insecure =
        (args['insecure-skip-verify'] as bool? ?? false) ||
        session.insecureSkipVerify;
    final client = ClientRuntime(
      ClientConfig(
        hubUri: Uri.parse(hub),
        credentials: await session.toCredentialProvider(),
        connectionFactory: ioConnectionFactory(
          securityContext: _trustContextFromCa(ca),
          onBadCertificate: _badCertCallback(insecure: insecure, ca: ca),
        ),
      ),
    );
    try {
      await client.connect();
      return client.principal;
    } finally {
      await client.close();
    }
  }

  /// `omnyshell login --principal … --token/--key …`: authenticates and saves.
  Future<void> _login(ArgResults args) async {
    final credentials = await _credentialsFrom(_ArgOptions(args));
    final hubUri = Uri.parse(args['hub'] as String);
    final ca = args['ca'] as String?;

    // Validate the credentials by performing the real auth handshake.
    final client = ClientRuntime(
      ClientConfig(
        hubUri: hubUri,
        credentials: credentials,
        connectionFactory: ioConnectionFactory(
          securityContext: _trustContextFromCa(ca),
          onBadCertificate: _badCertCallbackFromArgs(_ArgOptions(args)),
        ),
      ),
    );
    try {
      await client.connect();
    } on Object catch (e) {
      throw _CliError('login failed: $e');
    } finally {
      await client.close();
    }

    final principal = args['principal'] as String;
    final token = args['token'] as String?;
    final keyPath = args['key'] as String?;

    // If the login skipped TLS verification, ask whether to remember that so
    // future commands reusing this session also skip it (otherwise they would
    // verify normally and fail against the same untrusted cert).
    final usedInsecure = args['insecure-skip-verify'] as bool? ?? false;
    final rememberInsecure = usedInsecure && _confirmRememberInsecure(hubUri);

    final session = (token != null && token.isNotEmpty)
        ? StoredSession.token(
            principal: principal,
            token: token,
            ca: ca,
            insecureSkipVerify: rememberInsecure,
          )
        : StoredSession.publicKey(
            principal: principal,
            keyPath: File(keyPath!).absolute.path,
            ca: ca,
            insecureSkipVerify: rememberInsecure,
          );

    final store = await CredentialStore.load();
    store.sessions[hubUri.toString()] = session;
    store.defaultHub = hubUri.toString();
    await store.save();

    stdout.writeln('Logged in to $hubUri as $principal.');
    if (rememberInsecure) {
      stdout.writeln(
        'Stored --insecure-skip-verify for this session; future commands to '
        '$hubUri will skip TLS verification.',
      );
    }
  }
}

// --- logout ------------------------------------------------------------------

class LogoutCommand extends Command<void> {
  LogoutCommand() {
    argParser
      ..addOption('hub', help: 'Hub wss URL to log out of')
      ..addFlag('all', negatable: false, help: 'Remove every saved session.');
  }

  @override
  String get name => 'logout';

  @override
  String get description => 'Remove a saved Hub session.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell logout',
    'omnyshell logout --hub wss://hub.example.com:8443',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final store = await CredentialStore.load();

    if (args['all'] as bool) {
      if (store.sessions.isEmpty) {
        stdout.writeln('No saved sessions.');
        return;
      }
      final count = store.sessions.length;
      store.sessions.clear();
      store.defaultHub = null;
      await store.save();
      stdout.writeln('Removed $count saved session(s).');
      return;
    }

    final hub = args.wasParsed('hub')
        ? args['hub'] as String
        : store.defaultHub;
    if (hub == null) {
      throw _CliError('not logged in to any Hub (use --hub or --all)');
    }
    if (store.sessions.remove(hub) == null) {
      throw _CliError('no saved session for $hub');
    }
    if (store.defaultHub == hub) {
      store.defaultHub = store.sessions.keys.isEmpty
          ? null
          : store.sessions.keys.first;
    }
    await store.save();
    stdout.writeln('Logged out of $hub.');
  }
}

// --- dashboard (full-screen TUI) --------------------------------------------

/// The `omnyshell dashboard` command: a full-screen TUI over the CLI. Log in to
/// a Hub, browse nodes, open a node to see its info and sessions, and
/// resume / peek / detach / terminate a session — all without typing individual
/// commands. Built on the same TUI toolkit as `:ide` and driven through a
/// [DashboardBackend] implemented here over [ClientRuntime] + [CredentialStore].
class DashboardCommand extends Command<void> {
  DashboardCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'dashboard';

  @override
  String get description =>
      'Open the full-screen TUI dashboard (nodes, sessions, git credentials, '
      'tunnels, drive, AI).';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell dashboard',
    'omnyshell dashboard --hub wss://hub.example.com:8443 --principal alice',
  ]);

  @override
  Future<void> run() async {
    if (!stdout.hasTerminal || !stdin.hasTerminal) {
      throw _CliError('dashboard requires an interactive terminal.');
    }
    final args = argResults!;

    // Own the single stdin subscription for the whole process and rebroadcast
    // it: both the dashboard's Terminal and the resume/peek handoff read from
    // this one broadcast, so stdin is never listened to twice (it is
    // single-subscription and cannot be re-listened after cancel).
    final inputController = StreamController<List<int>>.broadcast();
    final stdinSub = stdin.listen(
      inputController.add,
      onError: inputController.addError,
      onDone: inputController.close,
    );

    final backend = _CliDashboardBackend(
      input: inputController.stream,
      seedCa: args['ca'] as String?,
      seedInsecure: args['insecure-skip-verify'] as bool? ?? false,
    );
    final app = DashboardApp(
      terminal: Terminal(inputOverride: inputController.stream),
      backend: backend,
      seedHub: args.wasParsed('hub') ? args['hub'] as String : null,
      seedPrincipal: args['principal'] as String?,
    );
    try {
      await app.run();
    } finally {
      await backend.close();
      await stdinSub.cancel();
      await inputController.close();
    }
  }
}

/// The `dart:io` implementation of [DashboardBackend]: authenticates and stores
/// logins via [CredentialStore], talks to the Hub over a [ClientRuntime], and
/// hands the real terminal to [_runInteractiveSession] (resume) or a one-shot
/// screen dump (peek). It keeps at most one active connection.
class _CliDashboardBackend implements DashboardBackend {
  _CliDashboardBackend({
    required this.input,
    this.seedCa,
    this.seedInsecure = false,
  });

  /// The shared stdin broadcast owned by the command: both the dashboard's
  /// [Terminal] and the resume/peek handoff read from it, so stdin is listened
  /// to exactly once for the whole process (it is single-subscription).
  final Stream<List<int>> input;

  /// A `--ca` passed on the command line, overriding the saved session's CA.
  final String? seedCa;

  /// A `--insecure-skip-verify` passed on the command line, forcing insecure TLS
  /// on top of whatever the saved session remembered.
  final bool seedInsecure;

  ClientRuntime? _client;
  String? _connectedHub;

  @override
  String? get connectedHub => _connectedHub;

  @override
  bool get isConnected => _client?.isConnected ?? false;

  @override
  Principal? get principal => _client?.principal;

  @override
  Future<AuthSnapshot> authSnapshot() async {
    final store = await CredentialStore.load();
    final logins = <SavedLogin>[
      for (final entry in store.sessions.entries)
        SavedLogin(
          hubUrl: entry.key,
          principal: entry.value.principal,
          method: entry.value.method,
          insecure: entry.value.insecureSkipVerify,
          isDefault: entry.key == store.defaultHub,
        ),
    ];
    return AuthSnapshot(defaultHub: store.defaultHub, logins: logins);
  }

  @override
  Future<Principal?> connect(String hubUrl) async {
    final store = await CredentialStore.load();
    final session = store.sessions[hubUrl];
    if (session == null) {
      throw _CliError('no saved session for $hubUrl');
    }
    final ca = seedCa ?? session.ca;
    final insecure = seedInsecure || session.insecureSkipVerify;
    final client = ClientRuntime(
      ClientConfig(
        hubUri: Uri.parse(hubUrl),
        credentials: await session.toCredentialProvider(),
        connectionFactory: ioConnectionFactory(
          securityContext: _trustContextFromCa(ca),
          onBadCertificate: _badCertCallback(insecure: insecure, ca: ca),
        ),
      ),
    );
    await client.connect();
    await _swap(client, hubUrl);
    return client.principal;
  }

  @override
  Future<Principal?> login(LoginRequest req) async {
    final hubUri = Uri.parse(req.hub);
    final CredentialProvider credentials;
    if (req.method == LoginMethod.token) {
      credentials = TokenCredentialProvider(
        principal: req.principal,
        token: req.secret,
      );
    } else {
      final seed = base64.decode(
        base64.normalize(File(req.secret).readAsStringSync().trim()),
      );
      final keyPair = await Ed25519().newKeyPairFromSeed(seed);
      credentials = PublicKeyCredentialProvider(
        principal: req.principal,
        keyPair: keyPair,
      );
    }
    final ca = req.ca;
    final client = ClientRuntime(
      ClientConfig(
        hubUri: hubUri,
        credentials: credentials,
        connectionFactory: ioConnectionFactory(
          securityContext: _trustContextFromCa(ca),
          onBadCertificate: _badCertCallback(insecure: req.insecure, ca: ca),
        ),
      ),
    );
    await client.connect();

    final store = await CredentialStore.load();
    store.sessions[hubUri.toString()] = req.method == LoginMethod.token
        ? StoredSession.token(
            principal: req.principal,
            token: req.secret,
            ca: ca,
            insecureSkipVerify: req.insecure,
          )
        : StoredSession.publicKey(
            principal: req.principal,
            keyPath: File(req.secret).absolute.path,
            ca: ca,
            insecureSkipVerify: req.insecure,
          );
    store.defaultHub = hubUri.toString();
    await store.save();

    await _swap(client, hubUri.toString());
    return client.principal;
  }

  @override
  Future<void> logout(String hubUrl) async {
    final store = await CredentialStore.load();
    store.sessions.remove(hubUrl);
    if (store.defaultHub == hubUrl) {
      store.defaultHub = store.sessions.keys.isEmpty
          ? null
          : store.sessions.keys.first;
    }
    await store.save();
    if (_connectedHub == hubUrl) {
      await _client?.close();
      _client = null;
      _connectedHub = null;
    }
  }

  ClientRuntime get _requireClient {
    final client = _client;
    if (client == null) throw _CliError('not connected to a Hub');
    return client;
  }

  @override
  Future<List<NodeDescriptor>> listNodes() => _requireClient.listNodes();

  @override
  Future<HubInfo> hubInfo() => _requireClient.hubInfo();

  @override
  Future<List<DetachedSessionInfo>> listSessions(String nodeId) =>
      _requireClient.listSessions(nodeId: nodeId);

  @override
  Future<void> newSession(String nodeId) async {
    final client = _requireClient;
    final descriptor = await _describeNode(client, nodeId);
    final pty = _terminalPty();
    final session = await client.openSession(
      nodeId: nodeId,
      mode: SessionMode.shell,
      pty: pty,
    );
    await _runInteractiveSession(
      client: client,
      descriptor: descriptor,
      session: session,
      nodeId: nodeId,
      pty: pty,
      inputOverride: input,
    );
  }

  @override
  Future<DashboardActionResult> detachSession(
    String nodeId,
    String sessionRef, {
    Duration? timeout,
  }) async {
    final r = await _requireClient.detachActiveSession(
      nodeId: nodeId,
      sessionRef: sessionRef,
      timeout: timeout,
    );
    return DashboardActionResult(ok: r.ok, message: r.message);
  }

  @override
  Future<DashboardActionResult> killSession(
    String nodeId,
    String sessionRef,
  ) async {
    final r = await _requireClient.killSession(
      nodeId: nodeId,
      sessionRef: sessionRef,
    );
    return DashboardActionResult(ok: r.ok, message: r.message);
  }

  @override
  Future<void> resumeSession(String nodeId, String sessionRef) async {
    final client = _requireClient;
    final descriptor = await _describeNode(client, nodeId);
    final pty = _terminalPty();
    final RemoteSession session;
    try {
      session = await client.resumeSession(
        nodeId: nodeId,
        sessionId: sessionRef,
        pty: pty,
      );
    } on SessionRejectedException catch (e) {
      stdout.writeln('cannot resume session: ${e.message}');
      await _waitForKey();
      return;
    }
    await _runInteractiveSession(
      client: client,
      descriptor: descriptor,
      session: session,
      nodeId: nodeId,
      pty: pty,
      resumedInAltScreen: session.resumedInAltScreen,
      inputOverride: input,
    );
  }

  @override
  Future<void> peekSession(String nodeId, String sessionRef) async {
    final result = await _requireClient.peekSession(
      nodeId: nodeId,
      sessionRef: sessionRef,
    );
    if (!result.ok) {
      stdout.writeln(result.message);
    } else {
      stdout.writeln(
        '-- session $sessionRef${result.altScreen ? ' (full-screen)' : ''} --',
      );
      // The captured screen carries its own alt-screen/SGR sequences; the reset
      // stops colours from bleeding into the prompt afterwards.
      stdout.add(result.screen);
      stdout.write('\x1b[0m\n');
    }
    stdout.write('\n-- press any key to return to the dashboard --');
    await _waitForKey();
  }

  // ---- Tunnels -------------------------------------------------------------

  @override
  Future<List<TunnelInfo>> listTunnels() => _requireClient.listTunnels();

  @override
  Future<DashboardActionResult> openTunnel({
    required String nodeId,
    required int targetPort,
    int? publicPort,
    bool local = false,
    bool secure = false,
    TunnelProtocol protocol = TunnelProtocol.tcp,
    TunnelCacheOptions? cache,
  }) async {
    final client = _requireClient;
    try {
      final t = await client.openTunnel(
        nodeId: nodeId,
        targetPort: targetPort,
        publicPort: publicPort,
        local: local,
        secure: secure,
        protocol: protocol,
        cache: cache,
      );
      final target = local
          ? 'localhost:${t.targetPort}'
          : '$nodeId:$targetPort';
      final downgraded = protocol != t.protocol
          ? ' (Hub does not support ${protocol.wireName}; opened as '
                '${t.protocol.wireName})'
          : '';
      final notes = describeTunnelHttp(t, requestedCache: cache);
      // A local tunnel keeps serving over this dashboard's live connection, so
      // (unlike the CLI) there is nothing to block on here.
      return DashboardActionResult(
        ok: true,
        message:
            'Tunnel ${t.shortId}: ${t.publicAddress(client.config.hubUri.host)}'
            ' -> $target$downgraded'
            '${notes.isEmpty ? '' : ' · ${notes.join(' · ')}'}',
      );
    } on TunnelRejectedException catch (e) {
      return DashboardActionResult(ok: false, message: e.message);
    }
  }

  @override
  Future<DashboardActionResult> closeTunnel(String tunnelRef) async {
    final r = await _requireClient.closeTunnel(tunnelRef);
    return DashboardActionResult(
      ok: r.ok,
      message: r.ok ? 'Tunnel closed.' : r.message,
    );
  }

  // ---- Drive ---------------------------------------------------------------

  @override
  Future<List<MountRecord>> listMounts() async {
    final store = await MountStore.load();
    return store.mounts.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  }

  @override
  Future<MountRecord> mountDirectory({
    required String localDir,
    required String target,
    String? name,
    bool rw = false,
    bool initialSync = true,
    List<String> include = const [],
    List<String> exclude = const [],
  }) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      final t = _parseTarget(target);
      final explicit = (include.isEmpty && exclude.isEmpty)
          ? null
          : PathFilter(include: include, exclude: exclude);
      final filter = await resolveDirMountFilter(
        localDir: localDir,
        explicit: explicit,
      );
      return await mgr.mountDirectory(
        localDir: localDir,
        nodeId: t.nodeId,
        remotePath: t.remotePath,
        name: name,
        readWrite: rw,
        initialSync: initialSync,
        filter: filter,
      );
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<MountRecord> mountGit({
    required String url,
    required String target,
    String? name,
    String? branch,
    int? depth,
    bool rw = false,
  }) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      final t = _parseTarget(target);
      return await mgr.mountGit(
        url: url,
        nodeId: t.nodeId,
        remotePath: t.remotePath,
        name: name,
        branch: branch,
        depth: depth,
        readWrite: rw,
      );
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<SyncOutcome> syncMount(
    String mountId, {
    DriveSyncDirection direction = DriveSyncDirection.auto,
  }) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      return await mgr.sync(mountId, direction: _syncDirection(direction));
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<DriveChanges> mountConflicts(
    String mountId, {
    bool includeDiffs = false,
  }) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      return await mgr.conflicts(mountId, includeDiffs: includeDiffs);
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<FileDiff> diffFile(String mountId, String path) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      return await mgr.diffFile(mountId, path);
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<SyncOutcome> resolveMount(
    String mountId, {
    required String strategy,
  }) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      return await mgr.resolve(mountId, strategy: strategy);
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<FileResolveOutcome> resolveFile(
    String mountId,
    String path, {
    required String strategy,
  }) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      return await mgr.resolveFile(mountId, path, strategy: strategy);
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<MountRecord> remount(String mountId) async {
    final client = _requireClient;
    try {
      final mgr = await DriveManager.open(client);
      return await mgr.remount(mountId);
    } on DriveException catch (e) {
      throw _CliError(e.message);
    }
  }

  @override
  Future<DashboardActionResult> unmount(
    String mountId, {
    bool syncFirst = false,
    bool keepRemote = true,
  }) async {
    try {
      // Only a final sync or remote cleanup needs the node; otherwise just drop
      // the local record (mirrors the CLI's fast path).
      if (!syncFirst && keepRemote) {
        final store = await MountStore.load();
        if (store.mounts.remove(mountId) == null) {
          return DashboardActionResult(
            ok: false,
            message: 'no such mount: $mountId',
          );
        }
        await store.save();
        return DashboardActionResult(ok: true, message: 'Unmounted $mountId.');
      }
      final mgr = await DriveManager.open(_requireClient);
      await mgr.unmount(mountId, syncFirst: syncFirst, keepRemote: keepRemote);
      return DashboardActionResult(ok: true, message: 'Unmounted $mountId.');
    } on DriveException catch (e) {
      return DashboardActionResult(ok: false, message: e.message);
    }
  }

  @override
  Future<void> watchMount(String mountId) async {
    final client = _requireClient;
    final mgr = await DriveManager.open(client);
    final done = Completer<void>();
    late StreamSubscription<ProcessSignal> sub;
    sub = ProcessSignal.sigint.watch().listen((_) {
      if (!done.isCompleted) done.complete();
    });
    final bar = SyncProgressBar();
    stdout.writeln('Watching $mountId — press Ctrl-C to stop.');
    try {
      await mgr.watch(
        mountId,
        until: done.future,
        log: (m) {
          bar.finish();
          stdout.writeln(m);
        },
        onProgress: bar.update,
      );
    } on DriveException catch (e) {
      stdout.writeln('drive: ${e.message}');
    } finally {
      bar.finish();
      await sub.cancel();
    }
  }

  @override
  Future<List<DriveCredentialEntry>> listGitCredentials(String nodeId) async {
    final res = await _requireClient.driveCredentialList(nodeId: nodeId);
    if (!res.ok) throw _CliError(res.message);
    return res.entries;
  }

  @override
  Future<DashboardActionResult> addGitCredential(
    String nodeId, {
    required String host,
    String? pat,
    String? username,
    String? password,
  }) async {
    final Map<String, dynamic> credential;
    if (pat != null && pat.isNotEmpty) {
      credential = GitPat(
        token: pat,
        username: (username == null || username.isEmpty)
            ? 'x-access-token'
            : username,
      ).toJson();
    } else if (username != null &&
        username.isNotEmpty &&
        password != null &&
        password.isNotEmpty) {
      credential = GitUserPass(username: username, password: password).toJson();
    } else {
      return const DashboardActionResult(
        ok: false,
        message: 'Provide a PAT, or a username and password.',
      );
    }
    final res = await _requireClient.driveCredentialAdd(
      nodeId: nodeId,
      host: host,
      credential: credential,
    );
    return DashboardActionResult(ok: res.ok, message: res.message);
  }

  @override
  Future<DashboardActionResult> removeGitCredential(
    String nodeId, {
    required String host,
  }) async {
    final res = await _requireClient.driveCredentialRemove(
      nodeId: nodeId,
      host: host,
    );
    return DashboardActionResult(ok: res.ok, message: res.message);
  }

  /// Maps the port's [DriveSyncDirection] onto OmnyDrive's [SyncDirection]
  /// (`auto` = null = reconcile both sides).
  SyncDirection? _syncDirection(DriveSyncDirection d) => switch (d) {
    DriveSyncDirection.auto => null,
    DriveSyncDirection.push => SyncDirection.push,
    DriveSyncDirection.pull => SyncDirection.pull,
  };

  // ---- AI ------------------------------------------------------------------

  @override
  Future<AiConfigDescription> aiDescribe() async => AiConfigIo.describe();

  @override
  Future<void> aiConfig({
    AiProviderKind? provider,
    String? model,
    String? plannerModel,
    String? executorModel,
    String? explainerModel,
    String? apiKey,
    AgentMode? mode,
    String? language,
    String? baseUrl,
    int? maxSteps,
  }) async {
    AiConfigIo.write(
      provider: provider,
      model: model,
      plannerModel: plannerModel,
      executorModel: executorModel,
      explainerModel: explainerModel,
      apiKey: apiKey,
      mode: mode,
      language: language,
      baseUrl: baseUrl,
      maxSteps: maxSteps,
    );
  }

  @override
  Future<List<AiModelCheck>> aiTest() async {
    final cfg = AiConfigIo.load();
    if (cfg == null) {
      throw _CliError(
        'AI is not configured. Set a key (ANTHROPIC_API_KEY / OPENAI_API_KEY / '
        'GEMINI_API_KEY) or configure it from the AI tab.',
      );
    }
    final models = <String>{
      cfg.modelFor(AgentPhase.planning),
      cfg.modelFor(AgentPhase.executing),
    }.toList();
    final provider = providerFor(cfg, http.Client());
    try {
      return await validateModels(provider, models);
    } finally {
      provider.close();
    }
  }

  @override
  Future<void> close() async {
    await _client?.close();
    _client = null;
    _connectedHub = null;
  }

  /// Looks up the descriptor for [nodeId] among the visible nodes.
  Future<NodeDescriptor> _describeNode(
    ClientRuntime client,
    String nodeId,
  ) async {
    final nodes = await client.listNodes();
    return nodes.firstWhere(
      (n) => n.id.value == nodeId,
      orElse: () => throw _CliError('node not found: $nodeId'),
    );
  }

  /// The local terminal's PTY spec (type + geometry), or null without a TTY.
  PtySpec? _terminalPty() => stdout.hasTerminal
      ? PtySpec(
          term: Platform.environment['TERM'] ?? 'xterm-256color',
          cols: stdout.terminalColumns,
          rows: stdout.terminalLines,
        )
      : null;

  /// Makes [client] the active connection, closing the previous one.
  Future<void> _swap(ClientRuntime client, String hubUrl) async {
    final old = _client;
    _client = client;
    _connectedHub = hubUrl;
    if (old != null && !identical(old, client)) await old.close();
  }

  /// Waits for a single keypress on the shared [input] stream, briefly enabling
  /// raw mode so it does not wait for Enter. Returns immediately when the stream
  /// ends. The dashboard has released the terminal, so [input] has no other
  /// listener while this runs.
  Future<void> _waitForKey() async {
    bool? prevEcho;
    bool? prevLine;
    try {
      prevEcho = stdin.echoMode;
      prevLine = stdin.lineMode;
      stdin.echoMode = false;
      stdin.lineMode = false;
    } on Object {
      // No TTY or a platform that rejects the mode change: read line-buffered.
    }
    final done = Completer<void>();
    final sub = input.listen(
      (_) {
        if (!done.isCompleted) done.complete();
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    try {
      await done.future;
    } finally {
      await sub.cancel();
      try {
        if (prevEcho != null) stdin.echoMode = prevEcho;
        if (prevLine != null) stdin.lineMode = prevLine;
      } on Object {
        // Best-effort restore.
      }
    }
  }
}

// --- cert gen ----------------------------------------------------------------

class CertCommand extends Command<void> {
  CertCommand() {
    addSubcommand(CertGenCommand());
  }

  @override
  String get name => 'cert';

  @override
  String get description => 'Generate and manage TLS certificates.';
}

class CertGenCommand extends Command<void> {
  CertGenCommand() {
    argParser
      ..addOption('out', defaultsTo: 'certs', help: 'Output directory')
      ..addMultiOption('host', help: 'Extra SAN hostname (repeatable)')
      ..addOption('cn', defaultsTo: 'localhost', help: 'Server certificate CN')
      ..addOption(
        'days',
        defaultsTo: '825',
        help: 'Server cert validity (days)',
      )
      ..addOption('ca-days', defaultsTo: '3650', help: 'CA validity (days)')
      ..addFlag('force', help: 'Overwrite existing certificates');
  }

  @override
  String get name => 'gen';

  @override
  String get description =>
      'Generate a CA + Hub server certificate '
      '(ca.crt/ca.key/server.crt/server.key).';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell cert gen --out certs --host hub.example.com',
    'omnyshell cert gen --cn hub.example.com --days 365 --force',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final GeneratedCertificates out;
    try {
      out = await CertGenerator.generate(
        outputDir: args['out'] as String,
        hosts: args['host'] as List<String>,
        commonName: args['cn'] as String,
        serverDays: int.parse(args['days'] as String),
        caDays: int.parse(args['ca-days'] as String),
        force: args['force'] as bool,
      );
    } on CertGeneratorException catch (e) {
      throw _CliError(e.message);
    }

    stdout
      ..writeln('Certificates written:')
      ..writeln('  ${out.serverCert}  (hub start --cert)')
      ..writeln('  ${out.serverKey}  (hub start --key)')
      ..writeln('  ${out.caCert}  (client/node --ca)')
      ..writeln()
      ..writeln('Start the Hub:')
      ..writeln('  omnyshell hub start \\')
      ..writeln('    --host 127.0.0.1 --port 8443 \\')
      ..writeln('    --cert ${out.serverCert} --key ${out.serverKey} \\')
      ..writeln('    --grant-token "alice:s3cr3t:admin"');
  }
}

// --- hub start ---------------------------------------------------------------

class HubCommand extends Command<void> {
  HubCommand() {
    addSubcommand(HubStartCommand());
    addSubcommand(HubInfoCommand());
  }

  @override
  String get name => 'hub';

  @override
  String get description => 'Run and manage a Hub.';
}

/// `omnyshell hub info` — describe the Hub you are connected to.
class HubInfoCommand extends Command<void> {
  HubInfoCommand() {
    _addConnectionOptions(argParser);
    argParser.addFlag(
      'json',
      negatable: false,
      help: 'Print the Hub description as JSON.',
    );
  }

  @override
  String get name => 'info';

  @override
  String get description =>
      'Show the connected Hub: version, OS, uptime and activity.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell hub info',
    'omnyshell hub info --hub wss://hub.example.com:8443 --json',
  ]);

  @override
  Future<void> run() async {
    final client = await _connectClient(argResults!);
    try {
      final HubInfo info;
      try {
        info = await client.hubInfo();
      } on HubTooOldException catch (e) {
        throw _CliError(e.message);
      }
      if (argResults!['json'] as bool) {
        stdout.writeln(const JsonEncoder.withIndent('  ').convert(info));
        return;
      }
      final sections = hubInfoSections(
        info,
        hubUrl: client.config.hubUri.toString(),
        principal: client.principal?.displayName,
      );
      hubInfoLines(sections).forEach(stdout.writeln);
    } finally {
      await client.close();
    }
  }
}

class HubStartCommand extends Command<void> {
  HubStartCommand() {
    _addHubOptions(argParser);
    _addConfigOption(argParser, 'hub');
  }

  @override
  String get name => 'start';

  @override
  String get description => 'Start the Hub (foreground).';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell hub start --cert certs/server.crt --key certs/server.key --grant-token "alice:s3cr3t:admin"',
    'omnyshell hub start --tls-dir ~/.letsencrypt/sites.menuici.com --grant-token "alice:s3cr3t:admin"',
    'omnyshell hub start --host 0.0.0.0 --port 8443 --authorized-keys ./authorized_keys --tunnel-port-range 20000-20100',
    'omnyshell hub start --config /etc/omnyshell/hub.yaml',
  ]);

  @override
  Future<void> run() async {
    // Flags over the config file (hub.yaml) over the built-in defaults.
    final args = _StartSettings.load(ServerRole.hub, argResults!);
    if (args.file case final file?) {
      stderr.writeln('Config: ${file.path}');
    }
    final mainTlsDir = _validateHubTls(args);
    final cert = args['cert'] as String?;
    final key = args['key'] as String?;

    // The leaf certificate bytes (fullchain.pem in directory mode, else --cert)
    // back the deterministic UID and the derived tunnel public host. In
    // directory mode the listener context is loaded and hot-reloaded by the
    // Hub, so no static SecurityContext is built here.
    final identityCert = mainTlsDir != null
        ? File('$mainTlsDir/fullchain.pem').readAsBytesSync()
        : File(cert!).readAsBytesSync();
    SecurityContext? context;
    if (mainTlsDir == null) {
      context = SecurityContext()
        ..useCertificateChain(cert!)
        ..usePrivateKey(key!);
    }

    final authenticators = <Authenticator>[];
    final authorizedKeys = args['authorized-keys'] as String?;
    if (authorizedKeys != null && authorizedKeys.isNotEmpty) {
      authenticators.add(
        PublicKeyAuthenticator(
          AuthorizedKeysStore.parse(File(authorizedKeys).readAsStringSync()),
        ),
      );
    }
    final tokens = <String, TokenGrant>{
      for (final grant in args.grants)
        grant.token: TokenGrant(
          principal: PrincipalId(grant.principal),
          roles: grant.roles,
        ),
    };
    if (tokens.isNotEmpty) authenticators.add(TokenAuthenticator(tokens));
    if (authenticators.isEmpty) throw _CliError(_hubAuthRequired);

    final rangeRaw = args['tunnel-port-range'] as String?;
    PortRange? tunnelRange;
    if (rangeRaw != null && rangeRaw.isNotEmpty) {
      try {
        tunnelRange = PortRange.parse(rangeRaw);
      } on Object catch (e) {
        throw _CliError('invalid --tunnel-port-range "$rangeRaw": $e');
      }
    }

    // The tunnel TLS directory defaults to the main --tls-dir when omitted, so
    // a single LetsEncrypt directory serves both the listener and secure
    // tunnels. An explicitly-supplied directory is validated here (the main one
    // was already validated by _validateHubTls).
    final tunnelTlsDirRaw = (args['tunnel-tls-dir'] as String?)?.trim();
    final tunnelTlsDir = (tunnelTlsDirRaw != null && tunnelTlsDirRaw.isNotEmpty)
        ? tunnelTlsDirRaw
        : mainTlsDir;
    if (tunnelTlsDir != null && tunnelTlsDir != mainTlsDir) {
      if (!File('$tunnelTlsDir/fullchain.pem').existsSync() ||
          !File('$tunnelTlsDir/privkey.pem').existsSync()) {
        throw _CliError(
          '--tunnel-tls-dir "$tunnelTlsDir" must contain fullchain.pem and '
          'privkey.pem',
        );
      }
    }

    // The public host advertised to tunnel clients defaults to the
    // certificate's DNS name (SAN, falling back to CN) when not set explicitly.
    var tunnelPublicHost =
        (args['tunnel-public-host'] as String?)?.trim() ?? '';
    if (tunnelPublicHost.isEmpty) {
      tunnelPublicHost = CertificateNames.primaryDnsName(identityCert) ?? '';
    }

    // AI provider config for the Hub's web-client proxy. Defaults to the file
    // written by `omnyshell ai config` (~/.omnyshell/ai.yaml); env vars
    // (ANTHROPIC_API_KEY / OPENAI_API_KEY / GEMINI_API_KEY, OMNYSHELL_AI_*)
    // are honored either way. Null when nothing resolves.
    final aiConfigPath = (args['ai-config'] as String?)?.trim();
    final aiConfig = AiConfigIo.load(
      path: (aiConfigPath != null && aiConfigPath.isNotEmpty)
          ? aiConfigPath
          : null,
    );

    int cacheLimit(String flag) {
      final raw = args[flag] as String;
      final v = parseByteSize(raw);
      if (v == null) throw _CliError('invalid --$flag "$raw" (e.g. 32MiB)');
      return v;
    }

    final cachePerTunnel = cacheLimit('tunnel-cache-max-per-tunnel');
    final cacheTotal = cacheLimit('tunnel-cache-max-total');
    // --compression overrides a file's `compression: false`.
    final compression =
        (args['compression'] as bool? ?? false) ||
        !(args['no-compression'] as bool);

    final hub = OmnyShellHub(
      HubConfig(
        host: args['host'] as String,
        port: int.parse(args['port'] as String),
        securityContext: context,
        tlsDirectory: mainTlsDir,
        identityCertificate: identityCert,
        authenticator: authenticators.length == 1
            ? authenticators.single
            : CompositeAuthenticator(authenticators),
        tunnelPortRange: tunnelRange,
        tunnelPublicHost: tunnelPublicHost,
        tunnelTlsDirectory: tunnelTlsDir,
        tunnelCacheMaxPerTunnel: cachePerTunnel,
        tunnelCacheMaxTotal: cacheTotal,
        compression: compression,
        aiConfig: aiConfig,
        logger: stderr.writeln,
      ),
    );
    stderr.writeln('OmnyShell Hub v$omnyShellVersion starting...');
    await hub.start();
    if (hub.uid != null) stdout.writeln('Hub UID: ${hub.uid}');
    stdout.writeln(
      'OmnyShell Hub listening on wss://${args['host']}:${hub.port}',
    );
    stdout.writeln(
      compression
          ? 'Output compression: enabled (shell and command sessions)'
          : 'Output compression: disabled',
    );
    stdout.writeln(
      tunnelRange == null
          ? 'Tunnels: disabled (set --tunnel-port-range to enable)'
          : 'Tunnels: enabled (public ports $tunnelRange'
                "${tunnelPublicHost.isNotEmpty ? ', host $tunnelPublicHost' : ''})"
                '${tunnelTlsDir != null ? ', TLS available (--secure)' : ''}',
    );
    if (tunnelRange != null) {
      stdout.writeln(
        cachePerTunnel == 0 || cacheTotal == 0
            ? 'Tunnel cache: disabled'
            : 'Tunnel cache: in memory, up to '
                  '${formatByteSize(cachePerTunnel)} per tunnel, '
                  '${formatByteSize(cacheTotal)} in total',
      );
    }
    stdout.writeln(
      aiConfig == null
          ? 'AI proxy: no default provider (proxies only with client-supplied '
                'keys)'
          : 'AI proxy: default provider ${aiConfig.provider.wireName} '
                '(${aiConfig.model})',
    );
    ProcessSignal.sigint.watch().listen((_) async {
      stdout.writeln('\nShutting down...');
      await hub.stop();
      exit(0);
    });
    await Completer<void>().future; // run until interrupted
  }
}

// --- node start --------------------------------------------------------------

class NodeCommand extends Command<void> {
  NodeCommand() {
    addSubcommand(NodeStartCommand());
    addSubcommand(NodeProfileCommand());
  }

  @override
  String get name => 'node';

  @override
  String get description => 'Run and manage a Node.';
}

/// `omnyshell drive credential` — manage git credentials used to clone/pull
/// private git drives. Two modes, chosen explicitly:
///
///  * `--local` — manage credentials on **this node host**
///    (`~/.omnyshell/git-credentials.json`, mode 600), with operator scope
///    control (`--global`, the default, or `--for-principal <p>`); supports SSH
///    keys.
///  * `--node <node>` — manage **your own** credentials on a remote node, over
///    the hub (HTTPS only). Scoped to the calling principal: the node stores
///    them under that principal and never reveals the global scope or another
///    principal's credentials.
///
/// Credentials always live only on the node — never sent to the hub, peers, or
/// serialized onto a drive. At mount time the node resolves a host's credential
/// principal-first, then falls back to the global one.
class DriveCredentialCommand extends Command<void> {
  DriveCredentialCommand() {
    addSubcommand(DriveCredentialAddCommand());
    addSubcommand(DriveCredentialListCommand());
    addSubcommand(DriveCredentialRemoveCommand());
  }

  @override
  String get name => 'credential';

  @override
  String get description =>
      'Manage git credentials for private git drives (local or remote).';
}

/// Adds the shared `--local`/`--node` mode selector plus the connection options
/// used in remote (`--node`) mode.
void _addCredentialTargetOptions(ArgParser p) {
  p
    ..addFlag(
      'local',
      negatable: false,
      help: 'Manage credentials on THIS node host.',
    )
    ..addOption(
      'node',
      help: 'Manage MY credentials on a remote node (over the hub).',
    );
  _addConnectionOptions(p);
}

/// Resolves the target mode, requiring exactly one of `--local` / `--node`.
({bool local, String? node}) _credentialTarget(ArgResults args) {
  final local = args['local'] as bool;
  final node = args['node'] as String?;
  if (local && node != null) {
    throw _CliError('Use either --local or --node <node>, not both.');
  }
  if (!local && node == null) {
    throw _CliError(
      'Specify --local (this node host) or --node <node> (remote over the hub).',
    );
  }
  return (local: local, node: node);
}

/// Builds an HTTPS credential (PAT or username/password) from [args].
GitCredential _httpsCredential(ArgResults args) {
  final pat = args['pat'] as String?;
  final username = args['username'] as String?;
  final password = args['password'] as String?;
  if (pat != null) {
    return GitPat(token: pat, username: username ?? 'x-access-token');
  }
  if (username != null && password != null) {
    return GitUserPass(username: username, password: password);
  }
  throw _CliError('Provide --pat, or --username with --password.');
}

/// Builds a credential for local mode, additionally allowing an SSH key.
GitCredential _localCredential(ArgResults args) {
  final sshKey = args['ssh-key'] as String?;
  if (sshKey != null) {
    return GitSshKey(
      keyPath: sshKey,
      passphrase: args['passphrase'] as String?,
    );
  }
  return _httpsCredential(args);
}

void _printLocalStore(GitCredentialStore store) {
  for (final host in store.hosts) {
    stdout.writeln('  $host  ${store.get(host)}');
  }
}

/// A human-readable scope suffix for local CLI messages.
String _scopeSuffix(String? principal) =>
    principal == null ? ' (global)' : ' (principal $principal)';

class DriveCredentialAddCommand extends Command<void> {
  DriveCredentialAddCommand() {
    argParser
      ..addOption('pat', help: 'HTTPS personal access token.')
      ..addOption(
        'username',
        help: 'HTTPS username (with --password, or to override the PAT user).',
      )
      ..addOption('password', help: 'HTTPS password (with --username).')
      ..addOption(
        'ssh-key',
        help: '(--local only) path to an SSH private key on the node host.',
      )
      ..addOption(
        'passphrase',
        help: '(--local only) SSH key passphrase (requires an ssh-agent).',
      )
      ..addFlag(
        'global',
        negatable: false,
        help: '(--local) node-wide scope (the default).',
      )
      ..addOption(
        'for-principal',
        help: '(--local) scope to a specific principal.',
      );
    _addCredentialTargetOptions(argParser);
  }

  @override
  String get name => 'add';

  @override
  String get description =>
      'Store a git credential for a host (e.g. github.com).';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell drive credential add github.com --pat <t> --node web-01',
    'omnyshell drive credential add github.com --username me --password <pw> --node web-01',
    'omnyshell drive credential add github.com --pat <t> --local',
    'omnyshell drive credential add github.com --ssh-key ~/.ssh/id_ed25519 --local',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final rest = args.rest;
    if (rest.isEmpty) {
      throw _CliError(
        'Usage: omnyshell drive credential add <host> '
        '(--pat <t> | --username <u> --password <p> [| --ssh-key <path> --local]) '
        '(--local | --node <node>)',
      );
    }
    final host = rest.first;
    final target = _credentialTarget(args);

    // Remote: caller-scoped, HTTPS only.
    if (target.node != null) {
      if ((args['ssh-key'] as String?) != null) {
        throw _CliError(
          '--ssh-key is not supported remotely (its path is node-side); '
          'use --local on the node host.',
        );
      }
      if ((args['for-principal'] as String?) != null ||
          args['global'] as bool) {
        throw _CliError(
          '--global/--for-principal apply only to --local; a remote credential '
          'is always scoped to your own principal.',
        );
      }
      final credential = _httpsCredential(args);
      final client = await _connectClient(args);
      try {
        final res = await client.driveCredentialAdd(
          nodeId: target.node!,
          host: host,
          credential: credential.toJson(),
        );
        if (!res.ok) {
          throw _CliError(
            res.message.isEmpty ? 'failed to store credential' : res.message,
          );
        }
        stdout.writeln(
          res.message.isEmpty
              ? 'Stored credential for $host on ${target.node}.'
              : res.message,
        );
      } finally {
        await client.close();
      }
      return;
    }

    // Local (node host).
    final forPrincipal = args['for-principal'] as String?;
    final credential = _localCredential(args);
    final creds = await NodeGitCredentials.load();
    creds.scopeFor(principal: forPrincipal).put(host, credential);
    await creds.save();
    stdout.writeln(
      'Stored $credential for $host${_scopeSuffix(forPrincipal)}.',
    );
  }
}

class DriveCredentialListCommand extends Command<void> {
  DriveCredentialListCommand() {
    argParser.addOption(
      'for-principal',
      help: '(--local) show only this principal.',
    );
    _addCredentialTargetOptions(argParser);
  }

  @override
  String get name => 'list';

  @override
  String get description => 'List git credentials (secrets masked).';

  @override
  Future<void> run() async {
    final args = argResults!;
    final target = _credentialTarget(args);

    // Remote: only the caller's own credentials.
    if (target.node != null) {
      final client = await _connectClient(args);
      try {
        final res = await client.driveCredentialList(nodeId: target.node!);
        if (!res.ok) {
          throw _CliError(
            res.message.isEmpty ? 'failed to list credentials' : res.message,
          );
        }
        if (res.entries.isEmpty) {
          stdout.writeln('No git credentials.');
          return;
        }
        for (final e in res.entries) {
          stdout.writeln('  ${e.host}  ${e.description}');
        }
      } finally {
        await client.close();
      }
      return;
    }

    // Local (node host).
    final forPrincipal = args['for-principal'] as String?;
    final creds = await NodeGitCredentials.load();
    if (forPrincipal != null) {
      final store = creds.storeFor(forPrincipal);
      if (store == null || store.hosts.isEmpty) {
        stdout.writeln('No git credentials for principal $forPrincipal.');
        return;
      }
      _printLocalStore(store);
      return;
    }
    final hasGlobal = creds.global.hosts.isNotEmpty;
    final principals = creds.principals;
    if (!hasGlobal && principals.isEmpty) {
      stdout.writeln('No git credentials.');
      return;
    }
    if (hasGlobal) {
      stdout.writeln('[global]');
      _printLocalStore(creds.global);
    }
    for (final p in principals) {
      stdout.writeln('[principal: $p]');
      _printLocalStore(creds.storeFor(p)!);
    }
  }
}

class DriveCredentialRemoveCommand extends Command<void> {
  DriveCredentialRemoveCommand() {
    argParser.addOption(
      'for-principal',
      help: '(--local) scope to a specific principal.',
    );
    _addCredentialTargetOptions(argParser);
  }

  @override
  String get name => 'remove';

  @override
  String get description => 'Remove a stored git credential for a host.';

  @override
  Future<void> run() async {
    final args = argResults!;
    final rest = args.rest;
    if (rest.isEmpty) {
      throw _CliError(
        'Usage: omnyshell drive credential remove <host> (--local | --node <node>)',
      );
    }
    final host = rest.first;
    final target = _credentialTarget(args);

    // Remote: caller-scoped.
    if (target.node != null) {
      if ((args['for-principal'] as String?) != null) {
        throw _CliError('--for-principal applies only to --local.');
      }
      final client = await _connectClient(args);
      try {
        final res = await client.driveCredentialRemove(
          nodeId: target.node!,
          host: host,
        );
        if (!res.ok) {
          throw _CliError(
            res.message.isEmpty
                ? 'no credential stored for $host'
                : res.message,
          );
        }
        stdout.writeln(
          res.message.isEmpty
              ? 'Removed credential for $host on ${target.node}.'
              : res.message,
        );
      } finally {
        await client.close();
      }
      return;
    }

    // Local (node host).
    final forPrincipal = args['for-principal'] as String?;
    final creds = await NodeGitCredentials.load();
    final store = forPrincipal == null
        ? creds.global
        : creds.storeFor(forPrincipal);
    if (store == null || !store.remove(host)) {
      throw _CliError(
        'No credential stored for $host${_scopeSuffix(forPrincipal)}.',
      );
    }
    await creds.save();
    stdout.writeln(
      'Removed credential for $host${_scopeSuffix(forPrincipal)}.',
    );
  }
}

/// Resolves the shell whose rc the profile sync reads (and sessions run):
/// `--shell` override, else `$SHELL` (`%COMSPEC%` on Windows).
String _resolveNodeShell(String? override) {
  if (override != null && override.trim().isNotEmpty) return override;
  if (Platform.isWindows) {
    return Platform.environment['COMSPEC'] ?? 'cmd.exe';
  }
  final shell = Platform.environment['SHELL'];
  return (shell != null && shell.trim().isNotEmpty) ? shell : '/bin/sh';
}

/// Resolves the node user's home directory, letting the node profile's `HOME`
/// override the process environment.
///
/// The backends fall back to the user's home by themselves now, so this exists
/// only for that override. `existingUserHome` does the resolving — including
/// the password-database lookup a service-run node needs, and the check that
/// the directory is actually there.
String? _resolveNodeHome(Map<String, String> env) =>
    existingUserHome(environment: {...Platform.environment, ...env});

/// Resolves the optional working-directory positional of `omnyshell local` and
/// `omnyshell ide` ([command] names the one being run, for the error messages).
///
/// [rest] is the command's positional arguments. With none, returns [fallback]
/// (the home directory for `local`, the current one for `ide`). With one,
/// resolves it: `.` is the current directory, `~`/`~/…` expands `HOME`, and a
/// relative path is made absolute against the current directory; the result
/// must be an existing directory. More than one positional, or a missing
/// directory, throws a [_CliError].
String? _resolveLocalStartDir(
  List<String> rest, {
  String? fallback,
  String command = 'local',
}) {
  if (rest.isEmpty) return fallback;
  if (rest.length > 1) {
    throw _CliError('omnyshell $command takes at most one directory argument');
  }
  var path = rest.first;
  if (path == '.' || path.isEmpty) {
    path = Directory.current.path;
  } else if (path == '~' || path.startsWith('~/')) {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null) {
      path = path == '~' ? home : p.join(home, path.substring(2));
    }
  }
  path = p.normalize(p.absolute(path));
  if (!Directory(path).existsSync()) {
    throw _CliError('omnyshell $command: no such directory: ${rest.first}');
  }
  return path;
}

/// On an interactive (TTY) start, offers to refresh the profile PATH from the
/// operator's shell rc; on a non-interactive start, prints a one-line hint and
/// leaves the profile untouched.
Future<void> _maybeSyncNodeProfile({
  required String profilePath,
  required String shell,
  required bool disabled,
}) async {
  if (disabled || Platform.isWindows) return;
  final interactive = stdin.hasTerminal && stdout.hasTerminal;
  if (!interactive) {
    stderr.writeln(
      "hint: run 'omnyshell node profile sync' to load PATH from "
      '${rcFileFor(shell)}',
    );
    return;
  }
  await _runProfileSync(
    profilePath: profilePath,
    shell: shell,
    assumeYes: false,
    quietWhenUnchanged: true,
    // The start flow re-loads the profile right after, so no restart is needed.
    reportRestart: false,
  );
}

/// Captures the rc PATH and, when it differs from the stored profile, shows the
/// change and (unless [assumeYes]) prompts before writing `profile.yaml`.
Future<void> _runProfileSync({
  required String profilePath,
  required String shell,
  required bool assumeYes,
  bool quietWhenUnchanged = false,
  bool reportRestart = true,
}) async {
  final rawCaptured = await captureLoginPath(shell: shell);
  if (rawCaptured == null) {
    if (!quietWhenUnchanged) {
      stderr.writeln('Could not capture PATH from $shell.');
    }
    return;
  }
  // Drop any duplicate entries so the exported profile PATH stays unique.
  final captured = uniquePath(rawCaptured);

  final current = NodeProfile.load(path: profilePath).env['PATH'];
  final diff = pathDiff(current, captured);
  if (!diff.changed) {
    if (!quietWhenUnchanged) stdout.writeln('Node PATH already up to date.');
    return;
  }

  stdout.writeln(
    'Detected PATH from your shell profile (${rcFileFor(shell)}):',
  );
  for (final entry in diff.added) {
    stdout.writeln('  + $entry');
  }
  for (final entry in diff.removed) {
    stdout.writeln('  - $entry');
  }

  if (!assumeYes) {
    stdout.write('Update $profilePath? [y/N] ');
    final answer = stdin.readLineSync()?.trim().toLowerCase();
    if (answer != 'y' && answer != 'yes') {
      stdout.writeln('Skipped; profile unchanged.');
      return;
    }
  }

  NodeProfile.writePath(profilePath, captured);
  stdout.writeln('Updated $profilePath');
  if (reportRestart) {
    stdout.writeln(
      'A running node applies the new PATH to new sessions; open sessions '
      'keep theirs.',
    );
  }
}

/// `omnyshell node profile …` — manage the node env profile.
class NodeProfileCommand extends Command<void> {
  NodeProfileCommand() {
    addSubcommand(NodeProfileSyncCommand());
    addSubcommand(NodeProfileEnvCommand());
    addSubcommand(NodeProfilePathCommand());
  }

  @override
  String get name => 'profile';

  @override
  String get description =>
      'Manage the node env profile (~/.omnyshell/profile.yaml).';
}

/// `omnyshell node profile sync` — refresh the profile PATH from the shell rc.
class NodeProfileSyncCommand extends Command<void> {
  NodeProfileSyncCommand() {
    argParser
      ..addOption('shell', help: 'Shell whose rc to read (default \$SHELL)')
      ..addOption(
        'profile',
        help: 'Profile path (default ~/.omnyshell/profile.yaml)',
      )
      ..addFlag(
        'yes',
        abbr: 'y',
        negatable: false,
        help: 'Write without prompting for confirmation.',
      );
  }

  @override
  String get name => 'sync';

  @override
  String get description =>
      'Derive PATH from your shell rc and write it to the node profile.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell node profile sync',
    'omnyshell node profile sync --shell zsh -y',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    await _runProfileSync(
      profilePath: (args['profile'] as String?) ?? NodeProfile.defaultPath(),
      shell: _resolveNodeShell(args['shell'] as String?),
      assumeYes: args['yes'] as bool,
    );
  }
}

/// Adds the `--profile` option shared by the `node profile env|path`
/// subcommands.
void _addProfileOption(ArgParser parser) => parser.addOption(
  'profile',
  help: 'Profile path (default ~/.omnyshell/profile.yaml)',
);

/// The profile path a `node profile env|path` subcommand was given.
String _profilePathArg(ArgResults args) =>
    (args['profile'] as String?) ?? NodeProfile.defaultPath();

/// The single positional [what] of a `node profile` subcommand, or a usage
/// error naming it.
List<String> _profileArgs(ArgResults args, int count, String what) {
  final rest = args.rest;
  if (rest.length != count) throw _CliError('expected $what');
  return rest;
}

/// Runs a profile read or edit [op], turning the `FormatException` a malformed
/// profile raises into a [_CliError] (`error: "env" in … must be a mapping`)
/// instead of an uncaught stack trace. Used by every `node profile env|path`
/// subcommand.
T _profileOp<T>(T Function() op) {
  try {
    return op();
  } on FormatException catch (e) {
    throw _CliError(e.message);
  }
}

/// Note printed after a profile edit: who sees it and when.
const _profileAppliesNote =
    'A running node applies it to new sessions; open sessions keep theirs.';

/// `omnyshell node profile env …` — the profile's environment variables.
class NodeProfileEnvCommand extends Command<void> {
  NodeProfileEnvCommand() {
    addSubcommand(_NodeProfileEnvListCommand());
    addSubcommand(_NodeProfileEnvSetCommand());
    addSubcommand(_NodeProfileEnvRemoveCommand());
  }

  @override
  String get name => 'env';

  @override
  String get description =>
      'List, set or remove variables applied to every session on this node.';
}

class _NodeProfileEnvListCommand extends Command<void> {
  _NodeProfileEnvListCommand() {
    _addProfileOption(argParser);
  }

  @override
  String get name => 'list';

  @override
  String get description => 'List the profile variables, as written.';

  @override
  Future<void> run() async {
    final path = _profilePathArg(argResults!);
    final env = _profileOp(() => NodeProfile.readRaw(path));
    if (env.isEmpty) {
      stdout.writeln('No variables in $path');
      return;
    }
    for (final e in env.entries) {
      stdout.writeln('${e.key}=${e.value}');
    }
  }
}

class _NodeProfileEnvSetCommand extends Command<void> {
  _NodeProfileEnvSetCommand() {
    _addProfileOption(argParser);
  }

  @override
  String get name => 'set';

  @override
  String get description =>
      r'Set a variable (values may reference others: ${HOME}/bin).';

  @override
  String get invocation => 'omnyshell node profile env set <NAME> <VALUE>';

  @override
  Future<void> run() async {
    final [name, value] = _profileArgs(argResults!, 2, 'NAME VALUE');
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
      throw _CliError('not a variable name: $name');
    }
    final path = _profilePathArg(argResults!);
    _profileOp(() => NodeProfile.writeEnv(path, name, value));
    stdout.writeln('Set $name in $path');
    stdout.writeln(_profileAppliesNote);
  }
}

class _NodeProfileEnvRemoveCommand extends Command<void> {
  _NodeProfileEnvRemoveCommand() {
    _addProfileOption(argParser);
  }

  @override
  String get name => 'remove';

  @override
  List<String> get aliases => const ['rm', 'unset'];

  @override
  String get description => 'Remove a variable from the profile.';

  @override
  String get invocation => 'omnyshell node profile env remove <NAME>';

  @override
  Future<void> run() async {
    final [name] = _profileArgs(argResults!, 1, 'NAME');
    final path = _profilePathArg(argResults!);
    if (!_profileOp(() => NodeProfile.removeEnv(path, name))) {
      stdout.writeln('$name is not in $path');
      return;
    }
    stdout.writeln('Removed $name from $path');
    stdout.writeln(_profileAppliesNote);
  }
}

/// `omnyshell node profile path …` — the profile's `PATH`, entry by entry.
class NodeProfilePathCommand extends Command<void> {
  NodeProfilePathCommand() {
    addSubcommand(_NodeProfilePathListCommand());
    addSubcommand(_NodeProfilePathEditCommand(add: true));
    addSubcommand(_NodeProfilePathEditCommand(add: false));
  }

  @override
  String get name => 'path';

  @override
  String get description => "List or edit the profile's PATH entries.";
}

class _NodeProfilePathListCommand extends Command<void> {
  _NodeProfilePathListCommand() {
    _addProfileOption(argParser);
  }

  @override
  String get name => 'list';

  @override
  String get description => "List the profile's PATH entries, as written.";

  @override
  Future<void> run() async {
    final path = _profilePathArg(argResults!);
    final value = _profileOp(() => NodeProfile.readRaw(path))['PATH'];
    if (value == null) {
      stdout.writeln("$path sets no PATH (sessions inherit the node's own).");
      return;
    }
    final os = NodeOs.of(Platform.operatingSystem);
    final entries = splitPathValue(value, os);
    for (var i = 0; i < entries.length; i++) {
      stdout.writeln('${'${i + 1}'.padLeft(4)}  ${entries[i]}');
    }
  }
}

/// `node profile path add|remove <DIR>`: one class, as the two differ only in
/// the entry edit applied.
class _NodeProfilePathEditCommand extends Command<void> {
  _NodeProfilePathEditCommand({required this.add}) {
    _addProfileOption(argParser);
    if (add) {
      argParser.addFlag(
        'append',
        negatable: false,
        help: 'Put the directory last instead of first.',
      );
    }
  }

  /// Whether this is `add` (else `remove`).
  final bool add;

  @override
  String get name => add ? 'add' : 'remove';

  @override
  List<String> get aliases => add ? const [] : const ['rm'];

  @override
  String get description => add
      ? 'Add a directory to the profile PATH (first, unless --append).'
      : 'Remove a directory from the profile PATH.';

  @override
  String get invocation => 'omnyshell node profile path $name <DIR>';

  @override
  Future<void> run() async {
    final args = argResults!;
    final [dir] = _profileArgs(args, 1, 'DIR');
    final path = _profilePathArg(args);
    final os = NodeOs.of(Platform.operatingSystem);
    final current = _profileOp(() => NodeProfile.readRaw(path))['PATH'];
    if (current == null && !add) {
      stdout.writeln("$path sets no PATH; $dir comes from the node's own.");
      return;
    }
    // A profile without PATH keeps inheriting the node's through `${PATH}`.
    final entries = splitPathValue(current ?? r'${PATH}', os);
    final next = add
        ? addPathEntry(entries, dir, os, front: !(args['append'] as bool))
        : removePathEntry(entries, dir, os);
    if (!add && next.length == entries.length) {
      stdout.writeln('$dir is not in the PATH of $path');
      return;
    }
    _profileOp(() => NodeProfile.writePath(path, next.join(os.pathSeparator)));
    stdout.writeln('${add ? 'Added' : 'Removed'} $dir in $path');
    stdout.writeln(_profileAppliesNote);
  }
}

class NodeStartCommand extends Command<void> {
  NodeStartCommand() {
    _addConnectionOptions(argParser);
    _addNodeExtraOptions(argParser);
    _addConfigOption(argParser, 'node');
  }

  @override
  String get name => 'start';

  @override
  String get description => 'Connect this machine to the Hub as a node.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell node start --id web-01',
    'omnyshell node start --id web-01 --name "Web 01" --label region=eu',
    'omnyshell node start --config ~/.omnyshell/node.yaml',
  ]);

  @override
  Future<void> run() async {
    // Flags over the config file (node.yaml) over the built-in defaults.
    final args = _StartSettings.load(ServerRole.node, argResults!);
    if (args.file case final file?) {
      stderr.writeln('Config: ${file.path}');
    }
    final id = args['id'] as String?;
    if (id == null || id.isEmpty) {
      throw _CliError('--id is required (in node.yaml: id)');
    }
    final labels = <String, String>{};
    for (final l in args['label'] as List<String>) {
      final i = l.indexOf('=');
      if (i > 0) labels[l.substring(0, i)] = l.substring(i + 1);
    }

    final shell = args['shell'] as String?;

    // Derive PATH from the operator's shell rc and apply the profile env to
    // every session (sessions run rc-less, so PATH would otherwise be bare).
    final profilePath =
        (args['profile'] as String?) ?? NodeProfile.defaultPath();
    await _maybeSyncNodeProfile(
      profilePath: profilePath,
      shell: _resolveNodeShell(shell),
      // --profile-sync overrides a file's `profile_sync: false`.
      disabled:
          !(args['profile-sync'] as bool? ?? false) &&
          args['no-profile-sync'] as bool,
    );
    // Followed while the node runs: an edit (or a `node profile sync` from
    // another process) applies to the next session, no restart needed. Each
    // session reads it, `${VAR}` expanded against the environment it inherits.
    final profile = LiveNodeProfile(
      path: profilePath,
      onWarning: (m) => stderr.writeln('warning: $m'),
    );
    // `OMNYSHELL_NODE` tells a program in the session that it runs inside this
    // node — e.g. `omnyshell update`, which then refreshes the node's service
    // from a detached process, since restarting the node ends the session.
    Map<String, String> profileEnv(Map<String, String> inherited) => {
      ...profile.envFor(inherited),
      _nodeSessionVariable: id,
    };

    // New sessions start in the user's home directory (like `cd ~`, the
    // profile's `HOME` first) instead of wherever the node was launched; the
    // backends resolve it per session from the same environment. An explicit
    // per-request cwd still wins.
    final pipe = ProcessShellBackend(
      defaultShell: shell,
      baseEnvironmentFor: profileEnv,
    );
    final ShellBackend backend;
    switch (args['pty-backend'] as String) {
      case 'native':
        // Opt-in to the deprecated portable_pty (FFI) backend for live resize.
        // ignore: deprecated_member_use_from_same_package
        // backend = PtyShellBackend(
        //   defaultShell: shell,
        //   fallback: pipe,
        //   onWarning: stderr.writeln,
        // );
        throw UnsupportedError("PtyShellBackend disabled!");
      case 'none':
        backend = pipe;
      default: // 'script'
        // On Windows the real-PTY path is winpty (`script(1)` is POSIX-only and
        // self-disables there); both decorate the same pipe fallback.
        backend = Platform.isWindows
            ? WinptyShellBackend(
                defaultShell: shell,
                fallback: pipe,
                baseEnvironmentFor: profileEnv,
                onWarning: stderr.writeln,
              )
            : ScriptPtyShellBackend(
                defaultShell: shell,
                fallback: pipe,
                baseEnvironmentFor: profileEnv,
                onWarning: stderr.writeln,
              );
    }

    final node = NodeRuntime(
      NodeConfig(
        hubUri: Uri.parse(args['hub'] as String),
        nodeId: NodeId(id),
        displayName: (args['name'] as String?) ?? id,
        labels: labels,
        credentials: await _credentialsFrom(args),
        backend: backend,
        securityContext: _trustContext(args),
        onBadCertificate: _badCertCallbackFromArgs(args),
        logger: stderr.writeln,
      ),
    );
    stderr.writeln('OmnyShell Node v$omnyShellVersion ("$id") starting...');
    await node.connect();
    if (node.uid != null) stdout.writeln('Node UID: ${node.uid}');
    stdout.writeln('Node "$id" registered and serving sessions.');
    ProcessSignal.sigint.watch().listen((_) async {
      await node.shutdown();
      exit(0);
    });
    await Completer<void>().future;
  }
}

// --- config (hub.yaml / node.yaml) --------------------------------------------

class ConfigCommand extends Command<void> {
  ConfigCommand() {
    addSubcommand(ConfigPathCommand());
    addSubcommand(ConfigShowCommand());
    addSubcommand(ConfigCheckCommand());
    addSubcommand(ConfigInitCommand());
    addSubcommand(ConfigGenerateCommand());
  }

  @override
  String get name => 'config';

  @override
  String get description =>
      'Find, inspect, check and create the Hub/Node configuration file '
      '(hub.yaml / node.yaml).';
}

/// Base for the `config` subcommands: a `hub|node` role and `--config`.
abstract class _ConfigRoleCommand extends Command<void> {
  _ConfigRoleCommand() {
    argParser.addOption(
      'config',
      abbr: 'c',
      help: 'The file to use instead of the lookup order (see `config path`).',
    );
  }

  @override
  String get invocation => 'omnyshell config $name <hub|node> [options]';

  /// The role named on the command line.
  ServerRole get role => ServerRole.tryParse(_requireRole(argResults!))!;

  /// Where the role's file is looked for, honoring `--config`.
  ServerConfigLookup lookup() {
    final explicit = (argResults!['config'] as String?)?.trim();
    if (explicit != null && explicit.isEmpty) {
      throw _CliError('--config needs a file');
    }
    return lookupServerConfig(role, explicit: explicit);
  }

  /// The role's file, or an error naming where it was looked for.
  String requirePath() {
    final found = lookup();
    final path = found.path;
    if (path == null) {
      throw _CliError(
        'no ${role.name} configuration file (looked in '
        '${found.steps.last.path}); create one with '
        '`omnyshell config init ${role.name}`',
      );
    }
    if (!File(path).existsSync()) {
      throw _CliError('$path (from ${found.source}): no such file');
    }
    return path;
  }
}

class ConfigPathCommand extends _ConfigRoleCommand {
  @override
  String get name => 'path';

  @override
  String get description =>
      'Show where the Hub/Node configuration file is looked for, and which '
      'one is used.';

  @override
  Future<void> run() async {
    final found = lookup();
    stdout.writeln('${role.name} configuration lookup, in order:');
    for (final step in found.steps) {
      final where = step.path == null
          ? (step.label == '--config' ? '(not given)' : '(not set)')
          : '${step.path} (${step.exists ? 'exists' : 'missing'})';
      final mark = step.path != null && step.path == found.path ? '*' : ' ';
      stdout.writeln('  $mark ${step.label.padRight(24)} $where');
    }
    stdout.writeln(
      found.path == null
          ? 'None: `${role.name} start` uses its flags only. Create one with '
                '`omnyshell config init ${role.name}`.'
          : 'Using ${found.path}.',
    );
  }
}

class ConfigShowCommand extends _ConfigRoleCommand {
  @override
  String get name => 'show';

  @override
  String get description =>
      'Show every Hub/Node setting: from the file, or its default. Tokens '
      'are never printed.';

  @override
  Future<void> run() async {
    final path = requirePath();
    final ServerFileConfig file;
    try {
      // Only where each token comes from is shown, so none is read.
      file = loadServerConfig(role, path, resolveSecrets: false);
    } on ServerConfigException catch (e) {
      throw _CliError(e.message);
    }
    for (final warning in file.warnings) {
      stderr.writeln('warning: $warning');
    }
    stdout.writeln('# $path');
    for (final key in serverConfigKeys(role)) {
      final label = key.yamlKey.padRight(30);
      if (key.flag == 'grant-token') {
        if (file.grants.isEmpty) {
          stdout.writeln('$label -');
          continue;
        }
        stdout.writeln('$label (file)');
        for (var i = 0; i < file.grants.length; i++) {
          final grant = file.grants[i];
          final roles = grant.roles.isEmpty
              ? ''
              : ' [${grant.roles.join(', ')}]';
          stdout.writeln(
            '  - ${grant.principal}$roles, token: '
            '${file.secretSources['grant-token:$i']}',
          );
        }
        continue;
      }
      final value = file.values[key.flag];
      final String shown;
      if (key.flag == 'token' && value != null) {
        shown = '•••• (${file.secretSources['token']})';
      } else if (key.flag.startsWith('no-') && value is bool) {
        // A `no-…` flag holds the opposite of its YAML key.
        shown = '${!value}';
      } else if (value is List) {
        shown = value.join(', ');
      } else {
        shown = value?.toString() ?? '';
      }
      stdout.writeln(
        value != null
            ? '$label $shown (file)'
            : key.defaultText != null
            ? '$label ${key.defaultText} (default)'
            : '$label -',
      );
    }
  }
}

class ConfigCheckCommand extends _ConfigRoleCommand {
  @override
  String get name => 'check';

  @override
  String get description =>
      'Check the Hub/Node configuration file: its keys, its tokens and the '
      'files it names. Exits non-zero on problems.';

  @override
  Future<void> run() async {
    final path = requirePath();
    // As `<role> start --config <path>` would, tokens included.
    final settings = _StartSettings.load(role, argResults!);
    final problems = <String>[];
    void attempt(void Function() check) {
      try {
        check();
      } on _CliError catch (e) {
        problems.add(e.message);
      }
    }

    switch (role) {
      case ServerRole.hub:
        attempt(() => _validateHubArgs(settings));
      case ServerRole.node:
        attempt(() => _validateNodeArgs(settings));
    }
    // The files each role reads at start, which a typo would only reveal
    // then.
    final files = switch (role) {
      ServerRole.hub => const ['cert', 'key', 'authorized-keys'],
      ServerRole.node => const ['key', 'ca'],
    };
    for (final flag in files) {
      final file = settings[flag] as String?;
      if (file != null && file.isNotEmpty && !File(file).existsSync()) {
        problems.add('$flag: $file does not exist');
      }
    }
    final tunnelTls = settings['tunnel-tls-dir'] as String?;
    if (role == ServerRole.hub &&
        tunnelTls != null &&
        (!File('$tunnelTls/fullchain.pem').existsSync() ||
            !File('$tunnelTls/privkey.pem').existsSync())) {
      problems.add(
        'tunnels.tls_dir: $tunnelTls must contain fullchain.pem and '
        'privkey.pem',
      );
    }
    if (problems.isNotEmpty) {
      throw _CliError(
        '$path has problems:\n${problems.map((p) => '  - $p').join('\n')}',
      );
    }
    stdout.writeln('$path: OK');
  }
}

class ConfigInitCommand extends _ConfigRoleCommand {
  ConfigInitCommand() {
    argParser
      ..addFlag(
        'force',
        negatable: false,
        help: 'Replace an existing file (the old one is kept as <file>.bak).',
      )
      ..addOption('host', help: 'hub: bind address')
      ..addOption('port', help: 'hub: listen port')
      ..addOption('tls-dir', help: 'hub: the TLS certificate directory')
      ..addOption('hub', help: 'node: the Hub wss URL')
      ..addOption('id', help: 'node: the node id')
      ..addOption('name', help: 'node: the display name')
      ..addOption('principal', help: 'node: the login name');
  }

  @override
  String get name => 'init';

  @override
  String get description =>
      'Write a commented starter Hub/Node configuration file (private to '
      'you). Edit it, then `omnyshell config check`.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell config init hub --tls-dir /etc/letsencrypt/live/hub.example.com',
    'omnyshell config init node --hub wss://hub.example.com:8443 --id web-01',
  ]);

  /// The options each role takes, by flag, with the template key each fills.
  static const _roleOptions = {
    ServerRole.hub: {'host': 'host', 'port': 'port', 'tls-dir': 'tls.dir'},
    ServerRole.node: {
      'hub': 'hub',
      'id': 'id',
      'name': 'name',
      'principal': 'auth.principal',
    },
  };

  @override
  Future<void> run() async {
    final args = argResults!;
    final role = this.role;
    final mine = _roleOptions[role]!;
    final values = <String, String>{};
    for (final entry in _roleOptions.entries) {
      for (final MapEntry(key: flag, value: key) in entry.value.entries) {
        final value = (args[flag] as String?)?.trim();
        if (value == null || value.isEmpty) continue;
        if (!mine.containsKey(flag)) {
          throw _CliError('--$flag is for `config init ${entry.key.name}`');
        }
        values[key] = flag == 'tls-dir'
            ? p.normalize(p.absolute(expandUserHome(value)))
            : value;
      }
    }

    final found = lookup();
    // The file named (`--config`, the variable), else the default one.
    final path = found.path ?? found.steps.last.path!;
    final file = File(path);
    String? backup;
    if (file.existsSync()) {
      if (!(args['force'] as bool)) {
        throw _CliError('$path already exists (use --force to replace it)');
      }
      backup = '$path.bak';
      // Private like the file: copySync would keep a looser mode of an
      // older .bak it overwrites.
      try {
        writePrivateFile(backup, file.readAsStringSync());
      } on ServerConfigException catch (e) {
        throw _CliError(e.message);
      }
    }
    final text = serverConfigTemplate(role, values: values);
    // Never write a starter that would not parse.
    try {
      parseServerConfig(role, text, path: path, resolveSecrets: false);
    } on ServerConfigException catch (e) {
      throw _CliError('the starter would be invalid: $e');
    }
    final notes = <String>[];
    try {
      // Private from the start: it is where tokens go.
      writePrivateFile(path, text);
      // The starter's admin grant reads admin.token beside it: generate one
      // (never replacing an existing token, which may be in use).
      if (role == ServerRole.hub) {
        final tokenFile = p.join(p.dirname(path), 'admin.token');
        if (File(tokenFile).existsSync()) {
          notes.add('Kept the existing admin token in $tokenFile.');
        } else {
          writePrivateFile(tokenFile, '${generateServerToken()}\n');
          notes.add(
            'Generated the admin token in $tokenFile (log in with it as '
            '"admin").',
          );
        }
      } else {
        notes.add(
          'Put the node\'s token in ${p.join(p.dirname(path), 'node.token')} '
          '(private to you), or change auth in the file.',
        );
      }
    } on ServerConfigException catch (e) {
      throw _CliError(e.message);
    }
    stdout.writeln(
      [
        'Wrote $path${backup == null ? '' : ' (previous version: $backup)'}.',
        ...notes,
        'Edit it, then check it with `omnyshell config check ${role.name}'
            '${found.source == '--config' ? ' --config $path' : ''}`.',
      ].join('\n'),
    );
  }
}

class ConfigGenerateCommand extends _ConfigRoleCommand {
  ConfigGenerateCommand() {
    _addServiceRoleOptions(argParser);
    argParser
      ..addFlag(
        'force',
        negatable: false,
        help:
            'Replace an existing file (kept as <file>.bak) and token files '
            'that hold another token.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Print the file instead of writing it (tokens masked).',
      )
      ..addFlag(
        'inline-tokens',
        negatable: false,
        help:
            'Write tokens into the file instead of private token files '
            'beside it.',
      )
      ..addFlag(
        'apply',
        negatable: false,
        help:
            'Then switch the installed service to the file (it restarts if '
            'running), keeping its scope and environment.',
      )
      // The recorded arguments of a service, as a JSON list, instead of
      // asking the service manager: for tests.
      ..addOption('from-service-args', hide: true);
  }

  @override
  String get name => 'generate';

  @override
  List<String> get aliases => const ['import'];

  @override
  String get description =>
      'Write the Hub/Node configuration file from its current settings: the '
      'installed service\'s flags, or the start flags given here.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell config generate node                 # from the node service',
    'omnyshell config generate node --dry-run       # print it first',
    'omnyshell config generate hub --apply          # then run the service from it',
    'omnyshell config generate node --hub wss://hub:8443 --id web-01 --principal svc --token "\$T"',
  ]);

  /// This command's own options; every other option is a start flag.
  static const _ownOptions = {
    'help',
    'config',
    'force',
    'dry-run',
    'inline-tokens',
    'apply',
    'from-service-args',
  };

  /// The flags that hold a path, made absolute so the file works from
  /// anywhere.
  static const _pathFlags = {
    'tls-dir',
    'cert',
    'key',
    'authorized-keys',
    'tunnel-tls-dir',
    'ai-config',
    'ca',
    'profile',
  };

  @override
  Future<void> run() async {
    final args = argResults!;
    final role = this.role;
    final given = [
      for (final option in args.options)
        if (!_ownOptions.contains(option) && args.wasParsed(option)) option,
    ];
    final serviceArgsJson = args['from-service-args'] as String?;
    final apply = args['apply'] as bool;

    // The settings: the start flags given here, else the service's.
    final _Options source;
    final String origin;
    ({svc.ServiceDescriptor descriptor, svc.ServiceStatus status})? service;
    if (given.isNotEmpty) {
      if (apply) {
        throw _CliError(
          '--apply switches the installed service: give no start flags',
        );
      }
      for (final (flag, yamlKey) in const [
        ('profile-sync', 'profile_sync'),
        ('compression', 'compression'),
      ]) {
        if (given.contains(flag)) {
          throw _CliError(
            '--$flag is the default ($yamlKey: true); it is not '
            'written to the file',
          );
        }
      }
      final roleFlags = {for (final key in serverConfigKeys(role)) key.flag};
      for (final option in given) {
        if (!roleFlags.contains(option)) {
          throw _CliError('--$option is not a ${role.name} option');
        }
      }
      source = _GivenOptions(args);
      origin = 'the flags given to `config generate`';
    } else {
      final List<String> recorded;
      if (serviceArgsJson != null) {
        recorded = (jsonDecode(serviceArgsJson) as List).cast<String>();
      } else {
        final found = await _installedServiceForThisExecutable(
          _serviceManager(),
          role.name,
        );
        service = found;
        recorded = found.descriptor.arguments;
      }
      source = _GivenOptions(_parseServiceArgs(role, recorded));
      origin = 'the installed ${role.name} service';
    }

    // Where: --config, else the default file of the service's own home (or
    // yours). For a service, this shell's $OMNYSHELL_<ROLE>_CONFIG is not
    // the service's, so it is not followed.
    final fromService = given.isEmpty;
    final found = lookupServerConfig(
      role,
      explicit: (args['config'] as String?)?.trim(),
      environment: fromService
          ? (Map.of(Platform.environment)..remove(role.environmentVariable))
          : null,
      home: service?.descriptor.environment['OMNYSHELL_HOME'],
    );
    final path = found.path ?? found.steps.last.path!;
    final dir = p.dirname(path);
    // The file `config check` finds with no --config, to know when the
    // hints must name the file.
    final callerDefault = lookupServerConfig(role).steps.last.path;
    final configFlag = path == callerDefault
        ? ''
        : ' --config ${_shellQuote(path)}';

    final values = <String, Object>{};
    for (final key in serverConfigKeys(role)) {
      final flag = key.flag;
      if (flag == 'grant-token' || flag == 'token') continue;
      // Given both `--no-x` and `--x`, the start command goes by `--x`.
      if (flag == 'no-compression' && source['compression'] == true ||
          flag == 'no-profile-sync' && source['profile-sync'] == true) {
        continue;
      }
      final value = source[flag];
      if (value is String && value.isNotEmpty) {
        values[flag] = _pathFlags.contains(flag)
            ? p.normalize(p.absolute(expandUserHome(value)))
            : value;
      } else if (value is List && value.isNotEmpty) {
        values[flag] = value.cast<String>();
      } else if (value == true) {
        values[flag] = true;
      }
    }

    // Labels as the node applies them: the last value of a repeated key
    // wins, and one without `=` is ignored (said here, not silently).
    if (values['label'] case final List<String> labels) {
      final byKey = <String, String>{};
      for (final label in labels) {
        final i = label.indexOf('=');
        if (i <= 0) {
          stderr.writeln('note: label "$label" has no key=value; left out');
          continue;
        }
        byKey[label.substring(0, i)] = label.substring(i + 1);
      }
      values['label'] = [for (final e in byKey.entries) '${e.key}=${e.value}'];
    }

    // Tokens: into private files beside the config, unless inline.
    final inline = args['inline-tokens'] as bool;
    final dryRun = args['dry-run'] as bool;
    final force = args['force'] as bool;
    final tokenFiles = <String, String>{}; // path → token
    // Lowercased: on macOS and Windows `Alice.token` is `alice.token`.
    final usedNames = <String>{};
    ServerTokenRef refFor(String token, String baseName) {
      if (inline) {
        return (key: 'token', value: dryRun ? '••••' : token);
      }
      final safe = baseName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      var name = safe;
      // Two grants for one principal get hub-admin.token, hub-admin_2.token…
      for (var n = 2; usedNames.contains(name.toLowerCase()); n++) {
        name = '${safe}_$n';
      }
      usedNames.add(name.toLowerCase());
      final file = p.join(dir, '$name.token');
      tokenFiles[file] = token;
      // Relative to the config, which the loader resolves against.
      return (key: 'token_file', value: '$name.token');
    }

    final grants = [
      for (final grant in _parseGrantFlags(
        source['grant-token'] as List<String>? ?? const [],
      ))
        (
          principal: grant.principal,
          roles: grant.roles,
          // `hub-`, so a principal named "node" never takes the node's
          // node.token in the same directory.
          token: refFor(grant.token, 'hub-${grant.principal}'),
        ),
    ];
    final nodeTokenValue = source['token'] as String?;
    final nodeToken = nodeTokenValue == null || nodeTokenValue.isEmpty
        ? null
        : refFor(nodeTokenValue, 'node');
    // A node logs in with its token when it has both (the key is unused),
    // and a file takes only one: keep the one it uses.
    if (nodeToken != null && values.remove('key') != null) {
      stderr.writeln(
        'note: the node logs in with its token; its unused --key is left out',
      );
    }

    final text = renderServerConfig(
      role,
      values,
      grants: grants,
      nodeToken: nodeToken,
      header: [
        'omnyshell ${role.name} configuration, generated from $origin',
        'by `omnyshell config generate` $omnyShellVersion. Flags given to',
        '`${role.name} start` override it. Check it with:',
        '  omnyshell config check ${role.name}$configFlag',
      ],
    );
    // Never write a file that would not parse.
    try {
      parseServerConfig(role, text, path: path, resolveSecrets: false);
    } on ServerConfigException catch (e) {
      throw _CliError('the generated file would be invalid: $e');
    }

    if (dryRun) {
      stdout.write(text);
      for (final file in tokenFiles.keys) {
        stderr.writeln('(would write a token to $file)');
      }
      return;
    }

    // Refuse to replace anything unless forced: the file, or a token file
    // holding another token (which may be in use).
    final target = File(path);
    if (target.existsSync() && !force) {
      throw _CliError('$path already exists (use --force to replace it)');
    }
    // What each token file held before (null: it did not exist), to back
    // it up when replaced and to put it back if a later step fails.
    final previous = <String, String?>{};
    for (final MapEntry(key: file, value: token) in tokenFiles.entries) {
      final existing = File(file);
      try {
        previous[file] = existing.existsSync()
            ? existing.readAsStringSync()
            : null;
      } on FileSystemException catch (e) {
        throw _CliError('cannot read $file (${e.osError?.message ?? e})');
      }
      final held = previous[file]?.trim();
      if (held != null && held != token && !force) {
        throw _CliError(
          '$file holds another token (use --force to replace it)',
        );
      }
    }
    final notes = <String>[];
    try {
      if (target.existsSync()) {
        writePrivateFile('$path.bak', target.readAsStringSync());
      }
      for (final MapEntry(key: file, value: token) in tokenFiles.entries) {
        final held = previous[file];
        if (held != null && held.trim() != token) {
          // A token that may be in use is never lost.
          writePrivateFile('$file.bak', held);
          notes.add('The previous token of $file is in $file.bak.');
        }
        writePrivateFile(file, '$token\n');
      }
      writePrivateFile(path, text);
      // Read back as `<role> start --config` will, tokens included.
      loadServerConfig(role, path);
    } on Object catch (e) {
      // Put the token files back as they were; the old config stays in
      // its .bak.
      for (final MapEntry(key: file, value: held) in previous.entries) {
        try {
          if (held == null) {
            final created = File(file);
            if (created.existsSync()) created.deleteSync();
          } else {
            writePrivateFile(file, held);
          }
        } on Object {
          // Best effort: the error below is the one to report.
        }
      }
      if (e is ServerConfigException) throw _CliError(e.message);
      if (e is FileSystemException) {
        throw _CliError('cannot write ${e.path} (${e.osError?.message ?? e})');
      }
      rethrow;
    }
    stdout.writeln(
      [
        'Wrote $path from $origin.',
        for (final file in tokenFiles.keys) 'Wrote a token to $file.',
        ...notes,
        if (configFlag.isNotEmpty)
          'Check it with `omnyshell config check ${role.name}$configFlag`.',
      ].join('\n'),
    );

    final installed = service;
    if (apply && installed != null) {
      final descriptor = svc.ServiceDescriptor.forCurrentExecutable(
        packageName: _servicePackage,
        serviceName: role.name,
        arguments: [role.name, 'start', '--config', path],
        environment: installed.descriptor.environment,
        scope: installed.descriptor.scope,
        restart: svc.RestartPolicy.always,
      );
      await _runService(() => _serviceManager().reconfigure(descriptor));
      stdout.writeln(
        'The ${role.name} service now runs `${role.name} start --config '
        '$path`.',
      );
    } else if (installed != null) {
      final scope = installed.descriptor.scope == svc.ServiceScope.system
          ? ' --system'
          : '';
      final home = installed.descriptor.environment['OMNYSHELL_HOME'];
      final dataDir =
          home == null || (scope.isNotEmpty && home == '/var/lib/omnyshell')
          ? ''
          : ' --data-dir ${_shellQuote(home)}';
      stdout.writeln(
        'Switch the service to it with `omnyshell service reconfigure '
        '${role.name} --config ${_shellQuote(path)}$scope$dataDir` (or re-run '
        'with --apply).',
      );
    }
  }
}

/// [value] as one shell word, for a command line printed to be copied:
/// single-quoted when it holds anything but safe characters.
String _shellQuote(String value) =>
    RegExp(r'^[A-Za-z0-9_./:=@%+-]+$').hasMatch(value)
    ? value
    : "'${value.replaceAll("'", r"'\''")}'";

/// Parses a service's recorded `<role> start …` [arguments] with [role]'s
/// start options.
ArgResults _parseServiceArgs(ServerRole role, List<String> arguments) {
  final parser = ArgParser();
  switch (role) {
    case ServerRole.hub:
      _addHubOptions(parser);
    case ServerRole.node:
      _addConnectionOptions(parser);
      _addNodeExtraOptions(parser);
  }
  _addConfigOption(parser, role.name);
  final start =
      arguments.length >= 2 &&
          arguments[0] == role.name &&
          arguments[1] == 'start'
      ? arguments.skip(2).toList()
      : arguments;
  final ArgResults results;
  try {
    results = parser.parse(start);
  } on FormatException catch (e) {
    throw _CliError(
      'cannot read the ${role.name} service\'s arguments: ${e.message}',
    );
  }
  final config = results['config'] as String?;
  if (config != null && config.isNotEmpty) {
    throw _CliError(
      'the ${role.name} service already runs from $config; see '
      '`omnyshell config show ${role.name} --config $config`',
    );
  }
  return results;
}

// --- service (install Hub/Node as an OS service) ------------------------------

/// The Dart package name dart_service_manager records these services under.
const _servicePackage = 'omnyshell';

/// The installable service roles; the role is a positional argument.
const _serviceRoles = {'hub', 'node'};

/// DEC private-mode reset emitted when an interactive session ends, restoring
/// the local terminal after a full-screen remote program (vim, claude…) may
/// have enabled modes it did not clean up. Undoes alt-screen (1049), hidden
/// cursor (25) and SGR attributes (0m), every mouse-tracking mode (1000/1002/
/// 1003 trackers, 1005/1006/1015 encodings) — leaving these on spews `ESC[<…M`
/// reports on every mouse move — and bracketed paste (2004).
const _terminalModeReset =
    '\x1b[?1049l\x1b[?25h\x1b[0m'
    '\x1b[?1000l\x1b[?1002l\x1b[?1003l'
    '\x1b[?1005l\x1b[?1006l\x1b[?1015l'
    '\x1b[?2004l';

/// Reads and validates the `hub|node` role positional from [args].
String _requireRole(ArgResults args) {
  final rest = args.rest;
  if (rest.isEmpty) throw _CliError('specify a role: hub or node');
  final role = rest.first;
  if (!_serviceRoles.contains(role)) {
    throw _CliError("unknown role '$role' (expected: hub or node)");
  }
  if (rest.length > 1) {
    throw _CliError('unexpected arguments: ${rest.skip(1).join(' ')}');
  }
  return role;
}

/// Runs a dart_service_manager [action], translating its exceptions into the
/// CLI's `_CliError` for a clean message.
Future<void> _runService(Future<void> Function() action) async {
  try {
    await action();
  } on svc.ServiceAlreadyInstalledException catch (e) {
    throw _CliError(e.message);
  } on svc.PermissionDeniedException catch (e) {
    throw _CliError('${e.message} (try again with elevated privileges)');
  } on svc.ServiceManagerException catch (e) {
    throw _CliError(e.message);
  }
}

svc.DartServiceManager _serviceManager({
  bool verbose = false,
}) => svc.DartServiceManager.forCurrentPlatform(
  logger: svc.ConsoleServiceLogger(
    minLevel: verbose ? svc.LogLevel.debug : svc.LogLevel.info,
  ),
  // On Windows, run via Task Scheduler, not the SCM: a plain Dart console
  // app cannot do the SCM start handshake and the SCM kills it (error 1053).
  windowsBackend: svc.WindowsServiceBackend.taskScheduler,
);

/// Adds the `--verbose` flag shared by every `service` subcommand, surfacing the
/// service manager's debug-level logging.
void _addVerboseFlag(ArgParser parser) {
  parser.addFlag(
    'verbose',
    abbr: 'v',
    negatable: false,
    help: 'Show debug-level service manager logging.',
  );
}

class ServiceCommand extends Command<void> {
  ServiceCommand() {
    addSubcommand(ServiceInstallCommand());
    addSubcommand(ServiceReinstallCommand());
    addSubcommand(ServiceUninstallCommand());
    addSubcommand(ServiceInfoCommand());
    addSubcommand(ServiceStartCommand());
    addSubcommand(ServiceStopCommand());
    addSubcommand(ServiceRestartCommand());
    addSubcommand(ServiceStatusCommand());
    addSubcommand(ServiceReconfigureCommand());
  }

  @override
  String get name => 'service';

  @override
  String get description =>
      'Install and manage the Hub or Node as an OS service.';
}

/// Builds the descriptor that installs *this* omnyshell executable to run
/// `omnyshell <role> start …` with the flags captured from [args].
///
/// With a config file (`--config`, the role's variable, or the default
/// `hub.yaml`/`node.yaml`), the service runs `<role> start --config <path>`
/// plus only the flags given here: editing the file and restarting the
/// service applies changes, and its tokens stay out of the service
/// definition. Without one, every start flag is captured, as before.
svc.ServiceDescriptor _serviceDescriptor(String role, ArgResults args) {
  final scope = (args['system'] as bool)
      ? svc.ServiceScope.system
      : svc.ServiceScope.user;
  // The service's own OMNYSHELL_HOME (--data-dir, or the system default):
  // its default config file is the one beside its state, not the
  // installer's (`sudo` makes that root's anyway).
  final dataDir = args['data-dir'] as String?;
  final serviceHome = dataDir != null && dataDir.isNotEmpty
      ? Directory(dataDir).absolute.path
      : scope == svc.ServiceScope.system
      ? '/var/lib/omnyshell'
      : null;
  // Tokens are not read here: the service may see other variables than
  // this shell. They are tried below, only to warn.
  final settings = _StartSettings.load(
    ServerRole.tryParse(role)!,
    args,
    resolveSecrets: false,
    home: serviceHome,
  );
  try {
    if (role == 'hub') {
      _validateHubArgs(settings);
    } else {
      _validateNodeArgs(settings);
    }
  } on _CliError catch (e) {
    if (settings.file != null) rethrow;
    throw _CliError(
      '${e.message}\n(or give the settings in a configuration file: '
      '--config <file>; none at ${settings.lookup.steps.last.path})',
    );
  }
  final file = settings.file;
  if (file != null) {
    try {
      loadServerConfig(file.role, file.path);
    } on ServerConfigException catch (e) {
      stderr.writeln(
        'warning: $e (the service must be able to read it when it starts)',
      );
    }
    // A service does not inherit this shell's variables, so a token_env
    // set here may still be missing when the service starts.
    for (final source in file.secretSources.values) {
      if (source.startsWith('env ')) {
        stderr.writeln(
          'warning: ${file.path} reads a token from \$${source.substring(4)}, '
          'which the service will not inherit from this shell; prefer '
          'token_file.',
        );
      }
    }
  }
  final arguments = file == null
      ? [
          ..._serviceStartArgs(role, _ArgOptions(args)),
          // Installed from flags: a config file created later must not
          // change the service at its next restart.
          '--no-config',
        ]
      : [
          role,
          'start',
          '--config',
          file.path,
          // The explicit overrides, after `<role> start`.
          ..._serviceStartArgs(role, _GivenOptions(args)).skip(2),
        ];
  final env = <String, String>{'OMNYSHELL_HOME': ?serviceHome};
  return svc.ServiceDescriptor.forCurrentExecutable(
    packageName: _servicePackage,
    serviceName: role,
    arguments: arguments,
    environment: env,
    scope: scope,
    restart: svc.RestartPolicy.always,
  );
}

/// Adds the options shared by `service install` and `service reconfigure`.
void _addServiceConfigOptions(ArgParser parser) {
  _addServiceRoleOptions(parser);
  _addVerboseFlag(parser);
  parser
    ..addFlag(
      'system',
      negatable: false,
      help: 'Install machine-wide (requires elevated privileges).',
    )
    ..addOption(
      'data-dir',
      help:
          'OMNYSHELL_HOME for the service to store state/UIDs. '
          'Defaults to /var/lib/omnyshell under --system.',
    )
    ..addOption(
      'config',
      abbr: 'c',
      help:
          'The role\'s configuration file (YAML). Default: '
          '\$OMNYSHELL_HUB_CONFIG / \$OMNYSHELL_NODE_CONFIG, else '
          '<home>/.omnyshell/hub.yaml / node.yaml when it exists, where '
          '<home> is the service\'s (--data-dir, /var/lib/omnyshell under '
          '--system, else yours). The service then runs '
          '`<role> start --config <file>` (plus any flags given here), so edit '
          'the file and `service restart` to apply changes.',
    )
    ..addFlag(
      'no-config',
      negatable: false,
      help: 'Ignore any configuration file: capture the flags alone.',
    );
}

class ServiceInstallCommand extends Command<void> {
  ServiceInstallCommand() {
    _addServiceConfigOptions(argParser);
    argParser
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Print the rendered service definition without installing.',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Replace an existing service of the same role.',
      );
  }

  @override
  String get name => 'install';

  @override
  String get description => 'Install the Hub or Node as an OS service.';

  @override
  String get invocation => 'omnyshell service install <hub|node> [options]';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell service install node --id web-01',
    'omnyshell service install hub --cert certs/server.crt --key certs/server.key --grant-token "alice:s3cr3t:admin"',
    'omnyshell service install node --id web-01 --dry-run',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final role = _requireRole(args);
    final descriptor = _serviceDescriptor(role, args);
    final manager = _serviceManager(verbose: args['verbose'] as bool);
    if (args['dry-run'] as bool) {
      stdout.writeln(manager.renderDefinition(descriptor));
      return;
    }
    await _runService(() async {
      await manager.installDescriptor(
        descriptor,
        startNow: true,
        force: args['force'] as bool,
      );
      stdout.writeln(
        'Installed and started service "$role" (${descriptor.scope.name} '
        'scope).',
      );
    });
  }
}

class ServiceReinstallCommand extends Command<void> {
  ServiceReinstallCommand() {
    _addServiceConfigOptions(argParser);
    argParser.addFlag(
      'dry-run',
      negatable: false,
      help: 'Print the rendered service definition without installing.',
    );
  }

  @override
  String get name => 'reinstall';

  @override
  String get description =>
      'Reinstall the Hub/Node service, refreshing the executable. With no '
      'options the installed config is reused; pass install options to '
      'reinstall with a fresh config.';

  @override
  String get invocation => 'omnyshell service reinstall <hub|node> [options]';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell service reinstall node',
    'omnyshell service reinstall node --id web-01 --hub wss://hub:8443',
  ]);

  /// Whether the user passed any service-config option (vs. just the role,
  /// `--verbose` or `--dry-run`): then reinstall builds a fresh descriptor from
  /// flags rather than reusing the stored config.
  bool _hasConfigOverride(ArgResults args) => args.options.any(
    (o) => o != 'verbose' && o != 'dry-run' && args.wasParsed(o),
  );

  @override
  Future<void> run() async {
    final args = argResults!;
    final role = _requireRole(args);
    final manager = _serviceManager(verbose: args['verbose'] as bool);
    await _runService(() async {
      final svc.ServiceDescriptor descriptor;
      if (_hasConfigOverride(args)) {
        descriptor = _serviceDescriptor(role, args);
      } else {
        descriptor = (await _installedServiceForThisExecutable(
          manager,
          role,
        )).descriptor;
      }
      if (args['dry-run'] as bool) {
        stdout.writeln(manager.renderDefinition(descriptor));
        return;
      }
      await manager.reinstall(descriptor, startNow: true);
      stdout.writeln(
        'Reinstalled service "$role" (${descriptor.scope.name} scope).',
      );
    });
  }
}

/// The installed [role] service's descriptor rebuilt for *this* executable
/// (so a reinstall refreshes the binary) from its recorded config, and its
/// live status. `entry.arguments` is the command alone (no runtime script), so
/// the runtime that installed it is never carried over.
Future<({svc.ServiceDescriptor descriptor, svc.ServiceStatus status})>
_installedServiceForThisExecutable(
  svc.DartServiceManager manager,
  String role,
) async {
  final svc.ServiceInfo info;
  try {
    info = await manager.describe(_servicePackage, role);
  } on svc.ServiceNotFoundException {
    throw _CliError(
      '"$role" is not installed; pass install options to install it '
      '(e.g. `omnyshell service install $role …`).',
    );
  }
  return (
    descriptor: svc.ServiceDescriptor.forCurrentExecutable(
      packageName: _servicePackage,
      serviceName: role,
      arguments: info.entry.arguments,
      environment: info.entry.environment,
      scope: info.entry.scope,
      restart: svc.RestartPolicy.always,
    ),
    status: info.status,
  );
}

class ServiceReconfigureCommand extends Command<void> {
  ServiceReconfigureCommand() {
    _addServiceConfigOptions(argParser);
  }

  @override
  String get name => 'reconfigure';

  @override
  String get description =>
      'Re-apply changed flags to an installed Hub/Node service.';

  @override
  String get invocation => 'omnyshell service reconfigure <hub|node> [options]';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell service reconfigure node --id web-01 --label region=eu',
    'omnyshell service reconfigure hub --tunnel-port-range 20000-20100',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final role = _requireRole(args);
    final descriptor = _serviceDescriptor(role, args);
    await _runService(() async {
      await _serviceManager(
        verbose: args['verbose'] as bool,
      ).reconfigure(descriptor);
      stdout.writeln('Reconfigured service "$role".');
    });
  }
}

/// Base for the lifecycle subcommands that take only a `hub|node` role.
abstract class _ServiceRoleCommand extends Command<void> {
  _ServiceRoleCommand() {
    _addVerboseFlag(argParser);
  }

  @override
  String get invocation => 'omnyshell service $name <hub|node>';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell service $name node',
    'omnyshell service $name hub',
  ]);

  /// Performs the action against the platform service manager (systemd/launchd
  /// on POSIX, Task Scheduler on Windows).
  Future<void> act(svc.DartServiceManager manager, String role);

  @override
  Future<void> run() async {
    final args = argResults!;
    final role = _requireRole(args);
    await _runService(
      () => act(_serviceManager(verbose: args['verbose'] as bool), role),
    );
  }
}

class ServiceUninstallCommand extends _ServiceRoleCommand {
  @override
  String get name => 'uninstall';

  @override
  String get description => 'Stop and remove the Hub/Node service.';

  @override
  Future<void> act(svc.DartServiceManager manager, String role) async {
    await manager.uninstall(_servicePackage, serviceName: role);
    stdout.writeln('Uninstalled service "$role".');
  }
}

class ServiceStartCommand extends _ServiceRoleCommand {
  @override
  String get name => 'start';

  @override
  String get description => 'Start the installed Hub/Node service.';

  @override
  Future<void> act(svc.DartServiceManager manager, String role) async {
    await manager.start(_servicePackage, role);
    stdout.writeln('Started service "$role".');
  }
}

class ServiceStopCommand extends _ServiceRoleCommand {
  @override
  String get name => 'stop';

  @override
  String get description => 'Stop the installed Hub/Node service.';

  @override
  Future<void> act(svc.DartServiceManager manager, String role) async {
    await manager.stop(_servicePackage, role);
    stdout.writeln('Stopped service "$role".');
  }
}

class ServiceRestartCommand extends _ServiceRoleCommand {
  @override
  String get name => 'restart';

  @override
  String get description => 'Restart the installed Hub/Node service.';

  @override
  Future<void> act(svc.DartServiceManager manager, String role) async {
    await manager.restart(_servicePackage, role);
    stdout.writeln('Restarted service "$role".');
  }
}

class ServiceStatusCommand extends _ServiceRoleCommand {
  @override
  String get name => 'status';

  @override
  String get description => 'Show the status of the Hub/Node service.';

  @override
  Future<void> act(svc.DartServiceManager manager, String role) async {
    final status = await manager.status(_servicePackage, role);
    stdout.writeln('$role: ${status.name}');
  }
}

class ServiceInfoCommand extends _ServiceRoleCommand {
  @override
  String get name => 'info';

  @override
  String get description =>
      'Show the installed Hub/Node service: its parameters and the actual '
      'command the OS runs it with.';

  @override
  Future<void> act(svc.DartServiceManager manager, String role) async {
    final svc.ServiceInfo info;
    try {
      info = await manager.describe(_servicePackage, role);
    } on svc.ServiceNotFoundException {
      stdout.writeln('$role: not installed');
      return;
    }
    stdout.write(_formatServiceInfo(role, info));
  }
}

/// Renders a [svc.ServiceInfo] as the human-readable block `service info`
/// prints: the recorded parameters, the resolved command, and the native
/// definition (the actual command the OS runs the service with).
String _formatServiceInfo(String role, svc.ServiceInfo info) {
  final e = info.entry;
  final command = [e.binaryPath, ...e.commandLine].join(' ');
  final out = StringBuffer()
    ..writeln('Service "$role" (${e.qualifiedName})')
    ..writeln('  status:      ${info.status.name}')
    ..writeln('  scope:       ${e.scope.name}')
    ..writeln('  installed:   ${e.installedAt.toIso8601String()}')
    ..writeln('  restart:     ${e.restart.name}')
    ..writeln('  command:     $command');
  if (e.environment.isNotEmpty) {
    out.writeln('  environment:');
    for (final entry in e.environment.entries) {
      out.writeln('    ${entry.key}=${entry.value}');
    }
  }
  out.writeln('  definition (${e.platform}):');
  for (final line in info.definition.split('\n')) {
    out.writeln('    $line');
  }
  return out.toString();
}

// --- update (this installation and its services) -----------------------------

/// Set, to the node id, in every session a node serves: a program in the
/// session can tell it runs inside that node (see [UpdateCommand]).
const _nodeSessionVariable = 'OMNYSHELL_NODE';

/// `omnyshell update` — updates this installation the way it was installed
/// (`dart install` or `dart pub global activate`, from the same source), then
/// refreshes the installed hub/node services so they run the new version.
///
/// Services are refreshed by the *new* binary (`update --refresh-services`):
/// a service records the executable that installed it, and only the new one
/// records itself. System services need administrator rights: unless already
/// elevated, `sudo` (POSIX) or a UAC prompt (Windows) asks for them, or the
/// command to run as administrator is printed. Inside a node's own session
/// the refresh runs detached, since restarting the node ends the session.
class UpdateCommand extends Command<void> {
  UpdateCommand() {
    argParser
      ..addFlag(
        'check',
        negatable: false,
        help:
            'Only report the installed and latest versions and the installed '
            'services; change nothing.',
      )
      ..addOption(
        'to',
        valueHelp: 'version',
        help:
            'Install this version rather than the latest (a package from '
            'pub.dev or another repository).',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Reinstall even when already up to date.',
      )
      ..addFlag(
        'services',
        defaultsTo: true,
        help: 'Refresh the installed hub/node services to the new version.',
      )
      ..addFlag(
        'elevate',
        defaultsTo: true,
        help:
            'Ask for administrator rights (sudo, or the Windows UAC prompt) to '
            'refresh system services. With --no-elevate, print the command to '
            'run as administrator instead.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Print what would be run, and run nothing.',
      )
      ..addFlag(
        'yes',
        abbr: 'y',
        negatable: false,
        help: 'Do not ask for confirmation.',
      )
      // Internal: the step the updated binary runs to refresh services.
      ..addOption('refresh-services', hide: true)
      ..addFlag('detach', negatable: false, hide: true)
      ..addOption('log', hide: true);
  }

  @override
  String get name => 'update';

  @override
  String get description =>
      'Update omnyshell the way it was installed (dart install or dart pub '
      'global activate), and the hub/node services running it.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell update',
    'omnyshell update --check',
    'omnyshell update --to 1.63.4',
    'omnyshell update --no-elevate   # print the admin command for system services',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args['refresh-services'] case final String roles) {
      return _refreshServices(
        roles.split(',').where((r) => r.isNotEmpty).toList(),
        detach: args['detach'] as bool,
        logPath: args['log'] as String?,
      );
    }

    final install = detectInstallation();
    if (install == null) {
      throw _CliError(
        'this omnyshell was not installed with `dart install` or `dart pub '
        'global activate` (it runs from ${Platform.script.toFilePath()}), so '
        'it cannot be updated in place. Update it the way it was installed, '
        'or install it with `dart install omnyshell`.',
      );
    }
    stdout.writeln(
      'Installed: ${install.package} ${install.version}, via '
      '`${install.method.command}` from ${install.source}.',
    );
    _refuseUnderSudo(install);

    final to = args['to'] as String?;
    if (to != null && !install.canTargetVersion) {
      throw _CliError(
        '--to needs a package from pub.dev or another repository; this one '
        'comes from ${install.source}.',
      );
    }
    String? target = to;
    var latestUnknown = false;
    if (install.source case final HostedSource hosted) {
      final latest = await latestHostedVersion(install.package, hosted);
      latestUnknown = latest == null;
      stdout.writeln(
        latest == null
            ? 'Latest:    unknown (could not ask $hosted).'
            : 'Latest:    $latest',
      );
      target ??= latest;
    } else {
      stdout.writeln(
        'Its source has no version list: updating reinstalls from it.',
      );
    }
    final upToDate =
        target != null &&
        (target == install.version ||
            (to == null && !isNewerVersion(target, install.version)));

    // Found even with --no-services, to warn about leaving them behind.
    final withServices = args['services'] as bool;
    final services = await findInstalledServices(_serviceManager());
    if (services.isNotEmpty) {
      stdout.writeln('Services:  ${services.join(', ')}');
    }

    final force = args['force'] as bool;
    if (args['check'] as bool) {
      stdout.writeln(
        upToDate
            ? 'omnyshell is up to date.'
            : latestUnknown && to == null
            ? 'Could not tell whether an update is available.'
            : (target == null
                  ? 'Run `omnyshell update` to reinstall from its source.'
                  : 'Update available: run `omnyshell update`.'),
      );
      return;
    }
    if (upToDate && !force) {
      stdout.writeln('omnyshell is up to date (--force reinstalls anyway).');
      return;
    }
    // Without the latest version there is no telling whether anything would
    // change: reinstalling blindly would restart the services every time
    // (a repository that needs a token answers no one but pub).
    if (latestUnknown && to == null && !force) {
      throw _CliError(
        'could not tell the latest version (offline, or a repository that '
        'needs a token); nothing changed. Use --to <version>, or --force to '
        'reinstall anyway.',
      );
    }

    final dart = install.method == InstallMethod.pubGlobal
        ? Platform.resolvedExecutable
        : (_findOnPath('dart') ??
              (throw _CliError(
                '`dart` is not on PATH; it is needed to run `dart install`.',
              )));
    final command = install.updateCommand(dart: dart, version: to);
    final elevated = await _isElevated();

    stdout
      ..writeln()
      ..writeln('Will run:  ${displayCommand(command)}');
    if (withServices) {
      for (final s in services) {
        stdout.writeln(
          'Then refresh the "${s.role}" service (${s.scope.name} scope'
          '${s.needsElevation && !elevated ? ', needs administrator rights' : ''}).',
        );
      }
    } else if (services.isNotEmpty) {
      _warnStaleServices(install, services);
    }
    if (args['dry-run'] as bool) return;
    if (!(args['yes'] as bool) && stdin.hasTerminal) {
      stdout.write('Continue? [Y/n] ');
      final answer = stdin.readLineSync()?.trim().toLowerCase() ?? '';
      if (answer == 'n' || answer == 'no') {
        stdout.writeln('Cancelled; nothing changed.');
        return;
      }
    }

    final code = await _runInherited(command);
    if (code != 0) {
      throw _CliError(
        '`${displayCommand(command.skip(1).toList())}` failed (exit $code); '
        'the installation and services were left as they were.'
        '${Platform.isWindows && install.method == InstallMethod.dartInstall ? ' If Windows reported a file in use, run that command from a terminal while no omnyshell is running, then `omnyshell service reinstall <role>` for each service.' : ''}',
      );
    }

    final launcher = install.directLauncher(dart: dart, version: target);
    if (launcher == null) {
      stdout.writeln('Updated, but the new omnyshell could not be located.');
      if (services.isNotEmpty) _warnStaleServices(install, services);
      return;
    }
    final now = await _versionOf(launcher);
    stdout.writeln('Now:       omnyshell ${now ?? '?'}');
    if (target != null && now != null && now != target) {
      stdout.writeln(
        'warning: expected omnyshell $target, but the installation reports '
        '$now.',
      );
    }
    if (services.isNotEmpty && withServices) {
      await _refreshInstalled(
        install,
        services,
        launcher,
        elevated: elevated,
        mayElevate: args['elevate'] as bool,
      );
    }
  }

  /// Warns that [services] still run the version that was installed before:
  /// with `dart install`, from a binary the update replaced (they fail to
  /// start until refreshed); with `dart pub global activate`, the old version
  /// until restarted. Prints how to refresh each.
  void _warnStaleServices(
    Installation install,
    List<InstalledService> services,
  ) {
    stdout.writeln(
      install.method == InstallMethod.dartInstall
          ? 'warning: the services run the binary `dart install` replaces; '
                'they fail to start (at the next restart or reboot) until '
                'refreshed:'
          : 'note: the services keep running the old version until '
                'refreshed:',
    );
    for (final s in services) {
      stdout.writeln(
        '  ${s.needsElevation ? (Platform.isWindows ? '(as Administrator) ' : 'sudo ') : ''}'
        'omnyshell service reinstall ${s.role}',
      );
    }
  }

  /// Refreshes [services] by running the new binary ([launcher]) for them:
  /// user services directly, system services with administrator rights —
  /// already held, asked for, or left to the user with the command printed.
  Future<void> _refreshInstalled(
    Installation install,
    List<InstalledService> services,
    List<String> launcher, {
    required bool elevated,
    required bool mayElevate,
  }) async {
    final nodeId = Platform.environment[_nodeSessionVariable];
    final inSession = nodeId != null;
    final logFile = File(omnyshellPath(['update.log']));
    // The elevated run logs apart: as root it would create the user's log
    // root-owned, and later unelevated runs could not append to it.
    final adminLogFile = File(omnyshellPath(['update-admin.log']));
    logFile.parent.createSync(recursive: true);

    List<String> refresh(Iterable<InstalledService> of, File log) => [
      ...launcher,
      'update',
      '--refresh-services',
      of.map((s) => s.role).join(','),
      if (inSession) '--detach',
      '--log',
      log.path,
    ];

    if (inSession) {
      stdout.writeln(
        'This session runs inside node "$nodeId": the services are refreshed '
        'by a detached process, as restarting the node ends this session. '
        'Reconnect in a few seconds; progress is logged to ${logFile.path}.',
      );
    }

    // The services left on the old version: warned about at the end.
    final stale = <InstalledService>[];
    final user = services.where((s) => !s.needsElevation).toList();
    if (user.isNotEmpty && await _runInherited(refresh(user, logFile)) != 0) {
      stale.addAll(user);
    }

    final system = services.where((s) => s.needsElevation).toList();
    if (system.isNotEmpty) {
      final command = refresh(system, elevated ? logFile : adminLogFile);
      if (elevated) {
        if (await _runInherited(command) != 0) stale.addAll(system);
      } else {
        // A Windows UAC prompt shows on the machine's own desktop, never in a
        // remote session; `sudo` asks in the terminal, which works anywhere.
        final canAsk =
            mayElevate &&
            stdin.hasTerminal &&
            !(Platform.isWindows && inSession);
        final asked = canAsk ? elevatedCommand(command) : null;
        if (asked != null) {
          stdout.writeln(
            Platform.isWindows
                ? 'The system services need administrator rights: approve the '
                      'Windows prompt.'
                : 'The system services need administrator rights: sudo asks '
                      'for your password.',
          );
          final before = adminLogFile.existsSync()
              ? adminLogFile.lengthSync()
              : 0;
          final code = await _runInherited(asked);
          if (Platform.isWindows && adminLogFile.existsSync()) {
            // The elevated run had its own window; show what it did.
            final raf = adminLogFile.openSync()..setPositionSync(before);
            stdout.write(utf8.decode(raf.readSync(1 << 20)));
            raf.closeSync();
          }
          if (code == uacDeclinedExitCode && Platform.isWindows) {
            stdout.writeln('The administrator prompt was declined.');
          }
          if (code != 0) {
            stale.addAll(system);
            _printAdminCommand(command);
          }
        } else {
          _printAdminCommand(command);
          stale.addAll(system);
        }
      }
    }
    if (stale.isNotEmpty) {
      _warnStaleServices(install, stale);
      throw _CliError(
        'omnyshell was updated, but not every service was refreshed '
        '(see above, ${logFile.path} and ${adminLogFile.path}).',
      );
    }
  }

  void _printAdminCommand(List<String> command) {
    stdout
      ..writeln('Refresh the system services as administrator:')
      ..writeln(
        Platform.isWindows
            ? '  ${displayCommand(command)}   (in a terminal run as Administrator)'
            : '  ${displayCommand(['sudo', ...command])}',
      );
  }

  /// The worker the new binary runs: reinstalls each of [roles] for this
  /// executable from its recorded config, restarting it only if it was
  /// running. With [detach], re-launches itself outside this process's tree
  /// first and returns — where a service restart would not kill it:
  ///
  /// - Linux: a transient systemd unit (a restart kills the service's whole
  ///   cgroup, detached children included). A system unit gets no `HOME`,
  ///   which the service registry is found by, so the variables it needs are
  ///   passed on.
  /// - Windows: a process created through WMI (`Win32_Process.Create`), whose
  ///   parent is the WMI service: ending the node's task ends that task's
  ///   job object, which a merely detached child would still belong to.
  /// - Elsewhere (macOS): a new session (`setsid`), outside the launchd job's
  ///   process group.
  Future<void> _refreshServices(
    List<String> roles, {
    required bool detach,
    String? logPath,
  }) async {
    if (detach) {
      final self = [
        ..._selfCommand(),
        'update',
        '--refresh-services',
        roles.join(','),
        if (logPath != null) ...['--log', logPath],
      ];
      final systemdRun = Platform.isLinux ? _findOnPath('systemd-run') : null;
      if (systemdRun != null) {
        final root = await _isElevated();
        const passOn = [
          'HOME',
          'USER',
          'LOGNAME',
          'PATH',
          'XDG_DATA_HOME',
          'XDG_RUNTIME_DIR',
          'OMNYSHELL_HOME',
        ];
        final r = await Process.run(systemdRun, [
          if (!root) '--user',
          '--collect',
          '--quiet',
          for (final name in passOn)
            if (Platform.environment[name] case final value?)
              '--setenv=$name=$value',
          ...self,
        ]);
        if (r.exitCode != 0) {
          throw _CliError('systemd-run failed: ${r.stderr}'.trim());
        }
      } else if (Platform.isWindows) {
        String ps(String s) => "'${s.replaceAll("'", "''")}'";
        final r = await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          '\$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create '
              '-Arguments @{CommandLine=${ps(windowsCommandLine(self))}}; '
              'exit \$r.ReturnValue',
        ]);
        if (r.exitCode != 0) {
          throw _CliError(
            'could not start the detached refresh (Win32_Process.Create '
                    'returned ${r.exitCode}): ${r.stderr}'
                .trim(),
          );
        }
      } else {
        await Process.start(
          self.first,
          self.skip(1).toList(),
          mode: ProcessStartMode.detached,
        );
      }
      stdout.writeln(
        'Refreshing ${roles.join(', ')} in the background'
        '${logPath == null ? '' : ' (log: $logPath)'}.',
      );
      return;
    }

    // The log is best-effort: a log that cannot be written (say, left
    // root-owned by an older run) must not fail a refresh that worked.
    var logWarned = false;
    void say(String message) {
      stdout.writeln(message);
      if (logPath == null) return;
      try {
        File(logPath).writeAsStringSync(
          '${DateTime.now().toIso8601String()} $message\n',
          mode: FileMode.append,
          flush: true,
        );
      } on FileSystemException catch (e) {
        if (!logWarned) {
          logWarned = true;
          stderr.writeln('warning: cannot write $logPath: ${e.message}');
        }
      }
    }

    final manager = _serviceManager();
    final failed = <String>[];
    for (final role in roles) {
      try {
        final (:descriptor, :status) = await _installedServiceForThisExecutable(
          manager,
          role,
        );
        final wasRunning = status == svc.ServiceStatus.running;
        await manager.reinstall(descriptor, startNow: wasRunning);
        say(
          'Refreshed the "$role" service (${descriptor.scope.name} scope, '
          'omnyshell $omnyShellVersion)'
          '${wasRunning ? ' and restarted it' : '; it stays stopped'}.',
        );
      } on Object catch (e) {
        failed.add(role);
        say('Could not refresh the "$role" service: $e');
      }
    }
    if (failed.isNotEmpty) {
      throw _CliError('not refreshed: ${failed.join(', ')}');
    }
  }
}

/// Refuses `sudo omnyshell update` on another user's installation (see
/// [sudoMisuse]).
void _refuseUnderSudo(Installation install) {
  final reason = sudoMisuse(install);
  if (reason != null) throw _CliError(reason);
}

/// The command that runs this same omnyshell (the AOT binary, or the Dart VM
/// with its snapshot or script).
List<String> _selfCommand() {
  final exe = Platform.resolvedExecutable;
  final script = Platform.script.isScheme('file')
      ? Platform.script.toFilePath()
      : null;
  bool same(String a, String b) {
    try {
      return File(a).resolveSymbolicLinksSync() ==
          File(b).resolveSymbolicLinksSync();
    } on FileSystemException {
      return a == b;
    }
  }

  return [
    exe,
    if (script != null && !same(script, exe)) ...[
      ...Platform.executableArguments,
      script,
    ],
  ];
}

/// Runs [argv] with this terminal as its stdin/stdout/stderr (so `sudo` and
/// the installers can prompt and show progress); returns its exit code.
Future<int> _runInherited(List<String> argv) async {
  final process = await Process.start(
    argv.first,
    argv.skip(1).toList(),
    mode: ProcessStartMode.inheritStdio,
    // A Windows `.bat`/`.cmd` shim (`dart.bat` from some installers) only
    // runs through the shell.
    runInShell:
        Platform.isWindows &&
        RegExp(r'\.(bat|cmd)$', caseSensitive: false).hasMatch(argv.first),
  );
  return process.exitCode;
}

/// The version `omnyshell --version` reports through [launcher], or `null`.
Future<String?> _versionOf(List<String> launcher) async {
  try {
    final r = await Process.run(launcher.first, [
      ...launcher.skip(1),
      '--version',
    ]);
    final match = RegExp(r'omnyshell (\S+)').firstMatch('${r.stdout}');
    return match?.group(1);
  } on Object {
    return null;
  }
}

/// The full path of [name] on `PATH`, or `null`.
String? _findOnPath(String name) {
  try {
    final r = Process.runSync(Platform.isWindows ? 'where' : 'which', [name]);
    if (r.exitCode != 0) return null;
    final first = '${r.stdout}'.split(RegExp(r'\r?\n')).first.trim();
    return first.isEmpty ? null : first;
  } on ProcessException {
    return null;
  }
}

/// Whether this process runs as root/Administrator.
Future<bool> _isElevated() async {
  try {
    return await const svc.SystemPrivilegeChecker().isElevated();
  } on Object {
    return false;
  }
}

// --- connect (interactive) ---------------------------------------------------

/// Translates the Enter key to a carriage return for raw passthrough to remote
/// full-screen apps.
///
/// Dart's raw mode disables `ICANON`/`ECHO` but not `ICRNL`, so the local
/// terminal delivers the Enter key as LF (`0x0a`). Remote apps in their own raw
/// mode — and especially their prompts (e.g. nano's "File Name to Write"
/// confirmation) — expect the CR (`0x0d`) that a real terminal or `ssh` sends,
/// and ignore a bare LF. Map LF to CR (collapsing any CRLF to a single CR) so
/// Enter is recognised everywhere. Only keystrokes (passthrough input) pass
/// through here; remote output is untouched.
List<int> _enterToCarriageReturn(List<int> bytes) {
  if (!bytes.contains(0x0a)) return bytes;
  final out = <int>[];
  for (final b in bytes) {
    if (b == 0x0a) {
      if (out.isNotEmpty && out.last == 0x0d) continue; // CRLF → CR
      out.add(0x0d);
    } else {
      out.add(b);
    }
  }
  return out;
}

class ConnectCommand extends Command<void> {
  ConnectCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'connect';

  @override
  String get description => 'Open an interactive shell on a node.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell connect web-01']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) throw _CliError('usage: omnyshell connect <node>');
    final nodeId = args.rest.first;
    final client = await _connectClient(args);
    try {
      final nodes = await client.listNodes();
      final descriptor = nodes.firstWhere(
        (n) => n.id.value == nodeId,
        orElse: () => throw _CliError('node not found: $nodeId'),
      );
      // Advertise the local terminal's type and geometry so the node can
      // allocate a PTY at the right size (full terminal apps like `nano` then
      // fill the window); falls back to env-var geometry on nodes without a PTY.
      final pty = stdout.hasTerminal
          ? PtySpec(
              term: Platform.environment['TERM'] ?? 'xterm-256color',
              cols: stdout.terminalColumns,
              rows: stdout.terminalLines,
            )
          : null;
      final session = await client.openSession(
        nodeId: nodeId,
        mode: SessionMode.shell,
        pty: pty,
      );

      exitCode = await _runInteractiveSession(
        client: client,
        descriptor: descriptor,
        session: session,
        nodeId: nodeId,
        pty: pty,
      );
    } finally {
      await client.close();
    }
  }
}

/// Drives the interactive line-editor loop over an open shell [session] (used by
/// both `connect` and `sessions resume`). Returns the process exit code, or `0`
/// if the session was detached. Does not close [client] — the caller owns it.
Future<int> _runInteractiveSession({
  required ClientRuntime client,
  required NodeDescriptor descriptor,
  required RemoteSession session,
  required String nodeId,
  required PtySpec? pty,
  bool resumedInAltScreen = false,
  Stream<List<int>>? inputOverride,
}) async {
  {
    // Forward live terminal resizes to the remote PTY (POSIX only). The line
    // editor is created further down; this holder lets the resize also reflow
    // its wrapped input line once it exists (see [LineEditor.setWidth]).
    LineEditor? resizeEditor;
    // Rebuilds the prompt on resize so its compact/full form re-evaluates for
    // the new width (setWidth alone only reflows the input, not the prompt).
    void Function()? resizeRedraw;
    StreamSubscription<ProcessSignal>? winch;
    if (pty != null && !Platform.isWindows) {
      winch = ProcessSignal.sigwinch.watch().listen((_) {
        if (stdout.hasTerminal) {
          session.resize(
            cols: stdout.terminalColumns,
            rows: stdout.terminalLines,
          );
          resizeEditor?.setWidth(stdout.terminalColumns);
          resizeRedraw?.call();
        }
      });
    }
    // The watcher only fires on *future* size changes, so send one resize now:
    // a resume onto a differently-sized device (or any drift since the session
    // was created) takes effect immediately instead of after the next manual
    // resize. Idempotent on a fresh connect (the size already matches).
    if (pty != null && !Platform.isWindows && stdout.hasTerminal) {
      session.resize(cols: stdout.terminalColumns, rows: stdout.terminalLines);
    }

    Duration? latency;
    try {
      latency = await client.ping();
    } catch (_) {
      latency = null;
    }
    stdout.writeln(
      _buildWelcome(
        node: descriptor,
        principal: client.principal,
        hubUri: client.config.hubUri,
        session: session,
        latency: latency,
        width: _terminalWidth(),
        color: _colorEnabled(),
      ),
    );

    final registry = LocalCommandRegistry.withDefaults()
      ..addFileTransferCommands()
      ..addAiCommand(color: _colorEnabled())
      ..addIdeCommand();
    final principal =
        client.principal?.displayName ?? client.principal?.id.value ?? 'user';
    // The remote shell's command language (POSIX, PowerShell, or cmd) decides
    // the completion-command syntax. The node reported it on session-open.
    // (The interactive loop itself — marker priming, command wrapping, the
    // in-flight/passthrough state machine — now lives in
    // [InteractiveShellController]; this keeps `dialect` only for TAB-completion.)
    final dialect = ShellDialect.forFamily(session.shellFamily);
    // Prompt state, updated from the controller's onPrompt callback (the marker
    // carries it). `cwd` also feeds local commands and TAB-completion.
    String? cwd;
    String? branch;
    String? gitStatus;
    String? privilege;

    // History is scoped per node UID + user so distinct connections never
    // mix; a UID change is detected, reported, and (optionally) migrated.
    final interactive = stdin.hasTerminal;
    final rawInput = inputOverride ?? stdin;
    final history = await _loadNodeHistory(
      principal: principal,
      nodeId: nodeId,
      nodeUid: descriptor.uid,
      // When driven by the dashboard (input forwarded from a shared stdin
      // broadcast), the migration prompt cannot read stdin directly, so migrate
      // history automatically instead of prompting.
      interactive: interactive && inputOverride == null,
    );
    late final LineEditor editor;
    late final InteractiveShellController controller;

    // A Ctrl-C handler installed by a running local command (e.g. the AI agent
    // registers one to offer to abort). Consulted only when no remote command
    // is in flight — otherwise Ctrl-C interrupts that command as usual.
    void Function()? agentInterrupt;

    void redraw() => editor.setPrompt(
      _buildPrompt(
        principal,
        nodeId,
        cwd ?? '?',
        branch: branch,
        gitStatus: gitStatus,
        privilege: privilege,
      ),
    );

    // Forward Ctrl-C to the remote: interrupt the running command (the remote
    // shell survives via its INT trap). Invoked both by the SIGINT handler
    // (the terminal keeps ISIG on, so Ctrl-C arrives as a signal, not a byte)
    // and by the line editor's 0x03 path on platforms that deliver the byte.
    void interruptRemote() {
      controller.interrupt();
      // While a command is in flight its trailing marker (which runs after the
      // interrupted command, since the shell survives) drives the repaint, so
      // do nothing here. At idle the editor just cleared its line on Ctrl-C, so
      // repaint the prompt — no marker round-trip is needed as nothing ran.
      if (!controller.inFlight) redraw();
    }

    // Routes Ctrl-C: while a local command (the AI agent) has registered an
    // interrupt handler and no remote command is running, give it the Ctrl-C
    // (so it can offer to abort) and unblock any prompt it is waiting on;
    // otherwise behave normally (interrupt the command / clear the line).
    void handleInterrupt() {
      if (agentInterrupt != null && !controller.inFlight) {
        agentInterrupt!();
        if (editor.hasPendingPrompt) editor.interrupt();
        return;
      }
      editor.interrupt();
    }

    final context = LocalCommandContext(
      client: client,
      registry: registry,
      node: descriptor,
      principal: client.principal,
      session: session,
      startedAt: DateTime.now(),
      writeLine: stdout.writeln,
      // Only offer interactive prompts when there is a terminal to read from;
      // non-interactive sessions auto-proceed (the confirm hook treats a null
      // readLine as "yes").
      readLine: interactive ? (prompt) => editor.prompt(prompt) : null,
      currentRemoteCwd: () => cwd,
      // Background output (e.g. `:drive watch`) repaints around the input line
      // using the same print-above path as the session's stdout listener.
      printAbove: (line) => editor.printAbove(() => stdout.writeln(line)),
      // Let the AI agent run commands in this live shell (PTY, shared cwd/env
      // and sudo credentials) instead of a fresh exec session. POSIX only — the
      // marker carries the exit code only there; other families use exec.
      runInSession: interactive && session.shellFamily == ShellFamily.posix
          ? (command) async {
              final r = await controller.runAgentCommand(command);
              return SessionCommandResult(
                exitCode: r.exitCode,
                output: utf8.decode(r.output, allowMalformed: true),
              );
            }
          : null,
      // `:env`/`:path` read and change the live shell's environment quietly.
      // POSIX and PowerShell only: their markers report the exit code, so a
      // rejected change is noticed (cmd's does not).
      captureInSession: interactive && session.shellFamily != ShellFamily.cmd
          ? (command) async {
              final r = await controller.runAgentCommand(command, quiet: true);
              return SessionCommandResult(
                exitCode: r.exitCode,
                output: utf8.decode(r.output, allowMalformed: true),
              );
            }
          : null,
      terminalWidth: _terminalWidth,
      // A running local command (the AI agent) can capture Ctrl-C to offer an
      // abort; cleared when it finishes. While it owns the screen, hide the idle
      // shell prompt so it doesn't flash between the agent's lines; restore it
      // (repaint) when the command returns.
      onInterruptRequest: interactive
          ? (h) {
              agentInterrupt = h;
              editor.hideIdlePrompt(h != null);
              if (h == null) redraw();
            }
          : null,
      // Full-width rule used by the AI agent to frame its interaction (the
      // agent colors it); sized to the terminal.
      horizontalRule: () => '─' * _terminalWidth(),
      // Full-screen takeover for `:ide`: pause the line editor so the TUI owns
      // raw input and the screen, then restore the prompt when it returns.
      runFullScreen: interactive ? (body) => editor.suspendInput(body) : null,
    );

    // Output handling (marker stripping, window grants, completion → prompt) is
    // driven by [InteractiveShellController], created below once the editor
    // exists. It calls back into `editor.printAbove`/`setPrompt`/`setPassthrough`.
    final exitFuture = session.exitCode;

    editor = LineEditor(
      input: rawInput,
      output: stdout.write,
      history: history,
      interactive: interactive,
      width: _terminalWidth(),
      setRawMode: (raw) {
        // Some terminals (or non-TTY stdin) reject mode changes; ignore.
        try {
          stdin.echoMode = !raw;
          stdin.lineMode = !raw;
        } on Object {
          // Leave the terminal in whatever mode it already had.
        }
      },
      onInterrupt: interruptRemote,
      onEof: () => controller.close(),
      onRaw: (bytes) => controller.sendRaw(_enterToCarriageReturn(bytes)),
      onComplete: (word, isCommand) async {
        // Skip completion while a command owns the terminal. (Tab only reaches
        // here in line mode anyway; the editor also suppresses completion while
        // a prompt is awaiting an answer.)
        if (controller.inFlight) {
          return const <String>[];
        }
        // `:` commands are local: complete their names here, not on the node.
        if (isCommand && word.startsWith(':')) {
          return registry.completeCommandName(word);
        }
        try {
          // Run the candidate generator as a one-off exec in the session's
          // current directory, so relative-path completion is correct. The
          // snippet and the interpreter both follow the session's shell family
          // (the `shellFamily` hint routes exec to that family on the node, even
          // on Windows where exec otherwise defaults to cmd.exe).
          final result = await client
              .execute(
                nodeId: nodeId,
                command: dialect.completionCommand(word, isCommand: isCommand),
                cwd: cwd,
                shellFamily: session.shellFamily,
              )
              .timeout(const Duration(seconds: 4));
          final candidates = utf8
              .decode(result.stdout, allowMalformed: true)
              .split('\n')
              .map((s) => s.trimRight())
              .where((s) => s.isNotEmpty)
              .toList();
          // Cap the list so a huge directory cannot flood the terminal.
          return candidates.length > 200
              ? candidates.sublist(0, 200)
              : candidates;
        } on Object {
          return const <String>[]; // completion is best-effort
        }
      },
      onLine: (line) async {
        if (line.isNotEmpty) await editor.addHistory(line);
        if (registry.isLocalCommand(line)) {
          await registry.handle(line, context);
          if (context.exitRequested) {
            // `:detach` already parked the session server-side and tore down
            // the local channel; closing it would kill the remote shell, so
            // only close on a real `:exit`/`:quit`.
            if (!context.detachRequested) await controller.close();
          } else {
            redraw();
          }
        } else {
          // The controller wraps the command with a completion marker, hands the
          // terminal to it in raw passthrough (via the onPassthrough callback),
          // and repaints the prompt when the marker returns. A blank line just
          // repaints — no remote round-trip.
          controller.submitLine(line);
        }
      },
    );
    // Now that the editor exists, let live resizes reflow its input line and
    // re-evaluate the prompt's compact/full form.
    resizeEditor = editor;
    resizeRedraw = redraw;
    // The controller drives the protocol loop: it primes the prompt, strips
    // markers from output (forwarding clean bytes through the editor's
    // print-above so the input line is preserved), tracks completion/cwd, and
    // toggles passthrough. Resume-into-full-screen and the init/marker priming
    // are handled inside start().
    controller = InteractiveShellController(
      session: session,
      interactive: interactive,
      resumedInAltScreen: resumedInAltScreen,
      onOutput: (bytes) => editor.printAbove(() => stdout.add(bytes)),
      onStderr: stderr.add,
      onPrompt: (state) {
        cwd = state.cwd;
        branch = state.branch;
        gitStatus = state.gitStatus;
        privilege = state.privilege;
        redraw();
      },
      onPassthrough: (active) {
        if (interactive) editor.setPassthrough(active);
      },
    );

    editor.start();
    controller.start();

    // Intercept Ctrl-C at the process level (interactive sessions only). Raw
    // mode (lineMode=false) clears ICANON but not ISIG, so the terminal still
    // raises SIGINT on Ctrl-C — which would otherwise terminate omnyshell
    // before any byte reaches the editor. Catching it both keeps omnyshell
    // alive and lets us relay the interrupt to the remote (discarding the
    // local line first in line mode). Non-interactive runs keep the default
    // (terminate) so a scripted session can still be killed with Ctrl-C.
    StreamSubscription<ProcessSignal>? sigint;
    if (interactive) {
      sigint = ProcessSignal.sigint.watch().listen((_) => handleInterrupt());
    }

    final code = await exitFuture;
    await winch?.cancel();
    await sigint?.cancel();
    await controller.dispose();
    // Release per-command resources (e.g. the AI agent's HTTP client / open
    // sockets) so they cannot keep the process alive after exit/detach.
    await registry.dispose();
    await editor.close();
    if (context.detachRequested) {
      // `:detach` already printed the confirmation and resume hint, and the
      // remote shell keeps running — nothing more to report here. Still restore
      // the local terminal: a full-screen program may have left DEC private
      // modes on (mouse tracking, bracketed paste…) that would otherwise smear
      // stray escape sequences onto the terminal after we exit.
      stdout.write(_terminalModeReset);
      return 0;
    }
    if (session.wasDetached) {
      // Detached from another window (possibly mid full-screen program): restore
      // the local terminal so it is usable again, then point the user at how to
      // resume. The program owned the terminal and may have enabled DEC private
      // modes we must undo here — alt-screen, hidden cursor and SGR attributes,
      // but also mouse reporting and bracketed paste. Leaving mouse tracking on
      // makes every later mouse move spew SGR mouse reports (`ESC[<…M`) onto the
      // detached terminal; disable every mouse mode (1000/1002/1003 trackers and
      // the 1005/1006/1015 encodings) and bracketed paste (2004) too.
      stdout.write(_terminalModeReset);
      final shortId = session.detachOutcome?.shortId ?? '';
      stdout.writeln(_hrule());
      stdout.writeln(
        'Session detached (from another window) · ${descriptor.id.value}',
      );
      if (shortId.isNotEmpty) {
        stdout.writeln(
          'Resume with: omnyshell sessions resume '
          '${descriptor.id.value} $shortId',
        );
      }
      return 0;
    }
    // Close with a full-width rule so the finalized session output is clearly
    // separated from whatever the local terminal prints next.
    stdout.writeln(_hrule());
    stdout.writeln(
      'Session closed (exit $code) · ${descriptor.id.value} @ '
      '${client.config.hubUri}',
    );
    return code == -1 ? 0 : code;
  }
}

// --- local -------------------------------------------------------------------

/// The local user's login name, for the prompt and synthetic principal.
String _localUserName() {
  for (final key in const ['USER', 'USERNAME', 'LOGNAME']) {
    final v = Platform.environment[key];
    if (v != null && v.trim().isNotEmpty) return v.trim();
  }
  return 'user';
}

/// `omnyshell local [directory]` — open an interactive omnyShell terminal on
/// this machine, running the shell directly with no Hub, Node, or network. The
/// optional [directory] positional sets the shell's starting working directory
/// (`.` for the current directory); it defaults to the home directory.
///
/// Reuses the same terminal UI as `connect` (the [InteractiveShellController] +
/// [LineEditor]) by adapting a locally-started [ShellSession] to the
/// transport-free [ShellSessionPort] via [LocalShellSession]. The shell is built
/// exactly like a node's (PTY backend selection, profile PATH, home directory).
class LocalShellCommand extends Command<void> {
  LocalShellCommand() {
    argParser
      ..addOption(
        'shell',
        help: r'Shell to launch (default $SHELL, %COMSPEC% on Windows)',
      )
      ..addOption(
        'profile',
        help:
            'Path to the env profile applied to the shell (default '
            '~/.omnyshell/profile.yaml). Its env (notably PATH) is loaded; a '
            'locally-launched shell also inherits your current environment.',
      )
      ..addFlag(
        'profile-sync',
        negatable: false,
        help:
            'Derive PATH from your shell rc and update the profile before '
            'starting (off by default — a local shell already inherits your '
            'PATH).',
      )
      ..addOption(
        'pty-backend',
        allowed: ['script', 'native', 'none'],
        defaultsTo: 'script',
        help:
            'PTY backend for the interactive shell:\n'
            '"script" (default) uses the system script(1) utility — no native '
            'lib, no live resize;\n'
            '"native" uses portable_pty (FFI) — temporarily deprecated '
            '(intermittent native crash);\n'
            '"none" disables the PTY (pipe shell with env-var geometry).',
      );
  }

  @override
  String get name => 'local';

  @override
  String get description =>
      'Open an interactive omnyShell terminal on this machine (no Hub).';

  @override
  String get invocation => 'omnyshell local [directory] [options]';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell local',
    'omnyshell local .',
    'omnyshell local ~/projects/foo',
    'omnyshell local --shell bash',
    'omnyshell local --pty-backend none',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final shell = args['shell'] as String?;

    // Mirror `node start`: load the env profile (PATH) and start the shell in
    // the user's home directory. Profile sync is opt-in here — unlike a node,
    // a locally-launched shell already inherits the operator's live PATH via
    // includeParentEnvironment.
    final profilePath =
        (args['profile'] as String?) ?? NodeProfile.defaultPath();
    if (args['profile-sync'] as bool) {
      await _runProfileSync(
        profilePath: profilePath,
        shell: _resolveNodeShell(shell),
        assumeYes: false,
        quietWhenUnchanged: true,
        reportRestart: false,
      );
    }
    final env = NodeProfile.load(path: profilePath).env;
    final home = _resolveNodeHome(env);

    // Optional working directory: `omnyshell local [dir]` (`.` for the current
    // directory); defaults to the home directory, as before.
    final startDir = _resolveLocalStartDir(args.rest, fallback: home);

    // The pipe backend is both the PTY fallback and the one-shot exec backend
    // for TAB completion (completion requests carry no PTY, so the decorators
    // delegate to it anyway).
    final pipe = ProcessShellBackend(
      defaultShell: shell,
      baseEnvironment: env,
      workingDirectory: startDir,
    );
    final ShellBackend backend;
    switch (args['pty-backend'] as String) {
      case 'native':
        throw _CliError(
          'the "native" pty-backend is currently disabled; use "script" '
          '(default) or "none"',
        );
      case 'none':
        backend = pipe;
      default: // 'script'
        backend = Platform.isWindows
            ? WinptyShellBackend(
                defaultShell: shell,
                fallback: pipe,
                baseEnvironment: env,
                workingDirectory: startDir,
                onWarning: stderr.writeln,
              )
            : ScriptPtyShellBackend(
                defaultShell: shell,
                fallback: pipe,
                baseEnvironment: env,
                workingDirectory: startDir,
                onWarning: stderr.writeln,
              );
    }

    // Advertise the local terminal's geometry so the PTY is sized to the window.
    final pty = stdout.hasTerminal
        ? PtySpec(
            term: Platform.environment['TERM'] ?? 'xterm-256color',
            cols: stdout.terminalColumns,
            rows: stdout.terminalLines,
          )
        : null;

    final ShellSession shellSession;
    try {
      shellSession = await backend.start(
        ShellRequest(mode: SessionMode.shell, pty: pty),
      );
    } on Object catch (e) {
      throw _CliError('failed to start local shell: $e');
    }
    final session = LocalShellSession(shellSession);

    exitCode = await _runLocalInteractiveSession(
      session: session,
      completionBackend: pipe,
      pty: pty,
    );
  }
}

// --- ide (full-screen TUI) ---------------------------------------------------

/// `omnyshell ide [directory]` — open the full-screen TUI IDE directly on this
/// machine's filesystem, without first starting a shell session. The optional
/// [directory] positional sets the IDE root (`.` for the current directory); it
/// defaults to the current directory.
///
/// The same editor as the in-session `:ide` command — both go through
/// [runIdeApp], so the file tree, tabs, git gutter, integrated terminal and AI
/// agent are wired identically. `:ide` remains the way to edit a **remote**
/// node's filesystem from `omnyshell connect`; this command is local-only.
class IdeCliCommand extends Command<void> {
  @override
  String get name => 'ide';

  @override
  String get description =>
      'Open the full-screen TUI IDE on a local directory (file tree + editor).';

  @override
  String get invocation => 'omnyshell ide [directory]';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell ide',
    'omnyshell ide .',
    'omnyshell ide ~/projects/foo',
  ]);

  @override
  Future<void> run() async {
    // Argument errors are reported before the terminal check, so a bad path is
    // diagnosed as such even when the IDE could not have run anyway.
    // No argument opens the current directory, like `:ide` with no path.
    final root =
        _resolveLocalStartDir(argResults!.rest, command: 'ide') ??
        resolveLocalIdeRoot(null);
    if (!stdout.hasTerminal || !stdin.hasTerminal) {
      throw _CliError('ide requires an interactive terminal.');
    }

    // The IDE's terminal panel and the agent's run_command run through the
    // local ProcessCommandRunner (`%ComSpec% /c` on Windows, `$SHELL -c`
    // elsewhere), so the agent's command syntax follows the same split.
    await runIdeApp(
      workspace: LocalWorkspace(root),
      shellFamily: Platform.isWindows ? ShellFamily.cmd : ShellFamily.posix,
    );
  }
}

/// Drives the interactive line-editor loop over a locally-started shell
/// [session]. The local counterpart to [_runInteractiveSession]: same
/// [LineEditor] + [InteractiveShellController] wiring, but with no client, Hub,
/// node descriptor or network — completion runs as a one-shot local exec on
/// [completionBackend], and the local-command set is the Hub-free subset plus
/// the AI agent. Returns the shell's exit code.
Future<int> _runLocalInteractiveSession({
  required LocalShellSession session,
  required ProcessShellBackend completionBackend,
  required PtySpec? pty,
}) async {
  // Forward live terminal resizes to the local PTY (POSIX only). The line
  // editor is created further down; this holder lets the resize also reflow its
  // wrapped input line once it exists (see [LineEditor.setWidth]).
  LineEditor? resizeEditor;
  // Rebuilds the prompt on resize so its compact/full form re-evaluates for the
  // new width (setWidth alone only reflows the input, not the prompt).
  void Function()? resizeRedraw;
  StreamSubscription<ProcessSignal>? winch;
  if (pty != null && !Platform.isWindows) {
    winch = ProcessSignal.sigwinch.watch().listen((_) {
      if (stdout.hasTerminal) {
        session.resize(
          cols: stdout.terminalColumns,
          rows: stdout.terminalLines,
        );
        resizeEditor?.setWidth(stdout.terminalColumns);
        resizeRedraw?.call();
      }
    });
  }

  final principal = _localUserName();
  final hostname = Platform.localHostname;
  stdout.writeln(
    _buildLocalWelcome(
      principal: principal,
      hostname: hostname,
      session: session,
      width: _terminalWidth(),
      color: _colorEnabled(),
    ),
  );

  final registry = LocalCommandRegistry.withLocalDefaults()
    ..addAiCommand(color: _colorEnabled())
    ..addIdeCommand();

  // A synthetic descriptor + principal so local `:commands` (`:info`, `:os`,
  // `:whoami`…) and the AI agent's environment read this machine's details.
  final localNode = NodeDescriptor(
    id: NodeId('local'),
    displayName: hostname,
    platform: PlatformInfoLocal.local(agentVersion: omnyShellVersion),
    online: true,
  );
  final localPrincipal = Principal(
    id: PrincipalId(principal),
    displayName: principal,
    roles: const {'local'},
  );

  final dialect = ShellDialect.forFamily(session.shellFamily);
  String? cwd;
  String? branch;
  String? gitStatus;
  String? privilege;

  final interactive = stdin.hasTerminal;
  final history = await CommandHistory.load(key: 'local@$hostname');
  late final LineEditor editor;
  late final InteractiveShellController controller;
  void Function()? agentInterrupt;

  void redraw() => editor.setPrompt(
    _buildPrompt(
      principal,
      hostname,
      cwd ?? '?',
      branch: branch,
      gitStatus: gitStatus,
      privilege: privilege,
    ),
  );

  void interruptRemote() {
    controller.interrupt();
    if (!controller.inFlight) redraw();
  }

  void handleInterrupt() {
    if (agentInterrupt != null && !controller.inFlight) {
      agentInterrupt!();
      if (editor.hasPendingPrompt) editor.interrupt();
      return;
    }
    editor.interrupt();
  }

  final context = LocalCommandContext(
    node: localNode,
    principal: localPrincipal,
    session: null,
    shellFamily: session.shellFamily,
    registry: registry,
    startedAt: DateTime.now(),
    writeLine: stdout.writeln,
    readLine: interactive ? (prompt) => editor.prompt(prompt) : null,
    currentRemoteCwd: () => cwd,
    printAbove: (line) => editor.printAbove(() => stdout.writeln(line)),
    // Run the AI agent's commands in this live local shell (shared PTY, cwd/env
    // and sudo credentials), exactly like the remote interactive path.
    runInSession: interactive
        ? (command) async {
            final r = await controller.runAgentCommand(command);
            return SessionCommandResult(
              exitCode: r.exitCode,
              output: utf8.decode(r.output, allowMalformed: true),
            );
          }
        : null,
    // `:env`/`:path` read and change the live shell's environment quietly.
    // Not in cmd, as in connect mode: its marker reports no exit code (a
    // rejected change would go unnoticed) and `set "…"` expands `%VAR%` in
    // the value.
    captureInSession: interactive && session.shellFamily != ShellFamily.cmd
        ? (command) async {
            final r = await controller.runAgentCommand(command, quiet: true);
            return SessionCommandResult(
              exitCode: r.exitCode,
              output: utf8.decode(r.output, allowMalformed: true),
            );
          }
        : null,
    // There is no client in local mode: the system `:` commands (`:ps`,
    // `:find`, …) run their scripts on this machine through the same backend
    // TAB completion uses.
    nodeExec: (command, {shellFamily, cwd}) => localExec(
      completionBackend,
      command,
      shellFamily: shellFamily,
      cwd: cwd,
    ),
    terminalWidth: _terminalWidth,
    onInterruptRequest: interactive
        ? (h) {
            agentInterrupt = h;
            editor.hideIdlePrompt(h != null);
            if (h == null) redraw();
          }
        : null,
    horizontalRule: () => '─' * _terminalWidth(),
    runFullScreen: interactive ? (body) => editor.suspendInput(body) : null,
  );

  editor = LineEditor(
    input: stdin,
    output: stdout.write,
    history: history,
    interactive: interactive,
    width: _terminalWidth(),
    setRawMode: (raw) {
      try {
        stdin.echoMode = !raw;
        stdin.lineMode = !raw;
      } on Object {
        // Leave the terminal in whatever mode it already had.
      }
    },
    onInterrupt: interruptRemote,
    onEof: () => session.closeStdin(),
    onRaw: (bytes) => controller.sendRaw(_enterToCarriageReturn(bytes)),
    onComplete: (word, isCommand) async {
      if (controller.inFlight) return const <String>[];
      if (isCommand && word.startsWith(':')) {
        return registry.completeCommandName(word);
      }
      try {
        return await localCompletionCandidates(
          completionBackend,
          dialect,
          word,
          isCommand: isCommand,
          family: session.shellFamily,
          cwd: cwd,
        );
      } on Object {
        return const <String>[]; // completion is best-effort
      }
    },
    onLine: (line) async {
      if (line.isNotEmpty) await editor.addHistory(line);
      if (registry.isLocalCommand(line)) {
        await registry.handle(line, context);
        if (context.exitRequested) {
          await controller.close();
        } else {
          redraw();
        }
      } else {
        controller.submitLine(line);
      }
    },
  );
  // Now that the editor exists, let live resizes reflow its input line and
  // re-evaluate the prompt's compact/full form.
  resizeEditor = editor;
  resizeRedraw = redraw;

  controller = InteractiveShellController(
    session: session,
    interactive: interactive,
    onOutput: (bytes) => editor.printAbove(() => stdout.add(bytes)),
    onStderr: stderr.add,
    onPrompt: (state) {
      cwd = state.cwd;
      branch = state.branch;
      gitStatus = state.gitStatus;
      privilege = state.privilege;
      redraw();
    },
    onPassthrough: (active) {
      if (interactive) editor.setPassthrough(active);
    },
  );

  editor.start();
  controller.start();

  StreamSubscription<ProcessSignal>? sigint;
  if (interactive) {
    sigint = ProcessSignal.sigint.watch().listen((_) => handleInterrupt());
  }

  final code = await session.exitCode;
  await winch?.cancel();
  await sigint?.cancel();
  await controller.dispose();
  await registry.dispose();
  await editor.close();
  // Restore the local terminal: a full-screen program (vim, claude…) may have
  // left DEC private modes on (alt-screen, mouse tracking, bracketed paste).
  stdout.write(_terminalModeReset);
  stdout.writeln(_hrule());
  stdout.writeln('Session closed (exit $code) · local');
  return code == -1 ? 0 : code;
}

/// Builds the welcome banner shown when a local session starts. The local
/// counterpart to [_buildWelcome] — no node descriptor, Hub or latency, just
/// this machine's identity and shell.
String _buildLocalWelcome({
  required String principal,
  required String hostname,
  required LocalShellSession session,
  required int width,
  required bool color,
}) {
  const reset = '\u001b[0m';
  const green = '\u001b[32m';
  const dim = '\u001b[2m';
  String paint(String code, String text) => color ? '$code$text$reset' : text;

  final rule = paint(dim, '─' * width);
  final lines = <String>[];
  void row(String label, String value) =>
      lines.add(' ${label.padRight(10)} $value');

  lines.add(rule);
  lines.add(
    ' ${paint(green, 'OmnyShell')} ${paint(dim, 'v$omnyShellVersion')} · '
    'local shell on ${paint(green, hostname)}',
  );
  lines.add(rule);
  row('Host', '${Platform.operatingSystem} · $hostname');
  row('User', principal);
  row('Shell', _localShellFamilyLabel(session.shellFamily));
  lines.add(rule);
  lines.add(paint(dim, ' Local commands start with ":" — try :help'));
  lines.add(rule);
  return lines.join('\n');
}

/// A human-readable label for a local shell's command-language family.
String _localShellFamilyLabel(ShellFamily family) => switch (family) {
  ShellFamily.posix => 'POSIX (sh/bash)',
  ShellFamily.powershell => 'PowerShell',
  ShellFamily.cmd => 'cmd.exe',
};

/// Loads the command history for an interactive session, scoped per connecting
/// [principal] and the node's [nodeUid].
///
/// The last-seen UID for the `<principal>@<nodeId>` connection target is tracked
/// in a [UidStore] under `~/.omnyshell/node-uids/`. When the node reports a UID
/// that differs from the previously recorded one, the user is alerted: in an
/// [interactive] session they are prompted to migrate the prior UID's history
/// into the new UID's history; a non-interactive session migrates automatically.
/// The old history file is always left intact as a backup.
///
/// When the node reports no UID, history falls back to the legacy
/// `<principal>@<nodeId>` key with no tracking.
Future<CommandHistory> _loadNodeHistory({
  required String principal,
  required String nodeId,
  required OmnyUid? nodeUid,
  required bool interactive,
}) async {
  if (nodeUid == null) {
    return CommandHistory.load(key: '$principal@$nodeId');
  }

  final newKey = '$principal@${nodeUid.value}';
  final sep = Platform.pathSeparator;
  final store = UidStore(
    fileName:
        'node-uids$sep${CommandHistory.sanitizeKey('$principal@$nodeId')}.uid',
  );

  UidResolution res;
  try {
    res = await store.resolve(nodeUid);
  } on Object {
    // A failure tracking the UID must never block the session.
    return CommandHistory.load(key: newKey);
  }

  final previous = res.previous;
  if (res.changed && previous != null) {
    stdout.writeln(
      '⚠ Node "$nodeId" UID changed: ${previous.value} -> ${nodeUid.value}',
    );
    stdout.writeln('  Command history is now tracked under the new UID.');
    var migrate = true; // non-interactive sessions migrate automatically
    if (interactive) {
      stdout.write('  Migrate previous command history to the new UID? [y/N] ');
      final answer = stdin.readLineSync()?.trim().toLowerCase() ?? '';
      migrate = answer == 'y' || answer == 'yes';
    }
    if (migrate) {
      await CommandHistory.migrate(
        fromKey: '$principal@${previous.value}',
        toKey: newKey,
      );
      stdout.writeln('  Previous history migrated.');
    }
  }

  return CommandHistory.load(key: newKey);
}

/// Builds the interactive prompt line shown before each command.
///
/// Format: `user@node:cwd git(branch +S ~M ?U) (⚠ root) $`. The `git(...)`
/// segment appears only when [branch] is set (a git-managed remote cwd), with
/// the `+S ~M ?U` counts shown only when [gitStatus] is non-empty. The
/// `(⚠ privilege)` segment appears only when [privilege] is set (superuser).
///
/// Colorizes segments when stdout is a TTY (and `NO_COLOR` is unset), otherwise
/// returns a plain prompt: `user@node` green, `cwd` cyan, the git segment blue
/// with a red branch and green status counts, and the privilege warning bold red.
String _buildPrompt(
  String principal,
  String node,
  String cwd, {
  String? branch,
  String? gitStatus,
  String? privilege,
}) => formatShellPrompt(
  principal: principal,
  node: node,
  cwd: cwd,
  branch: branch,
  gitStatus: gitStatus,
  privilege: privilege,
  color: _colorEnabled(),
  width: _terminalWidth(),
);

/// Whether ANSI colors should be emitted: only on a TTY with `NO_COLOR` unset.
bool _colorEnabled() =>
    stdout.hasTerminal && !Platform.environment.containsKey('NO_COLOR');

/// The full width of the output terminal, or 80 when stdout is not a terminal.
int _terminalWidth() => stdout.hasTerminal ? stdout.terminalColumns : 80;

/// A dim, full-width horizontal rule sized to the current terminal.
String _hrule() {
  final line = '─' * _terminalWidth();
  if (!_colorEnabled()) return line;
  return '\u001b[2m$line\u001b[0m';
}

/// Builds the multi-line welcome banner shown after connecting to a node.
///
/// Rule-separated layout: a header line with the node id and online status, a
/// details block (node, platform, capabilities, labels, user, Hub, latency,
/// session), and the local-commands hint — fenced by full-width rules. Pure:
/// all values are passed in so the result is deterministic and testable.
String _buildWelcome({
  required NodeDescriptor node,
  required Principal? principal,
  required Uri hubUri,
  required RemoteSession session,
  required Duration? latency,
  required int width,
  required bool color,
}) {
  const reset = '\u001b[0m';
  const green = '\u001b[32m';
  const red = '\u001b[31m';
  const dim = '\u001b[2m';
  String paint(String code, String text) => color ? '$code$text$reset' : text;

  final rule = paint(dim, '─' * width);
  final dot = paint(node.online ? green : red, '●');
  final status = node.online ? 'online' : 'offline';

  final lines = <String>[];
  void row(String label, String value) =>
      lines.add(' ${label.padRight(10)} $value');

  lines.add(rule);
  lines.add(
    ' ${paint(green, 'OmnyShell')} ${paint(dim, 'v$omnyShellVersion')} · '
    'connected to ${paint(green, node.id.value)}   $dot $status',
  );
  lines.add(rule);

  final displayName = node.displayName.isEmpty
      ? node.id.value
      : '${node.id.value} (${node.displayName})';
  row('Node', displayName);
  if (node.uid != null) row('UID', node.uid!.value);
  row(
    'Platform',
    '${node.platform.os}/${node.platform.arch} · ${node.platform.hostname}',
  );
  row('Agent', node.platform.agentVersion);

  final caps = node.capabilities;
  if (caps != null) {
    if (caps.shells.isNotEmpty) row('Shells', caps.shells.join(', '));
    if (caps.features.isNotEmpty) row('Features', caps.features.join(', '));
    row('Sessions', 'max ${caps.maxSessions}');
  }

  if (node.labels.isNotEmpty) {
    row(
      'Labels',
      node.labels.entries.map((e) => '${e.key}=${e.value}').join(', '),
    );
  }

  final p = principal;
  if (p != null) {
    final roles = (p.roles.toList()..sort()).join(', ');
    final who = '${p.displayName} (${p.id.value})';
    row('User', roles.isEmpty ? who : '$who · $roles');
  } else {
    row('User', 'user');
  }

  row('Hub', hubUri.toString());
  row('Latency', latency == null ? 'n/a' : '${latency.inMilliseconds}ms');
  row('Session', '${session.id?.value ?? '(pending)'} · ${session.mode.name}');

  lines.add(rule);
  lines.add(' Type :help for local commands.');
  lines.add(rule);

  return lines.join('\n');
}

// --- exec --------------------------------------------------------------------

/// An ephemeral remote path used when `--mount-path` is omitted. It is rooted at
/// the node user's home via a leading `~` (expanded node-side by both the drive
/// service and the exec backend), so the mount lands somewhere writable even
/// when the node process's working directory is not — and the mount and the
/// command still share the same location.
String _ephemeralMountPath(String name) {
  final slug = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_.-]+'), '-');
  final trimmed = slug.replaceAll(RegExp(r'^-+|-+$'), '');
  final base = trimmed.isEmpty ? 'run' : trimmed;
  final id = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  return '~/.omnyshell/run/$base-${id.substring(id.length - 6)}';
}

/// Mounts [localDir] onto [nodeId], runs [command] inside it, and syncs the
/// node's modifications back to local. Shared by `exec --mount` and `run`.
///
/// The mount is always read-write so remote changes can be pulled back. With
/// `syncInterval > 0` the mount is also synced periodically while the command
/// runs; a final sync always runs on completion. The mount is left registered
/// unless [unmount] is set, in which case [cleanRemote] also deletes the node's
/// copy. Sets [exitCode] to the remote command's exit code.
Future<void> _execWithMount(
  ArgResults args, {
  required String nodeId,
  required String command,
  required String localDir,
  PathFilter? filter,
  String? remoteCwdSubPath,
  String? mountNameDefault,
}) async {
  final explicitCwd = args['cwd'] as String?;
  final mountName = args['mount-name'] as String?;
  final explicitMountPath = args['mount-path'] as String?;
  final initialSync = args['initial-sync'] as bool;
  final syncInterval =
      int.tryParse((args['sync-interval'] as String?) ?? '0') ?? 0;
  final unmount = args['unmount'] as bool;
  final cleanRemote = args['clean-remote'] as bool;
  final fresh = args['fresh'] as bool;

  // No explicit sub-path filter (plain run/exec, or a collapsed --with): fall
  // back to the mounted directory's .omnyignore (or --ignore-file). Resolve once
  // here so the reuse lookup below and the mount below agree on the filter.
  filter = await resolveDirMountFilter(
    localDir: localDir,
    explicit: filter,
    ignoreFileName: args['ignore-file'] as String?,
  );

  final client = await _connectClient(args);
  final bar = SyncProgressBar();
  try {
    final mgr = await DriveManager.open(client);

    // Reuse a matching mount (same node + local dir; same --mount-path when
    // given, else any previous ephemeral one) unless --fresh is set. On reuse
    // the first sync is authoritative local→remote: the node is made to mirror
    // the local tree (reusing files already there), without pulling, modifying,
    // or deleting anything in the local directory.
    final existing = fresh
        ? null
        : mgr.findReusableDirMount(
            nodeId: nodeId,
            localDir: localDir,
            remotePath: explicitMountPath,
            filter: filter,
          );

    final MountRecord rec;
    if (existing != null) {
      stderr.writeln('reusing mount ${existing.id} (${existing.remotePath})');
      final o = await mgr.pushLocalMirror(existing.id, onProgress: bar.update);
      bar.finish();
      rec = o.record;
    } else {
      rec = await mgr.mountDirectory(
        localDir: localDir,
        nodeId: nodeId,
        remotePath:
            explicitMountPath ??
            _ephemeralMountPath(
              mountName ?? mountNameDefault ?? _localDirName(localDir),
            ),
        name: mountName,
        readWrite: true,
        initialSync: initialSync,
        ephemeral: explicitMountPath == null,
        filter: filter,
        onProgress: bar.update,
      );
      bar.finish();
    }
    final cwd =
        explicitCwd ??
        (remoteCwdSubPath == null
            ? rec.remotePath
            : p.posix.join(rec.remotePath, remoteCwdSubPath));

    // Periodic sync-back while the command runs (remote-only changes pull down).
    Timer? poll;
    if (syncInterval > 0) {
      var syncing = false;
      poll = Timer.periodic(Duration(seconds: syncInterval), (_) async {
        if (syncing) return;
        syncing = true;
        try {
          await mgr.sync(rec.id, onProgress: bar.update);
          bar.finish();
        } on Object catch (e) {
          bar.finish();
          stderr.writeln('periodic sync failed: $e');
        } finally {
          syncing = false;
        }
      });
    }

    final int code;
    try {
      code = await client.executeStreaming(
        nodeId: nodeId,
        command: command,
        cwd: cwd,
        onStdout: stdout.add,
        onStderr: stderr.add,
      );
    } finally {
      poll?.cancel();
    }

    // Final sync: pull whatever the command changed on the node.
    await mgr.sync(rec.id, onProgress: bar.update);
    bar.finish();

    if (unmount) {
      await mgr.unmount(rec.id, keepRemote: !cleanRemote);
    } else {
      stderr.writeln(
        'mount ${rec.id} kept (sync with "omnyshell drive sync ${rec.id}", '
        'tear down with "omnyshell drive unmount ${rec.id}").',
      );
    }
    exitCode = code;
  } on DriveException catch (e) {
    bar.finish();
    throw _CliError(e.message);
  } finally {
    await client.close();
  }
}

String _localDirName(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty);
  return parts.isEmpty ? 'run' : parts.last;
}

class ExecCommand extends Command<void> {
  ExecCommand() {
    _addConnectionOptions(argParser);
    _addExecMountOptions(argParser);
  }

  @override
  String get name => 'exec';

  @override
  String get description => 'Run a command on a node and print its output.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell exec web-01 "uname -a"',
    'omnyshell exec web-01 "make build" --cwd /srv/app',
    'omnyshell exec web-01 "make build" --mount ./src --sync-interval 10',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.length < 2) {
      throw _CliError('usage: omnyshell exec <node> "<command>"');
    }
    final nodeId = args.rest.first;
    final command = args.rest.sublist(1).join(' ');

    final mount = args['mount'] as String?;
    if (mount != null && mount.isNotEmpty) {
      await _execWithMount(
        args,
        nodeId: nodeId,
        command: command,
        localDir: mount,
      );
      return;
    }

    final client = await _connectClient(args);
    try {
      exitCode = await client.executeStreaming(
        nodeId: nodeId,
        command: command,
        cwd: args['cwd'] as String?,
        onStdout: stdout.add,
        onStderr: stderr.add,
      );
    } finally {
      await client.close();
    }
  }
}

// --- run ---------------------------------------------------------------------

class RunCommand extends Command<void> {
  RunCommand() {
    _addConnectionOptions(argParser);
    // `run` mounts a directory by definition, so it uses --dir instead of the
    // optional --mount that `exec` exposes.
    _addExecMountOptions(argParser, includeMount: false);
    argParser
      ..addOption(
        'dir',
        help: 'Local directory to mount and run inside (default: current dir).',
        defaultsTo: '.',
      )
      ..addMultiOption(
        'with',
        help:
            'Also co-mount this local directory so the remote run can reach it '
            'by the same relative path it has locally (repeatable). A wrapper — '
            'the nearest common ancestor of --dir and every --with — is mounted; '
            'only the named dirs are synced and the remote cwd becomes '
            'wrapper/<--dir>. e.g. --with ../dependency-project',
      );
  }

  @override
  String get name => 'run';

  @override
  String get description =>
      'Run a command remotely against a local directory: mount, run, sync back.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell run web-01 "make build"',
    'omnyshell run web-01 "pytest" --dir ./project --sync-interval 5',
    'omnyshell run web-01 "make" --with ../dependency-project',
    'omnyshell run web-01 "make" --unmount --clean-remote',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.length < 2) {
      throw _CliError('usage: omnyshell run <node> "<command>"');
    }
    final nodeId = args.rest.first;
    final command = args.rest.sublist(1).join(' ');
    final dir = (args['dir'] as String?) ?? '.';
    final withDirs = args['with'] as List<String>;

    // Without --with, behave exactly as before: mount --dir alone.
    if (withDirs.isEmpty) {
      await _execWithMount(
        args,
        nodeId: nodeId,
        command: command,
        localDir: dir,
      );
      return;
    }

    // Resolve --dir and every --with to normalized absolute paths, verifying
    // each exists, then mount their nearest common ancestor (the "wrapper") so
    // each keeps its real relative position and relative references between them
    // resolve identically on the node.
    final mainAbs = await _resolveLocalDir(dir);
    final withAbs = <String>[];
    for (final w in withDirs) {
      withAbs.add(await _resolveLocalDir(w));
    }
    final WorkspaceLayout layout;
    try {
      layout = computeWorkspaceLayout(mainAbs, withAbs);
    } on ArgumentError catch (e) {
      throw _CliError(e.message as String);
    }

    // Only the named dirs are synced out of the wrapper (whitelist); an empty
    // include set means --dir was itself the common ancestor (mount it whole).
    // On top of the whitelist, each member's own .omnyignore (or --ignore-file)
    // still applies, scoped to that member's subtree under the wrapper — so a
    // dependency's build artifacts are excluded just as they would be without
    // --with.
    final ignoreFileName = args['ignore-file'] as String?;
    final excludes = <String>[];
    for (final memberAbs in [mainAbs, ...withAbs]) {
      final patterns = await loadOmnyIgnore(
        memberAbs,
        fileName: ignoreFileName ?? omnyIgnoreFileName,
      );
      if (patterns.isEmpty) continue;
      final rel = p
          .relative(memberAbs, from: layout.wrapper)
          .replaceAll(r'\', '/');
      excludes.addAll(rel == '.' ? patterns : PathFilter.scope(rel, patterns));
    }
    final filter = (layout.include.isEmpty && excludes.isEmpty)
        ? null
        : PathFilter(include: layout.include, exclude: excludes);

    // Warn if --with hoisted the wrapper well above --dir (e.g. toward $HOME),
    // since the node still walks the wrapper tree to apply the filter.
    if (p.split(layout.cwdSubPath).length > 2) {
      stderr.writeln(
        'note: --with raised the mounted wrapper to "${layout.wrapper}" '
        '(remote cwd will be <mount>/${layout.cwdSubPath}).',
      );
    }

    await _execWithMount(
      args,
      nodeId: nodeId,
      command: command,
      localDir: layout.wrapper,
      filter: filter,
      remoteCwdSubPath: layout.cwdIsRoot ? null : layout.cwdSubPath,
      mountNameDefault: _localDirName(mainAbs),
    );
  }
}

/// Normalizes [localDir] to an absolute path, throwing a CLI error if it does
/// not exist — mirrors the check in [DriveManager.mountDirectory].
Future<String> _resolveLocalDir(String localDir) async {
  final dir = Directory(localDir);
  if (!await dir.exists()) {
    throw _CliError('local directory not found: $localDir');
  }
  return p.normalize(dir.absolute.path);
}

// --- nodes list --------------------------------------------------------------

class NodesCommand extends Command<void> {
  NodesCommand() {
    addSubcommand(NodesListCommand());
  }

  @override
  String get name => 'nodes';

  @override
  String get description => 'Discover nodes.';
}

class NodesListCommand extends Command<void> {
  NodesListCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'list';

  @override
  String get description => 'List nodes visible to you.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell nodes list']);

  @override
  Future<void> run() async {
    final client = await _connectClient(argResults!);
    try {
      final nodes = await client.listNodes();
      if (nodes.isEmpty) {
        stdout.writeln('No nodes.');
        return;
      }
      for (final n in nodes) {
        final status = n.online ? 'online' : 'offline';
        stdout.writeln(
          '${n.id.value.padRight(20)} '
          '${n.platform.os}/${n.platform.arch}  [$status]',
        );
      }
    } finally {
      await client.close();
    }
  }
}

// --- sessions (detachable) ---------------------------------------------------

class SessionsCommand extends Command<void> {
  SessionsCommand() {
    addSubcommand(SessionsListCommand());
    addSubcommand(SessionsPeekCommand());
    addSubcommand(SessionsResumeCommand());
    addSubcommand(SessionsDetachCommand());
    addSubcommand(SessionsKillCommand());
  }

  @override
  String get name => 'sessions';

  @override
  String get description =>
      'List, resume, detach or kill your sessions on a node.';
}

class SessionsListCommand extends Command<void> {
  SessionsListCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'list';

  @override
  String get description =>
      'List your sessions (active and detached) on a node.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell sessions list web-01']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError('usage: omnyshell sessions list <node>');
    }
    final nodeId = args.rest.first;
    final client = await _connectClient(args);
    try {
      final sessions = await client.listSessions(nodeId: nodeId);
      if (sessions.isEmpty) {
        stdout.writeln('No sessions on $nodeId.');
        return;
      }
      final now = DateTime.now();
      stdout.writeln(
        '${'ID'.padRight(10)} ${'STATUS'.padRight(11)} '
        '${'AGE'.padRight(8)} ${'EXPIRES'.padRight(8)} '
        '${'COMMAND'.padRight(20)} PATH',
      );
      for (final s in sessions) {
        // Attached rows have no detachedAt; show age since the session opened.
        final age = _compactDuration(
          now.difference(s.detachedAt ?? s.createdAt),
        );
        final expires = s.expiresAt == null
            ? 'never'
            : _compactDuration(s.expiresAt!.difference(now));
        // '-' means: at the prompt, or the node could not determine it.
        final command = _truncateEnd(s.currentCommand ?? '-', 20);
        final path = _truncateStart(s.currentCwd ?? '-', 40);
        stdout.writeln(
          '${s.shortId.padRight(10)} ${s.state.name.padRight(11)} '
          '${age.padRight(8)} ${expires.padRight(8)} '
          '${command.padRight(20)} $path',
        );
      }
    } finally {
      await client.close();
    }
  }
}

class SessionsPeekCommand extends Command<void> {
  SessionsPeekCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'peek';

  @override
  String get description =>
      "Show a session's current screen without attaching to it.";

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell sessions peek web-01 a1b2c3d4']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.length < 2) {
      throw _CliError('usage: omnyshell sessions peek <node> <session-id>');
    }
    final nodeId = args.rest[0];
    final sessionRef = args.rest[1];
    final client = await _connectClient(args);
    try {
      final result = await client.peekSession(
        nodeId: nodeId,
        sessionRef: sessionRef,
      );
      if (!result.ok) {
        stderr.writeln(result.message);
        exitCode = 1;
        return;
      }
      // One-shot dump of the captured screen — the same bytes a resume paints.
      // For a full-screen program (e.g. vim/top) the snapshot carries the
      // alternate-screen sequences; the trailing SGR reset stops colours from
      // bleeding into the local prompt afterwards.
      stdout.add(result.screen);
      stdout.write('\x1b[0m\n');
    } finally {
      await client.close();
    }
  }
}

class SessionsResumeCommand extends Command<void> {
  SessionsResumeCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'resume';

  @override
  String get description => 'Resume one of your detached sessions.';

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell sessions resume web-01 a1b2c3d4']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.length < 2) {
      throw _CliError('usage: omnyshell sessions resume <node> <session-id>');
    }
    final nodeId = args.rest[0];
    final sessionRef = args.rest[1];
    final client = await _connectClient(args);
    try {
      final nodes = await client.listNodes();
      final descriptor = nodes.firstWhere(
        (n) => n.id.value == nodeId,
        orElse: () => throw _CliError('node not found: $nodeId'),
      );
      final pty = stdout.hasTerminal
          ? PtySpec(
              term: Platform.environment['TERM'] ?? 'xterm-256color',
              cols: stdout.terminalColumns,
              rows: stdout.terminalLines,
            )
          : null;
      final RemoteSession session;
      try {
        session = await client.resumeSession(
          nodeId: nodeId,
          sessionId: sessionRef,
          pty: pty,
        );
      } on SessionRejectedException catch (e) {
        throw _CliError('cannot resume session: ${e.message}');
      }
      exitCode = await _runInteractiveSession(
        client: client,
        descriptor: descriptor,
        session: session,
        nodeId: nodeId,
        pty: pty,
        resumedInAltScreen: session.resumedInAltScreen,
      );
    } finally {
      await client.close();
    }
  }
}

class SessionsDetachCommand extends Command<void> {
  SessionsDetachCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'detach';

  @override
  String get description =>
      'Detach a running session from another window (keeps it alive).';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell sessions detach web-01',
    'omnyshell sessions detach web-01 a1b2c3d4 1h',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError(
        'usage: omnyshell sessions detach <node> [session-id] [timeout]',
      );
    }
    final nodeId = args.rest[0];
    // Positional [session-id] and [timeout] are both optional and order-tolerant:
    // a token parses as a timeout (e.g. 30m) or otherwise is treated as the id.
    String sessionRef = '';
    Duration? timeout;
    for (final tok in args.rest.skip(1)) {
      final asTimeout = _parseTimeoutArg(tok);
      if (asTimeout != null && timeout == null) {
        timeout = asTimeout;
      } else {
        sessionRef = tok;
      }
    }
    final client = await _connectClient(args);
    try {
      final res = await client.detachActiveSession(
        nodeId: nodeId,
        sessionRef: sessionRef,
        timeout: timeout,
      );
      if (!res.ok) {
        stdout.writeln(res.message);
        exitCode = 1;
        return;
      }
      stdout.writeln('Session detached successfully.');
      stdout.writeln('');
      stdout.writeln('Session ID: ${res.shortId}');
      stdout.writeln('');
      stdout.writeln('Resume later using:');
      stdout.writeln('');
      stdout.writeln('  omnyshell sessions resume $nodeId ${res.shortId}');
    } finally {
      await client.close();
    }
  }
}

class SessionsKillCommand extends Command<void> {
  SessionsKillCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'kill';

  @override
  String get description =>
      'Terminate one of your sessions (running or detached).';

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell sessions kill web-01 a1b2c3d4']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.length < 2) {
      throw _CliError('usage: omnyshell sessions kill <node> <session-id>');
    }
    final nodeId = args.rest[0];
    final sessionRef = args.rest[1];
    final client = await _connectClient(args);
    try {
      final result = await client.killSession(
        nodeId: nodeId,
        sessionRef: sessionRef,
      );
      stdout.writeln(result.message);
      if (!result.ok) exitCode = 1;
    } finally {
      await client.close();
    }
  }
}

/// Parses a timeout argument like `30m`, `2h`, `1d`, `45s`; `null` if it is not
/// a well-formed duration (so it can instead be treated as a session id).
Duration? _parseTimeoutArg(String raw) {
  final m = RegExp(r'^(\d+)([smhd])$').firstMatch(raw.trim().toLowerCase());
  if (m == null) return null;
  final n = int.parse(m.group(1)!);
  return switch (m.group(2)!) {
    's' => Duration(seconds: n),
    'm' => Duration(minutes: n),
    'h' => Duration(hours: n),
    'd' => Duration(days: n),
    _ => null,
  };
}

/// Formats a (possibly negative) [d] compactly, e.g. `45s`, `10m`, `2h`, `3d`.
String _compactDuration(Duration d) {
  if (d.isNegative) return '0s';
  if (d.inMinutes < 1) return '${d.inSeconds}s';
  if (d.inHours < 1) return '${d.inMinutes}m';
  if (d.inDays < 1) return '${d.inHours}h';
  return '${d.inDays}d';
}

/// Truncates [s] to [max] characters, marking elision with a trailing `…`.
String _truncateEnd(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max - 1)}…';

/// Truncates [s] to [max] characters keeping the *tail* (most informative for a
/// path), marking elision with a leading `…`.
String _truncateStart(String s, int max) =>
    s.length <= max ? s : '…${s.substring(s.length - (max - 1))}';

// --- tunnel ------------------------------------------------------------------

class TunnelCommand extends Command<void> {
  TunnelCommand() {
    addSubcommand(TunnelOpenCommand());
    addSubcommand(TunnelListCommand());
    addSubcommand(TunnelCloseCommand());
  }

  @override
  String get name => 'tunnel';

  @override
  String get description =>
      'Expose an internal TCP port through a public Hub port.';
}

class TunnelOpenCommand extends Command<void> {
  TunnelOpenCommand() {
    _addConnectionOptions(argParser);
    argParser
      ..addOption(
        'public-port',
        abbr: 'p',
        help: 'Request a specific public port (must be within the hub range).',
      )
      ..addFlag(
        'local',
        negatable: false,
        help:
            "Expose this machine's port instead of a node's. The command then "
            'stays running to serve forwarded connections.',
      )
      ..addFlag(
        'secure',
        abbr: 's',
        negatable: false,
        help:
            'Terminate TLS (HTTPS) on the public port. The hub must have a '
            'tunnel TLS certificate configured (--tunnel-tls-dir).',
      )
      ..addOption(
        'protocol',
        allowed: [for (final p in TunnelProtocol.values) p.wireName],
        defaultsTo: TunnelProtocol.tcp.wireName,
        allowedHelp: {
          'tcp': 'Relay bytes untouched.',
          'http':
              'Add forwarding headers to every request: X-Forwarded-For/'
              '-Proto/-Host/-Port/-Ssl, X-Real-IP, Forwarded, Via, '
              'X-Request-Id and X-OmnyShell-Tunnel-Id/-Node/-Owner. '
              'Combine with --secure for HTTPS.',
        },
        help: 'The application protocol the tunnel carries.',
      )
      ..addFlag(
        'cache',
        negatable: false,
        help:
            'HTTP only: keep an in-memory response cache on the Hub, '
            'respecting Cache-Control (RFC 9111). Any --cache-* option '
            'implies it.',
      )
      ..addFlag(
        'cache-private',
        negatable: false,
        help:
            'Also cache "Cache-Control: private" responses (shared by every '
            'consumer of the tunnel). Responses that set a cookie and '
            'requests with Authorization are still never cached.',
      )
      ..addOption(
        'cache-size',
        help:
            'Cache memory (e.g. 16MiB). Defaults to, and is limited by, the '
            "Hub's per-tunnel maximum (32MiB unless the Hub sets another).",
      )
      ..addOption(
        'cache-max-entry',
        help: 'Largest single response stored (default 8MiB).',
      )
      ..addOption(
        'cache-default-ttl',
        help:
            'Cache responses that state no lifetime (no max-age/Expires) for '
            'this long, e.g. 5m. Without it they are not cached.',
      )
      ..addOption(
        'http-response-header-timeout',
        help:
            'HTTP only: time for the target to send a response head once the '
            'request is sent; then 504 and the connection closes. '
            'Default 60s; 0 disables.',
      )
      ..addOption(
        'http-idle-timeout',
        help:
            'HTTP only: longest silence between response bytes once a '
            'response started; then the connection closes. Default 5m; '
            '0 disables.',
      )
      ..addOption(
        'http-client-timeout',
        help:
            'HTTP only: time for a consumer to finish sending a request head '
            '(idle keep-alive is not counted); then 408. Default 60s; '
            '0 disables.',
      )
      ..addOption(
        'http-max-duration',
        help:
            'HTTP only: cap on a whole request/response, e.g. 10m; then 504 '
            '(or a close once the response started). Off unless given.',
      );
  }

  @override
  String get name => 'open';

  @override
  String get description =>
      "Expose a node's (or --local) TCP port on a public Hub port.";

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell tunnel open web-01 5432',
    'omnyshell tunnel open web-01 5432 --public-port 20010',
    'omnyshell tunnel open web-01 8080 --secure --public-port 20010',
    'omnyshell tunnel open web-01 8080 --protocol http --secure',
    'omnyshell tunnel open web-01 8080 --protocol http --cache --cache-size 16MiB',
    'omnyshell tunnel open web-01 8080 --protocol http --http-response-header-timeout 30s',
    'omnyshell tunnel open --local 3000',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final local = args['local'] as bool;
    final rest = args.rest;
    final String nodeId;
    final String portStr;
    if (local) {
      if (rest.isEmpty) {
        throw _CliError('usage: omnyshell tunnel open --local <port>');
      }
      nodeId = '';
      portStr = rest.first;
    } else {
      if (rest.length < 2) {
        throw _CliError(
          'usage: omnyshell tunnel open <node> <port> [--public-port N]',
        );
      }
      nodeId = rest[0];
      portStr = rest[1];
    }
    final targetPort = int.tryParse(portStr);
    if (targetPort == null || targetPort < 1 || targetPort > 65535) {
      throw _CliError('invalid target port "$portStr" (1-65535)');
    }
    int? publicPort;
    final pp = args['public-port'] as String?;
    if (pp != null && pp.isNotEmpty) {
      publicPort = int.tryParse(pp);
      if (publicPort == null) throw _CliError('invalid --public-port "$pp"');
    }

    final secure = args['secure'] as bool;
    final protocol = TunnelProtocol.parse(args['protocol'] as String)!;
    final TunnelHttpOptions http;
    try {
      http = parseTunnelHttpOptions(
        protocol: protocol,
        cache: args['cache'] as bool,
        cachePrivate: args['cache-private'] as bool,
        cacheSize: args['cache-size'] as String?,
        cacheMaxEntry: args['cache-max-entry'] as String?,
        cacheDefaultTtl: args['cache-default-ttl'] as String?,
        responseHeaderTimeout: args['http-response-header-timeout'] as String?,
        idleTimeout: args['http-idle-timeout'] as String?,
        clientTimeout: args['http-client-timeout'] as String?,
        maxDuration: args['http-max-duration'] as String?,
      );
    } on FormatException catch (e) {
      throw _CliError(e.message);
    }

    final client = await _connectClient(args);
    try {
      final t = await client.openTunnel(
        nodeId: nodeId,
        targetPort: targetPort,
        publicPort: publicPort,
        local: local,
        secure: secure,
        protocol: protocol,
        cache: http.cache,
        timeouts: http.timeouts,
      );
      final target = local
          ? 'localhost:${t.targetPort}'
          : '$nodeId:$targetPort';
      stdout.writeln(
        'Tunnel ${t.shortId} open: '
        '${t.publicAddress(client.config.hubUri.host)} -> $target',
      );
      if (protocol != t.protocol) {
        stderr.writeln(
          'tunnel: warning: the Hub does not support --protocol '
          '${protocol.wireName}; opened as ${t.protocol.wireName}',
        );
      }
      for (final line in describeTunnelHttp(t, requestedCache: http.cache)) {
        (line.startsWith('warning:') ? stderr : stdout).writeln(
          line.startsWith('warning:') ? 'tunnel: $line' : line,
        );
      }
      if (local) {
        stdout.writeln('Serving this machine. Press Ctrl-C to stop.');
        final done = Completer<void>();
        late StreamSubscription<ProcessSignal> sub;
        sub = ProcessSignal.sigint.watch().listen((_) async {
          stdout.writeln('\nClosing tunnel...');
          await sub.cancel();
          if (!done.isCompleted) done.complete();
        });
        await done.future;
        await client.closeTunnel(t.tunnelId);
      } else {
        stdout.writeln('Close with: omnyshell tunnel close ${t.shortId}');
      }
    } on TunnelRejectedException catch (e) {
      stderr.writeln('tunnel: ${e.message}');
      exitCode = 1;
    } finally {
      await client.close();
    }
  }
}

class TunnelListCommand extends Command<void> {
  TunnelListCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'list';

  @override
  List<String> get aliases => const ['ls'];

  @override
  String get description => 'List your active tunnels.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell tunnel list']);

  @override
  Future<void> run() async {
    final client = await _connectClient(argResults!);
    try {
      final tunnels = await client.listTunnels();
      if (tunnels.isEmpty) {
        stdout.writeln('No tunnels.');
        return;
      }
      stdout.writeln(
        '${'ID'.padRight(10)} ${'PUBLIC'.padRight(24)} '
        '${'NODE'.padRight(16)} TARGET',
      );
      for (final t in tunnels) {
        final host = t.publicHost.isEmpty
            ? client.config.hubUri.host
            : t.publicHost;
        final scheme = t.scheme == null ? '' : '${t.scheme}://';
        final cache = describeTunnelCache(t);
        stdout.writeln(
          '${t.shortId.padRight(10)} '
          '${'$scheme$host:${t.publicPort}'.padRight(24)} '
          '${t.nodeId.padRight(16)} ${t.targetHost}:${t.targetPort}'
          '${cache == null ? '' : '  $cache'}',
        );
      }
    } finally {
      await client.close();
    }
  }
}

class TunnelCloseCommand extends Command<void> {
  TunnelCloseCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'close';

  @override
  String get description => 'Close a tunnel by id or unambiguous prefix.';

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell tunnel close a1b2c3d4']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError('usage: omnyshell tunnel close <id>');
    }
    final client = await _connectClient(args);
    try {
      final result = await client.closeTunnel(args.rest.first);
      if (result.ok) {
        stdout.writeln('Tunnel closed.');
      } else {
        stderr.writeln('tunnel: ${result.message}');
        exitCode = 1;
      }
    } finally {
      await client.close();
    }
  }
}

// --- whoami ------------------------------------------------------------------

class WhoamiCommand extends Command<void> {
  WhoamiCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'whoami';

  @override
  String get description => 'Show the authenticated principal.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell whoami']);

  @override
  Future<void> run() async {
    final client = await _connectClient(argResults!);
    try {
      final p = client.principal;
      if (p == null) {
        stdout.writeln('Not authenticated.');
        return;
      }
      stdout.writeln('${p.displayName} (${p.id.value})');
      stdout.writeln('Roles: ${(p.roles.toList()..sort()).join(', ')}');
    } finally {
      await client.close();
    }
  }
}

// --- ai ----------------------------------------------------------------------

/// `omnyshell ai` — configure the AI agent (`~/.omnyshell/ai.yaml`).
class AiCliCommand extends Command<void> {
  AiCliCommand() {
    addSubcommand(AiConfigCommand());
    addSubcommand(AiShowCommand());
    addSubcommand(AiTestCommand());
  }

  @override
  String get name => 'ai';

  @override
  String get description => 'Configure the AI agent (~/.omnyshell/ai.yaml).';
}

/// `omnyshell ai config` — write AI settings to `~/.omnyshell/ai.yaml`.
class AiConfigCommand extends Command<void> {
  AiConfigCommand() {
    argParser
      ..addOption(
        'provider',
        allowed: ['anthropic', 'openai', 'gemini'],
        help: 'AI provider.',
      )
      ..addOption(
        'model',
        help:
            'Shared model id used by both phases (e.g. claude-opus-4-8). '
            'Pass "default" to clear it back to the per-provider default.',
      )
      ..addOption(
        'planner-model',
        help:
            'Stronger model for planning/investigation (falls back to model). '
            'Pass "default" to clear.',
      )
      ..addOption(
        'executor-model',
        help:
            'Cheaper model for running commands (falls back to model). '
            'Pass "default" to clear.',
      )
      ..addOption(
        'explainer-model',
        help:
            'Model for explaining a command on demand (falls back to model). '
            'Pass "default" to clear.',
      )
      ..addOption(
        'key',
        help:
            'API key. Use "-" to read it from a hidden prompt instead of '
            'the command line.',
      )
      ..addOption(
        'mode',
        allowed: ['standard', 'plan', 'auto'],
        help: 'Default agent mode.',
      )
      ..addOption(
        'language',
        help:
            'Reply language (free-form, e.g. portuguese, es). "off" clears it.',
      )
      ..addOption(
        'base-url',
        help: 'Override the provider API base URL. Pass "default" to clear it.',
      )
      ..addOption('max-steps', help: 'Agent loop bound (positive integer).')
      ..addOption(
        'path',
        help: 'Config file path (default ~/.omnyshell/ai.yaml).',
      );
  }

  @override
  String get name => 'config';

  @override
  String get description => 'Set AI provider, model, key, mode and more.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell ai config --provider anthropic --model claude-opus-4-8 --key sk-...',
    'omnyshell ai config --planner-model claude-opus-4-8 --executor-model claude-haiku-4-5',
    'omnyshell ai config --model default   # clear the override, use the default',
    'omnyshell ai config --language portuguese',
    'omnyshell ai config --key -            # prompt for the key (not in history)',
    'omnyshell ai config --mode auto',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;

    final providerArg = args['provider'] as String?;
    final modeArg = args['mode'] as String?;
    final maxStepsArg = args['max-steps'] as String?;

    final provider = providerArg == null
        ? null
        : AiProviderKind.tryParse(providerArg);
    if (providerArg != null && provider == null) {
      throw _CliError('invalid --provider: $providerArg');
    }
    final mode = modeArg == null ? null : AgentMode.tryParse(modeArg);
    if (modeArg != null && mode == null) {
      throw _CliError('invalid --mode: $modeArg');
    }
    int? maxSteps;
    if (maxStepsArg != null) {
      maxSteps = int.tryParse(maxStepsArg.trim());
      if (maxSteps == null || maxSteps <= 0) {
        throw _CliError(
          'invalid --max-steps: $maxStepsArg (expected a '
          'positive integer)',
        );
      }
    }

    var key = args['key'] as String?;
    if (key == '-') {
      key = _readSecret('API key: ');
      if (key.isEmpty) throw _CliError('no key entered');
    }

    // Clearable options: null = not provided; '' = clear back to the default
    // ("off"/"none"/"default"/empty); else the value. Passing '' to the
    // writer removes the key from ai.yaml so resolution uses the default.
    String? clearable(String name) {
      final raw = (args[name] as String?)?.trim();
      if (raw == null) return null;
      final v = raw.toLowerCase();
      return (raw.isEmpty || v == 'off' || v == 'none' || v == 'default')
          ? ''
          : raw;
    }

    final model = clearable('model');
    final plannerModel = clearable('planner-model');
    final executorModel = clearable('executor-model');
    final explainerModel = clearable('explainer-model');
    final baseUrl = clearable('base-url');
    final language = clearable('language');

    bool blank(String? s) => s == null || s.isEmpty;

    if (provider == null &&
        model == null &&
        plannerModel == null &&
        executorModel == null &&
        explainerModel == null &&
        blank(key) &&
        mode == null &&
        language == null &&
        baseUrl == null &&
        maxSteps == null) {
      throw _CliError(
        'nothing to set — pass at least one of --provider/--model/'
        '--planner-model/--executor-model/--explainer-model/--key/--mode/'
        '--language/--base-url/--max-steps. Pass "default" to a model/'
        '--base-url/--language option to clear it. See: omnyshell ai config '
        '--help',
      );
    }

    final path = args['path'] as String?;
    AiConfigIo.write(
      provider: provider,
      model: model,
      plannerModel: plannerModel,
      executorModel: executorModel,
      explainerModel: explainerModel,
      apiKey: blank(key) ? null : key,
      mode: mode,
      language: language,
      baseUrl: baseUrl,
      maxSteps: maxSteps,
      path: path,
    );

    // Reports a set/cleared value; null = not touched.
    void report(String label, String? value) {
      if (value == null) return;
      stdout.writeln(
        '  $label: ${value.isEmpty ? '(cleared — uses default)' : value}',
      );
    }

    final dest = path ?? AiConfigIo.defaultPath();
    stdout.writeln('Wrote $dest');
    if (provider != null) stdout.writeln('  provider: ${provider.wireName}');
    report('model', model);
    report('plannerModel', plannerModel);
    report('executorModel', executorModel);
    report('explainerModel', explainerModel);
    if (!blank(key)) stdout.writeln('  key: ${_maskKey(key!)}');
    if (mode != null) stdout.writeln('  mode: ${mode.wireName}');
    report('language', language);
    report('baseUrl', baseUrl);
    if (maxSteps != null) stdout.writeln('  maxSteps: $maxSteps');
  }
}

/// `omnyshell ai show` — print the resolved AI configuration (key masked).
class AiShowCommand extends Command<void> {
  AiShowCommand() {
    argParser.addOption(
      'path',
      help: 'Config file path (default ~/.omnyshell/ai.yaml).',
    );
  }

  @override
  String get name => 'show';

  @override
  String get description => 'Show the resolved AI configuration.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell ai show']);

  @override
  Future<void> run() async {
    final d = AiConfigIo.describe(path: argResults!['path'] as String?);

    stdout.writeln(
      'Config file: ${d.path}'
      '${d.fileExists ? '' : ' (does not exist)'}',
    );
    stdout.writeln(
      'provider: ${d.provider?.wireName ?? '(unset)'}'
      '${d.providerFromEnv ? '  [from OMNYSHELL_AI_PROVIDER]' : ''}',
    );
    final modelSource = d.modelFromEnv
        ? '  [from OMNYSHELL_AI_MODEL]'
        : (d.modelFromDefault ? '  [default]' : '');
    stdout.writeln('model:    ${d.model ?? '(default)'}$modelSource');
    stdout.writeln(
      '  planner:  ${d.plannerModel ?? '(uses model)'}'
      '${d.plannerFromDefault ? '  [default]' : ''}',
    );
    stdout.writeln('  executor: ${d.executorModel ?? '(uses model)'}');
    stdout.writeln('  explainer: ${d.explainerModel ?? '(uses model)'}');
    stdout.writeln('mode:     ${d.mode.wireName}');
    stdout.writeln('language: ${d.language ?? '(model default)'}');
    stdout.writeln('baseUrl:  ${d.baseUrl ?? '(provider default)'}');
    stdout.writeln('maxSteps: ${d.maxSteps}');
    if (d.keySet) {
      final src = d.keyFromEnv ? d.keyEnvVar : 'ai.yaml';
      stdout.writeln('key:      set (from $src)');
    } else {
      stdout.writeln(
        'key:      not set'
        '${d.keyEnvVar == null ? '' : ' (set ${d.keyEnvVar} or run: '
                  'omnyshell ai config --key -)'}',
      );
    }
  }
}

/// `omnyshell ai test` — validate the configured key and models with a live
/// request to the provider, one per distinct model (planner + executor).
class AiTestCommand extends Command<void> {
  AiTestCommand() {
    argParser.addOption(
      'path',
      help: 'Config file path (default ~/.omnyshell/ai.yaml).',
    );
  }

  @override
  String get name => 'test';

  @override
  String get description =>
      'Validate the API key and models with a live provider request.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell ai test']);

  @override
  Future<void> run() async {
    final cfg = AiConfigIo.load(path: argResults!['path'] as String?);
    if (cfg == null) {
      throw _CliError(
        'AI is not configured. Set a key (ANTHROPIC_API_KEY / OPENAI_API_KEY / '
        'GEMINI_API_KEY) or run: omnyshell ai config --help',
      );
    }

    // Distinct models actually used by the agent (planner + executor), in
    // planner-first order.
    final models = <String>{
      cfg.modelFor(AgentPhase.planning),
      cfg.modelFor(AgentPhase.executing),
    }.toList();

    stdout.writeln(
      'Validating ${cfg.provider.wireName} with ${models.length} model(s)…',
    );

    final provider = providerFor(cfg, http.Client());
    try {
      final results = await validateModels(provider, models);
      var anyFail = false;
      for (final r in results) {
        if (r.ok) {
          final ms = r.latencyMs == null ? '' : '  (${r.latencyMs} ms)';
          stdout.writeln('  ✓ ${r.model}$ms');
        } else {
          anyFail = true;
          stdout.writeln('  ✗ ${r.model}: ${r.error}');
        }
      }
      if (anyFail) {
        throw _CliError('validation failed for one or more models.');
      }
      stdout.writeln('OK — key and model(s) valid.');
    } finally {
      provider.close();
    }
  }
}

/// Masks an API key for display, revealing only the last 4 characters.
String _maskKey(String key) =>
    key.length <= 4 ? '••••' : '••••${key.substring(key.length - 4)}';

/// Reads a line of input with terminal echo disabled (when attached), so the
/// value never appears on screen or in shell history.
String _readSecret(String prompt) {
  stdout.write(prompt);
  final hasTerminal = stdin.hasTerminal;
  final prevEcho = hasTerminal ? stdin.echoMode : true;
  if (hasTerminal) stdin.echoMode = false;
  final line = stdin.readLineSync() ?? '';
  if (hasTerminal) {
    stdin.echoMode = prevEcho;
    stdout.writeln();
  }
  return line.trim();
}

// --- drive -------------------------------------------------------------------

class DriveCommand extends Command<void> {
  DriveCommand() {
    addSubcommand(DriveMountCommand());
    addSubcommand(DriveListCommand());
    addSubcommand(DriveStatusCommand());
    addSubcommand(DriveSyncCommand());
    addSubcommand(DriveDiffCommand());
    addSubcommand(DriveConflictsCommand());
    addSubcommand(DriveWatchCommand());
    addSubcommand(DriveResolveCommand());
    addSubcommand(DriveUnmountCommand());
    addSubcommand(DriveRemountCommand());
    addSubcommand(DriveCredentialCommand());
  }

  @override
  String get name => 'drive';

  @override
  String get description =>
      'Mount local directories or git repos onto remote node paths (OmnyDrive).';
}

/// Splits a `<node>:<remote-path>` target into its node id and path.
({String nodeId, String remotePath}) _parseTarget(String raw) {
  final i = raw.indexOf(':');
  if (i <= 0 || i == raw.length - 1) {
    throw _CliError('target must be "<node>:<remote-path>" (got "$raw")');
  }
  return (nodeId: raw.substring(0, i), remotePath: raw.substring(i + 1));
}

String _mountLine(MountRecord r) {
  final st = r.syncState;
  final src = r.isGit ? (r.gitUrl ?? 'git') : (r.localPath ?? '?');
  final branch = r.isGit ? '@${r.currentBranch ?? r.gitBranch ?? '?'}' : '';
  final mode = r.readWrite ? 'rw' : 'ro';
  return '${r.id.padRight(22)} ${st.status.wireValue.padRight(10)} '
      '$mode  $src$branch -> ${r.nodeId}:${r.remotePath}';
}

class DriveMountCommand extends Command<void> {
  DriveMountCommand() {
    _addConnectionOptions(argParser);
    argParser
      ..addFlag(
        'rw',
        negatable: false,
        help: 'Writable node mirror (syncs back)',
      )
      ..addFlag(
        'initial-sync',
        defaultsTo: true,
        help: 'Populate the node path on mount',
      )
      ..addOption('name', help: 'Mount name (defaults to the source name)')
      ..addOption(
        'git',
        help: 'Mount a git repository URL instead of a local dir',
      )
      ..addOption('branch', help: 'Git branch to clone (git mounts)')
      ..addOption('depth', help: 'Git shallow clone depth (git mounts)')
      ..addMultiOption(
        'include',
        help:
            'Only sync sub-paths matching this glob (repeatable; whitelist). '
            'Dir mounts only; e.g. --include "src/**".',
      )
      ..addMultiOption(
        'exclude',
        help:
            'Exclude sub-paths matching this glob (repeatable; wins over '
            '--include). Dir mounts only; e.g. --exclude "**/*.tmp".',
      )
      ..addOption(
        'ignore-file',
        help:
            'Name of the default-ignore file consulted (only when neither '
            '--include nor --exclude is given) for the dir\'s default exclude '
            'set. Dir mounts only; defaults to "$omnyIgnoreFileName".',
      );
  }

  @override
  String get name => 'mount';

  @override
  String get description =>
      'Mount a local directory (or --git URL) onto <node>:<remote-path>.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell drive mount ./src web-01:/srv/app --rw',
    'omnyshell drive mount ./src web-01:/srv/app --include "src/**" --exclude "**/*.tmp"',
    'omnyshell drive mount --git https://github.com/me/repo.git web-01:/srv/repo',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    final rest = args.rest;
    final gitUrl = args['git'] as String?;
    final include = args['include'] as List<String>;
    final exclude = args['exclude'] as List<String>;
    final ignoreFile = args['ignore-file'] as String?;
    final isGit = gitUrl != null && gitUrl.isNotEmpty;
    if (isGit && (include.isNotEmpty || exclude.isNotEmpty)) {
      throw _CliError(
        '--include/--exclude only apply to directory mounts, not --git.',
      );
    }
    if (isGit && ignoreFile != null) {
      throw _CliError(
        '--ignore-file only applies to directory mounts, not --git.',
      );
    }
    final explicitFilter = (include.isEmpty && exclude.isEmpty)
        ? null
        : PathFilter(include: include, exclude: exclude);
    final client = await _connectClient(args);
    final bar = SyncProgressBar();
    try {
      final mgr = await DriveManager.open(client);
      final MountRecord rec;
      if (isGit) {
        if (rest.isEmpty) {
          throw _CliError(
            'usage: omnyshell drive mount --git <url> <node>:<remote-path>',
          );
        }
        final t = _parseTarget(rest.first);
        rec = await mgr.mountGit(
          url: gitUrl,
          nodeId: t.nodeId,
          remotePath: t.remotePath,
          name: args['name'] as String?,
          branch: args['branch'] as String?,
          depth: int.tryParse((args['depth'] as String?) ?? ''),
          readWrite: args['rw'] as bool,
          onProgress: bar.update,
        );
      } else {
        if (rest.length < 2) {
          throw _CliError(
            'usage: omnyshell drive mount <local-dir> <node>:<remote-path>',
          );
        }
        final t = _parseTarget(rest[1]);
        // No explicit --include/--exclude: fall back to the directory's
        // .omnyignore (or --ignore-file) as the default exclude set.
        final filter = await resolveDirMountFilter(
          localDir: rest.first,
          explicit: explicitFilter,
          ignoreFileName: ignoreFile,
        );
        rec = await mgr.mountDirectory(
          localDir: rest.first,
          nodeId: t.nodeId,
          remotePath: t.remotePath,
          name: args['name'] as String?,
          readWrite: args['rw'] as bool,
          initialSync: args['initial-sync'] as bool,
          filter: filter,
          onProgress: bar.update,
        );
      }
      bar.finish();
      stdout.writeln('Mounted ${rec.id}');
      stdout.writeln('  ${_mountLine(rec)}');
    } on DriveException catch (e) {
      throw _CliError(e.message);
    } finally {
      await client.close();
    }
  }
}

class DriveListCommand extends Command<void> {
  @override
  String get name => 'ls';

  @override
  List<String> get aliases => const ['list'];

  @override
  String get description => 'List active mounts and their sync state.';

  @override
  String? get usageFooter => _usageExamples(['omnyshell drive ls']);

  @override
  Future<void> run() async {
    final store = await MountStore.load();
    final mounts = store.mounts.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (mounts.isEmpty) {
      stdout.writeln('No mounts.');
      return;
    }
    for (final r in mounts) {
      stdout.writeln(_mountLine(r));
    }
  }
}

class DriveStatusCommand extends Command<void> {
  @override
  String get name => 'status';

  @override
  String get description => 'Show detailed sync state for a mount.';

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell drive status a1b2c3d4']);

  @override
  Future<void> run() async {
    final rest = argResults!.rest;
    if (rest.isEmpty) {
      throw _CliError('usage: omnyshell drive status <mount-id>');
    }
    final store = await MountStore.load();
    final r = store.mounts[rest.first];
    if (r == null) throw _CliError('no such mount: ${rest.first}');
    final st = r.syncState;
    stdout
      ..writeln('Mount:    ${r.id}')
      ..writeln(
        'Kind:     ${r.kind} (${r.readWrite ? 'read-write' : 'read-only'})',
      )
      ..writeln('Source:   ${r.isGit ? r.gitUrl : r.localPath}');
    if (r.isGit) {
      stdout.writeln('Branch:   ${r.currentBranch ?? r.gitBranch ?? '?'}');
    }
    stdout
      ..writeln('Target:   ${r.nodeId}:${r.remotePath}')
      ..writeln('Status:   ${st.status.wireValue}')
      ..writeln('Baseline: ${st.baselineRef}')
      ..writeln('Synced:   ${st.lastSyncedAt?.toIso8601String() ?? 'never'}');
    if (st.lastError != null) stdout.writeln('Error:    ${st.lastError}');
  }
}

class DriveSyncCommand extends Command<void> {
  DriveSyncCommand() {
    _addConnectionOptions(argParser);
    argParser
      ..addFlag('push', negatable: false, help: 'Force push (local -> node)')
      ..addFlag('pull', negatable: false, help: 'Force pull (node -> local)')
      ..addFlag(
        'verbose',
        abbr: 'v',
        negatable: false,
        help: 'List every transferred / copied / removed path.',
      );
  }

  @override
  String get name => 'sync';

  @override
  String get description => 'Synchronize a mount once (push/pull/auto).';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell drive sync a1b2c3d4',
    'omnyshell drive sync a1b2c3d4 --push',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError('usage: omnyshell drive sync <mount-id>');
    }
    final push = args['push'] as bool;
    final pull = args['pull'] as bool;
    if (push && pull) throw _CliError('choose only one of --push / --pull');
    final direction = push
        ? SyncDirection.push
        : pull
        ? SyncDirection.pull
        : null;
    final client = await _connectClient(args);
    final bar = SyncProgressBar();
    try {
      final mgr = await DriveManager.open(client);
      final o = await mgr.sync(
        args.rest.first,
        direction: direction,
        onProgress: bar.update,
      );
      bar.finish();
      stdout.writeln(formatSyncReport(o, verbose: args['verbose'] as bool));
      if (o.isConflict) exitCode = 1;
    } on DriveException catch (e) {
      throw _CliError(e.message);
    } finally {
      await client.close();
    }
  }
}

class DriveWatchCommand extends Command<void> {
  DriveWatchCommand() {
    _addConnectionOptions(argParser);
    argParser
      ..addOption('interval', defaultsTo: '15', help: 'Poll interval (seconds)')
      ..addOption('debounce', defaultsTo: '500', help: 'FS debounce (ms)');
  }

  @override
  String get name => 'watch';

  @override
  String get description => 'Live auto-sync a mount until interrupted.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell drive watch a1b2c3d4',
    'omnyshell drive watch a1b2c3d4 --interval 30',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError('usage: omnyshell drive watch <mount-id>');
    }
    final client = await _connectClient(args);
    final mgr = await DriveManager.open(client);
    final bar = SyncProgressBar();
    ProcessSignal.sigint.watch().listen((_) async {
      stdout.writeln('\nStopped watching.');
      await client.close();
      exit(0);
    });
    try {
      await mgr.watch(
        args.rest.first,
        interval: Duration(seconds: int.parse(args['interval'] as String)),
        debounce: Duration(milliseconds: int.parse(args['debounce'] as String)),
        // Close off any live progress bar before printing a per-sync summary.
        log: (m) {
          bar.finish();
          stdout.writeln(m);
        },
        onProgress: bar.update,
      );
    } on DriveException catch (e) {
      await client.close();
      throw _CliError(e.message);
    }
  }
}

class DriveResolveCommand extends Command<void> {
  DriveResolveCommand() {
    _addConnectionOptions(argParser);
    argParser
      ..addFlag(
        'accept-local',
        negatable: false,
        help: 'Overwrite node with local',
      )
      ..addFlag(
        'accept-origin',
        negatable: false,
        help: 'Overwrite local with node',
      )
      ..addFlag('reclone', negatable: false, help: 'Re-fetch the node copy');
  }

  @override
  String get name => 'resolve';

  @override
  String get description => 'Resolve a conflicted mount.';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell drive resolve a1b2c3d4 --accept-local',
    'omnyshell drive resolve a1b2c3d4 --accept-origin',
    'omnyshell drive resolve a1b2c3d4 path/to/file --accept-local',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError(
        'usage: omnyshell drive resolve <mount-id> [<file-path>] [--accept-*]',
      );
    }
    final mountId = args.rest.first;
    final filePath = args.rest.length > 1 ? args.rest[1] : null;
    final reclone = args['reclone'] as bool;
    final strategy = (args['accept-origin'] as bool)
        ? 'accept-origin'
        : reclone
        ? 'reclone'
        : 'accept-local';
    final client = await _connectClient(args);
    final bar = SyncProgressBar();
    try {
      final mgr = await DriveManager.open(client);
      if (filePath != null) {
        if (reclone) {
          throw _CliError('--reclone cannot be combined with a file path');
        }
        final o = await mgr.resolveFile(
          mountId,
          filePath,
          strategy: strategy,
          onProgress: bar.update,
        );
        bar.finish();
        stdout.writeln('Resolved ${o.path} ($strategy).');
        stdout.writeln(
          o.converged
              ? 'Mount is now in sync.'
              : 'Mount still has other diverging paths — resolve them or run '
                    '"omnyshell drive resolve $mountId --accept-*" to finish.',
        );
        return;
      }
      final o = await mgr.resolve(
        mountId,
        strategy: strategy,
        onProgress: bar.update,
      );
      bar.finish();
      if (o.isConflict) {
        stdout.writeln('Still conflicted: ${o.conflict!.message}');
        exitCode = 1;
      } else {
        stdout.writeln('Resolved ($strategy).');
        final report = formatSyncReport(o);
        if (report != 'Already up to date.') stdout.writeln(report);
      }
    } on DriveException catch (e) {
      throw _CliError(e.message);
    } finally {
      await client.close();
    }
  }
}

class DriveDiffCommand extends Command<void> {
  DriveDiffCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'diff';

  @override
  String get description => 'Show how a file differs between local and node.';

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell drive diff a1b2c3d4 path/to/file']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.length < 2) {
      throw _CliError('usage: omnyshell drive diff <mount-id> <file-path>');
    }
    final client = await _connectClient(args);
    try {
      final mgr = await DriveManager.open(client);
      final d = await mgr.diffFile(args.rest.first, args.rest[1]);
      stdout.write(formatFileDiff(d));
    } on DriveException catch (e) {
      throw _CliError(e.message);
    } finally {
      await client.close();
    }
  }
}

class DriveConflictsCommand extends Command<void> {
  DriveConflictsCommand() {
    _addConnectionOptions(argParser);
    argParser.addFlag(
      'diff',
      negatable: false,
      help: 'Also show the diff of each conflicting file.',
    );
  }

  @override
  String get name => 'conflicts';

  @override
  String get description =>
      'List files that differ between local and node (no sync).';

  @override
  String? get usageFooter => _usageExamples([
    'omnyshell drive conflicts a1b2c3d4',
    'omnyshell drive conflicts a1b2c3d4 --diff',
  ]);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError('usage: omnyshell drive conflicts <mount-id> [--diff]');
    }
    final mountId = args.rest.first;
    final client = await _connectClient(args);
    try {
      final mgr = await DriveManager.open(client);
      final c = await mgr.conflicts(
        mountId,
        includeDiffs: args['diff'] as bool,
      );
      stdout.writeln(formatDriveChanges(c, mountId: mountId));
      // Exit non-zero when there are true conflicts, so scripts can gate on it.
      if (c.hasConflicts) exitCode = 1;
    } on DriveException catch (e) {
      throw _CliError(e.message);
    } finally {
      await client.close();
    }
  }
}

class DriveUnmountCommand extends Command<void> {
  DriveUnmountCommand() {
    _addConnectionOptions(argParser);
    argParser
      ..addFlag('sync-first', negatable: false, help: 'Run a final sync first')
      ..addFlag(
        'keep-remote',
        defaultsTo: true,
        help: 'Leave the node files in place (else delete them)',
      );
  }

  @override
  String get name => 'unmount';

  @override
  String get description => 'Tear down a mount.';

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell drive unmount a1b2c3d4']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError('usage: omnyshell drive unmount <mount-id>');
    }
    final id = args.rest.first;
    final syncFirst = args['sync-first'] as bool;
    final keepRemote = args['keep-remote'] as bool;

    // Only a final sync or remote cleanup needs the node; otherwise just drop
    // the local record.
    if (!syncFirst && keepRemote) {
      final store = await MountStore.load();
      if (store.mounts.remove(id) == null) {
        throw _CliError('no such mount: $id');
      }
      await store.save();
      stdout.writeln('Unmounted $id.');
      return;
    }
    final client = await _connectClient(args);
    try {
      final mgr = await DriveManager.open(client);
      await mgr.unmount(id, syncFirst: syncFirst, keepRemote: keepRemote);
      stdout.writeln('Unmounted $id.');
    } on DriveException catch (e) {
      throw _CliError(e.message);
    } finally {
      await client.close();
    }
  }
}

class DriveRemountCommand extends Command<void> {
  DriveRemountCommand() {
    _addConnectionOptions(argParser);
  }

  @override
  String get name => 'remount';

  @override
  String get description => 'Re-establish a mount after a node restart.';

  @override
  String? get usageFooter =>
      _usageExamples(['omnyshell drive remount a1b2c3d4']);

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.isEmpty) {
      throw _CliError('usage: omnyshell drive remount <mount-id>');
    }
    final client = await _connectClient(args);
    final bar = SyncProgressBar();
    try {
      final mgr = await DriveManager.open(client);
      final rec = await mgr.remount(args.rest.first, onProgress: bar.update);
      bar.finish();
      stdout.writeln('Remounted ${rec.id}.');
    } on DriveException catch (e) {
      throw _CliError(e.message);
    } finally {
      await client.close();
    }
  }
}

Future<ClientRuntime> _connectClient(ArgResults args) async {
  final connection = await _resolveConnection(args);
  final client = ClientRuntime(
    ClientConfig(
      hubUri: connection.hubUri,
      credentials: connection.credentials,
      connectionFactory: ioConnectionFactory(
        securityContext: connection.security,
        onBadCertificate: connection.onBadCertificate,
      ),
    ),
  );
  await client.connect();
  return client;
}
