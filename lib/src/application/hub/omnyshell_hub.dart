import 'dart:io';
import 'dart:typed_data';

import 'package:omnyhub/omnyhub.dart' as omnyhub;
import 'package:tcp_tunnel/tcp_tunnel.dart' show PortRange;

import '../../domain/auth/authenticator.dart';
import '../../domain/auth/authorizer.dart';
import '../../domain/entities/platform_info_io.dart';
import '../../domain/value_objects/omny_uid.dart';
import '../../infrastructure/identity/machine_id.dart';
import '../../infrastructure/identity/spki.dart';
import '../../infrastructure/identity/uid_computer.dart';
import '../../infrastructure/identity/uid_store.dart';
import '../../infrastructure/tls/pem_tls_source.dart';
import '../../shared/utils/clock.dart';
import '../ai/ai_config.dart';
import 'audit_log.dart';
import 'http_proxy_service.dart';
import 'hub_broker.dart';
import 'node_registry.dart';
import 'omnyshell_hub_service.dart';
import 'session_router.dart';

/// Configuration for an [OmnyShellHub].
class HubConfig {
  /// The bind address (a [String] host or an [InternetAddress]).
  final Object host;

  /// The TCP port to listen on (`0` binds an ephemeral port).
  final int port;

  /// The TLS security context (server certificate + key) for the main `wss`
  /// listener. Exactly one of [securityContext] or [tlsDirectory] must be set;
  /// when [tlsDirectory] drives the listener this is `null`.
  final SecurityContext? securityContext;

  /// A directory holding `fullchain.pem` + `privkey.pem` (LetsEncrypt layout)
  /// for the main `wss` listener. When set, the Hub loads the certificate at
  /// [start] and re-checks the files every [tlsReloadInterval]; on renewal it
  /// re-binds the listener with the fresh context so the new certificate is
  /// served without a restart (briefly running both listeners on the same port
  /// while existing connections drain). Mutually exclusive with
  /// [securityContext].
  final String? tlsDirectory;

  /// How often the Hub re-checks [tlsDirectory] for a renewed certificate. Kept
  /// below a day so a renewal is always picked up within 24h.
  final Duration tlsReloadInterval;

  /// The leaf TLS certificate (PEM or DER bytes) used to derive this hub's
  /// deterministic UID from its public key (SPKI). When omitted the hub runs
  /// without a computed UID.
  final Uint8List? identityCertificate;

  /// Authenticates node and client credentials.
  final Authenticator authenticator;

  /// Authorizes session opens. Defaults to a fail-closed
  /// [RoleBasedAuthorizer].
  final Authorizer authorizer;

  /// How long a node may go silent before being declared offline.
  final Duration heartbeatTimeout;

  /// The public TCP port range tunnels may bind (e.g. `PortRange(20000, 20100)`),
  /// or `null` to disable tunneling (fail closed). Align this with the firewall
  /// rules permitting inbound connections on those ports.
  final PortRange? tunnelPortRange;

  /// The host advertised to clients for tunnel public ports. When empty the
  /// client substitutes the Hub's own hostname (sensible when [host] is a
  /// wildcard bind address).
  final String tunnelPublicHost;

  /// The TLS security context (certificate chain + key) used to terminate TLS
  /// on tunnel public ports requested with `secure: true`. The certificate
  /// should match [tunnelPublicHost]. When `null`, secure tunnels are
  /// unavailable and such requests are rejected.
  ///
  /// Ignored when [tunnelTlsDirectory] is set (the directory then drives a
  /// hot-reloading context instead).
  final SecurityContext? tunnelSecurityContext;

  /// A directory holding `fullchain.pem` + `privkey.pem` (LetsEncrypt layout)
  /// used to terminate TLS on secure tunnel public ports. When set, the Hub
  /// loads the certificate at [start] and re-checks the files every
  /// [tunnelTlsReloadInterval], reloading automatically when they change so
  /// renewals are picked up without a restart. Takes precedence over
  /// [tunnelSecurityContext].
  final String? tunnelTlsDirectory;

  /// How often the Hub re-checks [tunnelTlsDirectory] for a renewed
  /// certificate. Kept below a day so a renewal is always picked up within 24h.
  final Duration tunnelTlsReloadInterval;

  /// The most memory one HTTP tunnel's response cache may use (default
  /// 32 MiB). A client asking for more gets this much. `0` disables tunnel
  /// caching.
  final int tunnelCacheMaxPerTunnel;

  /// The memory all tunnel caches may use together (default 128 MiB); past it
  /// the least recently used entries across every tunnel are evicted. `0`
  /// disables tunnel caching. The cache is in memory only.
  final int tunnelCacheMaxTotal;

  /// Whether shell and command output may be compressed between node and client
  /// (default `true`). It is when both are 1.73.0 or newer and the client is
  /// not a browser; every other session runs uncompressed. File transfers and
  /// drives gzip their own data, and tunnels carry theirs as is.
  ///
  /// The Hub only relays the compressed bytes, so this costs it no CPU.
  final bool compression;

  /// The clock (overridable in tests).
  final Clock clock;

  /// Optional diagnostic logger.
  final void Function(String message)? logger;

  /// The Hub's default AI configuration (e.g. from `AiConfigIo.load()`), used to
  /// proxy AI requests on behalf of browser clients with the key injected
  /// Hub-side, and to advertise a default provider/model. When `null` the Hub
  /// still proxies requests that carry the client's own key, but cannot inject
  /// credentials or advertise a default.
  final AiConfig? aiConfig;

  /// Creates a hub configuration.
  ///
  /// Provide exactly one of [securityContext] or [tlsDirectory] for the main
  /// listener's TLS.
  HubConfig({
    required this.authenticator,
    this.securityContext,
    this.tlsDirectory,
    this.tlsReloadInterval = const Duration(hours: 12),
    Authorizer? authorizer,
    this.identityCertificate,
    this.host = '0.0.0.0',
    this.port = 8443,
    this.heartbeatTimeout = const Duration(seconds: 30),
    this.tunnelPortRange,
    this.tunnelPublicHost = '',
    this.tunnelSecurityContext,
    this.tunnelTlsDirectory,
    this.tunnelTlsReloadInterval = const Duration(hours: 12),
    this.tunnelCacheMaxPerTunnel = HubBroker.defaultTunnelCacheMaxPerTunnel,
    this.tunnelCacheMaxTotal = HubBroker.defaultTunnelCacheMaxTotal,
    this.compression = true,
    this.clock = const SystemClock(),
    this.logger,
    this.aiConfig,
  }) : assert(
         (securityContext == null) != (tlsDirectory == null),
         'provide exactly one of securityContext or tlsDirectory',
       ),
       authorizer = authorizer ?? const RoleBasedAuthorizer();
}

/// An embeddable OmnyShell Hub: a TLS WebSocket endpoint wired to a
/// [HubBroker].
///
/// ```dart
/// final hub = OmnyShellHub(config);
/// await hub.start();
/// ```
///
/// This is the *standalone* Hub — it owns its listener. To host the broker on a
/// listener someone else owns (an OmnyServer Hub, say, serving OmnyShell nodes
/// alongside its own on one port), mount an [OmnyShellHubService] instead.
class OmnyShellHub {
  /// The hub configuration.
  final HubConfig config;

  /// The broker that authenticates, authorizes and relays.
  final HubBroker broker;

  omnyhub.OmnyHub? _server;
  OmnyUid? _uid;
  PemTlsSource? _tunnelTls;

  /// Creates a hub from [config].
  OmnyShellHub(this.config)
    : broker = HubBroker(
        authenticator: config.authenticator,
        authorizer: config.authorizer,
        clock: config.clock,
        heartbeatTimeout: config.heartbeatTimeout,
        logger: config.logger,
        aiProxy: HttpProxyService(defaultConfig: config.aiConfig),
        tunnelPortRange: config.tunnelPortRange,
        tunnelBindHost: config.host,
        tunnelPublicHost: config.tunnelPublicHost,
        tunnelSecurityContext: config.tunnelSecurityContext,
        tunnelCacheMaxPerTunnel: config.tunnelCacheMaxPerTunnel,
        tunnelCacheMaxTotal: config.tunnelCacheMaxTotal,
        compression: config.compression,
      );

  /// The node registry.
  NodeRegistry get nodes => broker.registry;

  /// The session routing table.
  SessionRouter get sessions => broker.router;

  /// The audit log.
  AuditLog get audit => broker.audit;

  /// This hub's deterministic UID, available after [start] (when an
  /// [HubConfig.identityCertificate] was supplied).
  OmnyUid? get uid => _uid;

  /// The port the hub is listening on (valid after [start]).
  int get port => _server?.port ?? config.port;

  /// Whether the hub is running.
  bool get isRunning => _server != null;

  /// A point-in-time snapshot of hub metrics.
  Map<String, dynamic> metrics() => {
    'nodes': nodes.all.length,
    'onlineNodes': nodes.all.where((n) => n.descriptor.online).length,
    'activeSessions': sessions.all.length,
    'auditRecords': audit.records.length,
  };

  /// Binds the TLS endpoint and starts the liveness watchdog.
  Future<void> start() async {
    if (_server != null) return;
    await _resolveUid();
    _startTunnelTls();

    // Mounted at '/', which matches every path — a standalone Hub upgrades a
    // WebSocket regardless of what the peer asked for, and clients dial the bare
    // authority (`wss://host:8443`).
    final server = omnyhub.OmnyHub(
      transports: [
        omnyhub.HttpTransport.https(
          address: config.host,
          port: config.port,
          tls: _tls(),
        ),
      ],
      // Without this the hub's own lifecycle, TLS-renewal and unhandled-error
      // messages would go to omnyhub's default NoopLogger and vanish.
      logger: _BridgeLogger(config.logger),
      // Drives the certificate re-check: on renewal omnyhub rebinds the listener
      // gap-free, so established connections drain on the old one while new ones
      // land on the fresh certificate.
      tlsRenewalInterval: config.tlsReloadInterval,
    );
    // The broker owns its own in-band handshake (it speaks first, with a
    // challenge), so the route gets no ConnectionAuthenticator.
    await server.registerService(OmnyShellHubService(broker));
    await server.start();
    _server = server;
  }

  /// The TLS provider for the main listener: a static context, or a hot-reloading
  /// `fullchain.pem`/`privkey.pem` directory.
  omnyhub.TlsProvider _tls() {
    final dir = config.tlsDirectory;
    if (dir != null && dir.isNotEmpty) {
      return omnyhub.ReloadableFileTls.directory(dir);
    }
    return omnyhub.StaticTls.context(config.securityContext!);
  }

  /// Loads the tunnel TLS certificate from [HubConfig.tunnelTlsDirectory] and
  /// begins periodic reload checks so renewals are picked up without a restart.
  /// When only a static [HubConfig.tunnelSecurityContext] was supplied the
  /// broker already holds it and there is nothing to reload.
  void _startTunnelTls() {
    final dir = config.tunnelTlsDirectory;
    if (dir == null || dir.isEmpty) return;
    final source = PemTlsSource(
      dir,
      label: 'tunnel TLS',
      checkInterval: config.tunnelTlsReloadInterval,
      logger: config.logger,
      onReloaded: (ctx) => broker.tunnelSecurityContext = ctx,
    );
    source.load();
    broker.tunnelSecurityContext = source.context;
    source.start();
    _tunnelTls = source;
  }

  /// Computes and persists this hub's UID from its TLS public key plus stable
  /// hardware/platform attributes, warning if it changed since the last run.
  /// Best-effort: failure leaves [_uid] null rather than blocking startup.
  Future<void> _resolveUid() async {
    final certBytes = config.identityCertificate;
    if (certBytes == null) return;
    try {
      final keyMaterial =
          CertificateIdentity.spkiFromCertificate(certBytes) ?? certBytes;
      final platform = PlatformInfoLocal.local(agentVersion: 'hub');
      final computed = UidComputer.computeHubUid(
        keyMaterial: keyMaterial,
        machineId: MachineId.read(),
        os: platform.os,
        arch: platform.arch,
        hostname: platform.hostname,
      );
      final resolution = await const UidStore(
        fileName: 'hub.uid',
      ).resolve(computed, logger: config.logger);
      _uid = resolution.uid;
      broker.hubUid = _uid!.value;
    } on Object catch (e) {
      config.logger?.call('hub UID computation failed: $e');
    }
  }

  /// Stops the hub and releases the endpoint.
  Future<void> stop({bool force = true}) async {
    _tunnelTls?.stop();
    _tunnelTls = null;
    // Stops the transport and then the service, which stops the broker.
    await _server?.stop(force: force);
    _server = null;
  }
}

/// Feeds omnyhub's structured [omnyhub.Logger] into [HubConfig.logger], the
/// single line-oriented sink OmnyShell configures.
///
/// The hosting hub reports its own lifecycle through omnyhub — the listener
/// binding, a TLS certificate being renewed, an unhandled request error — and
/// none of it would be visible otherwise.
class _BridgeLogger with omnyhub.LoggerBase {
  final void Function(String message)? sink;

  const _BridgeLogger(this.sink);

  @override
  void log(
    omnyhub.LogLevel level,
    String message, {
    Map<String, Object?> context = const {},
  }) => sink?.call(context.isEmpty ? message : '$message $context');

  @override
  omnyhub.Logger child(Map<String, Object?> context) => this;
}
