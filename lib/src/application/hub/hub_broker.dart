import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:omnyhub/omnyhub.dart'
    show
        ForwardedHeaders,
        HeaderField,
        HttpCache,
        HttpCacheBudget,
        HttpCacheOptions,
        HttpRelay,
        HttpRelayTimeouts,
        HttpRequestHead;
import 'package:tcp_tunnel/tcp_tunnel.dart' show PortRange;

import '../../domain/auth/authenticator.dart';
import '../../domain/auth/authorizer.dart';
import '../../domain/auth/credential.dart';
import '../../domain/entities/hub_info.dart';
import '../../domain/entities/platform_info.dart';
import '../../domain/entities/platform_info_io.dart';
import '../../domain/entities/session.dart';
import '../../domain/entities/tunnel_info.dart';
import '../../domain/value_objects/node_id.dart';
import '../../domain/value_objects/session_id.dart';
import '../../protocol/channel.dart';
import '../../protocol/channel_compression.dart';
import '../../protocol/control_message.dart';
import '../../protocol/data_opcode.dart';
import '../../protocol/frame_codec.dart';
import '../../protocol/omnyshell_connection.dart';
import '../../protocol/omnyshell_frame.dart';
import '../../protocol/protocol_version.dart';
import '../../shared/errors/error_codes.dart';
import '../../shared/errors/omnyshell_exception.dart';
import '../../shared/utils/clock.dart';
import '../../shared/utils/id_generator.dart';
import '../../version.dart';
import 'audit_log.dart';
import 'heartbeat_monitor.dart';
import 'http_proxy_service.dart';
import 'hub_peer.dart';
import 'node_registry.dart';
import 'session_router.dart';
import 'tunnel_registry.dart';

/// The brain of the Hub: authenticates peers, registers nodes, authorizes and
/// brokers sessions, and relays session bytes between clients and nodes.
///
/// Transport-agnostic — it is driven by [accept]ing [OmnyShellConnection]s, so
/// it can run over the real TLS WebSocket endpoint or an in-memory loopback in
/// tests. The default relay strategy is the NAT-friendly tunnel: session frames
/// are forwarded over the node's persistent connection with their channel id
/// rewritten between the two ends.
class HubBroker {
  /// Authenticates node and client credentials.
  final Authenticator authenticator;

  /// Authorizes session opens.
  final Authorizer authorizer;

  /// The node registry.
  final NodeRegistry registry;

  /// The session routing table.
  final SessionRouter router;

  /// The audit log.
  final AuditLog audit;

  /// The clock (also used by the heartbeat monitor).
  final Clock clock;

  /// How long a node may go silent before being declared offline.
  final Duration heartbeatTimeout;

  /// Optional diagnostic logger.
  final void Function(String message)? logger;

  /// Proxies authenticated clients' outbound AI HTTPS requests, or `null` to
  /// disable AI proxying (config discovery then reports unavailable and proxy
  /// requests are rejected). The browser client uses this because it cannot call
  /// provider APIs directly (CORS).
  final HttpProxyService? aiProxy;

  /// The public TCP port range tunnels may bind, or `null` to disable tunneling
  /// (fail closed). Validated against specific-port requests and used for
  /// dynamic allocation.
  final PortRange? tunnelPortRange;

  /// The host the Hub binds tunnel listeners to (matches the hub's own bind
  /// host so external consumers can reach them).
  final Object tunnelBindHost;

  /// The host advertised to clients for tunnel public ports. When empty, the
  /// client substitutes the Hub's own hostname (e.g. when the Hub binds a
  /// wildcard address).
  final String tunnelPublicHost;

  /// The TLS context used to terminate TLS on public ports of tunnels opened
  /// with `secure: true`, or `null` when secure tunnels are unavailable.
  ///
  /// Mutable so the Hub can swap in a freshly-loaded context on certificate
  /// renewal (see [OmnyShellHub]); each new external connection reads the
  /// current value.
  SecurityContext? tunnelSecurityContext;

  /// The most memory one HTTP tunnel's response cache may use; a larger
  /// request is lowered to it. `0` disables tunnel caching.
  final int tunnelCacheMaxPerTunnel;

  /// The memory all tunnel caches may use together; past it the least
  /// recently used entries across every tunnel are evicted. `0` disables
  /// tunnel caching.
  final int tunnelCacheMaxTotal;

  /// The default [tunnelCacheMaxPerTunnel] (32 MiB).
  static const int defaultTunnelCacheMaxPerTunnel = 32 * 1024 * 1024;

  /// The default [tunnelCacheMaxTotal] (128 MiB).
  static const int defaultTunnelCacheMaxTotal = 128 * 1024 * 1024;

  /// The memory budget shared by every tunnel cache.
  late final HttpCacheBudget tunnelCacheBudget = HttpCacheBudget(
    tunnelCacheMaxTotal,
  );

  /// Whether tunnel caching is enabled on this Hub.
  bool get tunnelCachingEnabled =>
      tunnelCacheMaxPerTunnel > 0 && tunnelCacheMaxTotal > 0;

  /// Whether a client and a node may agree to compress session output. When
  /// `false` the Hub drops the client's request, so the node never sees it.
  /// The Hub itself neither compresses nor decompresses; it relays.
  final bool compression;

  /// This hub's deterministic UID, advertised in the challenge `hello` so peers
  /// can identify and pin it. Set by [OmnyShellHub] at startup.
  String? hubUid;

  /// When this broker was created — the Hub's start time, reported as its
  /// uptime by [HubInfoRequest].
  final DateTime startedAt;

  /// The machine this Hub runs on, captured on first use: none of it changes
  /// while the process runs.
  late final PlatformInfo _platform = PlatformInfoLocal.local(
    agentVersion: omnyShellVersion,
  );

  late final HeartbeatMonitor _monitor;
  final Map<String, HubPeer> _peers = {};

  /// In-flight detached-session RPCs (list/kill), keyed by request id, mapping
  /// to the client peer awaiting the node's reply. This is transient
  /// request/response correlation only — the Hub never persists detached
  /// session metadata.
  final Map<String, HubPeer> _pendingNodeRpc = {};

  /// Active tunnels (public listeners + metadata) and their in-use ports.
  final TunnelRegistry tunnels = TunnelRegistry();

  /// Live per-connection tunnel data channels, keyed `${exposerConnId}#channel`.
  /// The Hub bridges these channels to external sockets itself (it does not
  /// materialise [Channel]s), so they bypass the session relay.
  final Map<String, _TunnelLink> _tunnelChannels = {};

  /// Creates a hub broker.
  HubBroker({
    required this.authenticator,
    required this.authorizer,
    NodeRegistry? registry,
    SessionRouter? router,
    AuditLog? audit,
    this.clock = const SystemClock(),
    this.heartbeatTimeout = const Duration(seconds: 30),
    this.logger,
    this.aiProxy,
    this.tunnelPortRange,
    this.tunnelBindHost = '0.0.0.0',
    this.tunnelPublicHost = '',
    this.tunnelSecurityContext,
    this.tunnelCacheMaxPerTunnel = defaultTunnelCacheMaxPerTunnel,
    this.tunnelCacheMaxTotal = defaultTunnelCacheMaxTotal,
    this.compression = true,
  }) : startedAt = clock.now(),
       registry = registry ?? NodeRegistry(),
       router = router ?? SessionRouter(),
       audit = audit ?? AuditLog() {
    _monitor = HeartbeatMonitor(
      registry: this.registry,
      clock: clock,
      timeout: heartbeatTimeout,
      onTimeout: _onNodeTimeout,
    );
  }

  /// Starts the liveness watchdog.
  void start() => _monitor.start();

  /// Stops the watchdog and closes every peer connection so nodes and clients
  /// observe the shutdown (and nodes begin reconnecting).
  void stop() {
    _monitor.stop();
    for (final reg in tunnels.all.toList()) {
      _destroyTunnel(reg, notifyExposer: false);
    }
    for (final peer in _peers.values.toList()) {
      unawaited(peer.connection.close(4503, 'hub stopping'));
    }
    _peers.clear();
    aiProxy?.close();
  }

  /// The heartbeat monitor (exposed for manual ticking in tests).
  HeartbeatMonitor get monitor => _monitor;

  /// Accepts a newly-connected peer, issues the challenge `hello`, and begins
  /// handling its frames.
  void accept(OmnyShellConnection connection) {
    final peer = HubPeer(connection: connection, nonce: newSecureToken());
    _peers[peer.id] = peer;
    connection.send(
      ControlFrame(
        Hello(
          role: 'hub',
          protocolVersion: kProtocolVersion,
          minVersion: kMinProtocolVersion,
          nonce: peer.nonce,
          info: hubUid == null ? const {} : {'hubUid': hubUid!},
        ),
      ),
    );
    connection.incoming.listen(
      (frame) => _onFrame(peer, frame),
      onDone: () => _onPeerGone(peer),
      onError: (Object _) => _onPeerGone(peer),
      cancelOnError: false,
    );
  }

  // --- Frame dispatch -------------------------------------------------------

  void _onFrame(HubPeer peer, OmnyShellFrame frame) {
    switch (frame) {
      case ControlFrame(message: final m):
        _onControl(peer, m);
      case final DataFrame f:
        _onData(peer, f);
    }
  }

  Future<void> _onControl(HubPeer peer, ControlMessage message) async {
    if (!peer.isAuthenticated) {
      switch (message) {
        case final Hello hello:
          peer.role = _roleFrom(hello.role);
          if (!isProtocolCompatible(
            hello.protocolVersion,
            remoteMin: hello.minVersion,
          )) {
            _fail(peer, ErrorCodes.versionMismatch, 'Incompatible protocol');
          }
        case final AuthRequest auth:
          await _handleAuth(peer, auth);
        default:
          _fail(peer, ErrorCodes.notAuthenticated, 'Authentication required');
      }
      return;
    }

    // Authenticated peers.
    if (message is Ping) {
      peer.connection.send(
        ControlFrame(
          Pong(id: message.id, ts: message.ts, serverTs: clock.now()),
        ),
      );
      return;
    }

    // Tunnel data-channel control from an exposer (node or local client) takes
    // precedence over session routing on the same connection.
    if (_handleTunnelControl(peer, message)) return;

    switch (peer.role) {
      case PeerRole.node:
        await _onNodeControl(peer, message);
      case PeerRole.client:
        await _onClientControl(peer, message);
      case PeerRole.unknown:
        _fail(peer, ErrorCodes.protocolError, 'Unknown peer role');
    }
  }

  void _onData(HubPeer peer, DataFrame frame) {
    if (!peer.isAuthenticated) return;
    // Tunnel data channels are bridged to external sockets by the Hub itself.
    final link = _tunnelChannels[_linkKey(peer.id, frame.channel)];
    if (link != null) {
      link.onExposerData(frame);
      return;
    }
    if (peer.role == PeerRole.client) {
      final route = router.byClient(peer.id, frame.channel);
      if (route != null) {
        route.node.connection.send(_reChannelData(frame, route.nodeChannel));
      }
    } else if (peer.role == PeerRole.node) {
      final route = router.byNode(peer.id, frame.channel);
      if (route != null) {
        route.client.connection.send(
          _reChannelData(frame, route.clientChannel),
        );
      }
    }
  }

  // --- Authentication -------------------------------------------------------

  Future<void> _handleAuth(HubPeer peer, AuthRequest request) async {
    final credential = _credentialFrom(request);
    if (credential == null) {
      _fail(peer, ErrorCodes.authFailed, 'Unsupported auth method');
      return;
    }
    final challenge = Uint8List.fromList(utf8.encode(peer.nonce));
    try {
      final principal = await authenticator.authenticate(
        credential,
        challenge: challenge,
      );
      peer.principal = principal;
      audit.record(
        'auth.ok',
        principal: principal.id.value,
        detail: {'method': request.method, 'role': peer.role.name},
      );
      peer.connection.send(
        ControlFrame(
          AuthOk(
            principal: principal.id.value,
            displayName: principal.displayName,
            roles: principal.roles.toList()..sort(),
            sessionToken: newSecureToken(),
            hubVersion: omnyShellVersion,
          ),
        ),
      );
    } on AuthException catch (e) {
      audit.record(
        'auth.fail',
        principal: request.principal,
        detail: {'reason': e.message},
      );
      peer.connection.send(
        ControlFrame(AuthFail(reason: 'auth_failed', message: e.message)),
      );
      await peer.connection.close(4401, 'unauthorized');
    }
  }

  Credential? _credentialFrom(AuthRequest request) {
    switch (request.method) {
      case 'token':
        final token = request.token;
        if (token == null) return null;
        return TokenCredential(principal: request.principal, token: token);
      case 'publicKey':
        final key = request.publicKey;
        final sig = request.signature;
        if (key == null || sig == null) return null;
        return PublicKeyCredential(
          principal: request.principal,
          publicKeyBase64: key,
          signatureBase64: sig,
        );
      default:
        return null;
    }
  }

  // --- Node-role handling ---------------------------------------------------

  Future<void> _onNodeControl(HubPeer peer, ControlMessage message) async {
    switch (message) {
      case final NodeRegister reg:
        final descriptor = reg.toDescriptor();
        peer.nodeId = descriptor.id;
        registry.register(descriptor: descriptor, peer: peer, now: clock.now());
        audit.record(
          'node.register',
          principal: peer.principal?.id.value,
          detail: {'nodeId': descriptor.id.value},
        );
        peer.connection.send(
          ControlFrame(
            NodeRegistered(
              nodeId: descriptor.id.value,
              assignedAt: clock.now(),
            ),
          ),
        );
      case final NodeCapabilitiesMessage caps:
        final id = peer.nodeId;
        if (id != null) registry.updateCapabilities(id, caps.capabilities);
      case final NodeHeartbeat hb:
        final id = peer.nodeId;
        if (id != null) {
          final node = registry.byId(id);
          if (node != null && hb.seq > node.lastHeartbeatSeq) {
            registry.recordHeartbeat(
              id: id,
              seq: hb.seq,
              activeSessions: hb.activeSessions,
              now: clock.now(),
            );
          }
          peer.connection.send(
            ControlFrame(NodeHeartbeatAck(seq: hb.seq, ts: clock.now())),
          );
        }
      case final NodeSessionOpened opened:
        _handleNodeSessionOpened(peer, opened);
      case final NodeSessionRejected rejected:
        _handleNodeSessionRejected(peer, rejected);
      case final NodeSessionDetached detached:
        _handleNodeSessionDetached(peer, detached);
      case final NodeDetachedSessionsResponse resp:
        _completeNodeRpc(
          resp.requestId,
          DetachedSessionsResponse(
            requestId: resp.requestId,
            sessions: resp.sessions,
          ),
        );
      case final NodeDetachedSessionKillResponse resp:
        _completeNodeRpc(
          resp.requestId,
          DetachedSessionKillResponse(
            requestId: resp.requestId,
            ok: resp.ok,
            message: resp.message,
          ),
        );
      case final NodeActiveSessionDetachResponse resp:
        _completeNodeRpc(
          resp.requestId,
          ActiveSessionDetachResponse(
            requestId: resp.requestId,
            ok: resp.ok,
            shortId: resp.shortId,
            message: resp.message,
          ),
        );
      case final NodeSessionScreenResponse resp:
        _completeNodeRpc(
          resp.requestId,
          SessionScreenResponse(
            requestId: resp.requestId,
            ok: resp.ok,
            message: resp.message,
            screenBase64: resp.screenBase64,
            altScreen: resp.altScreen,
          ),
        );
      case final NodeDriveCredentialResponse resp:
        _completeNodeRpc(
          resp.requestId,
          DriveCredentialResponse(
            requestId: resp.requestId,
            ok: resp.ok,
            message: resp.message,
            entries: resp.entries,
          ),
        );
      case final ChannelExit exit:
        _relayNodeToClient(peer, exit.channel, exit);
      case final ChannelWindow window:
        _relayNodeToClient(peer, window.channel, window);
      case final ChannelClose close:
        _handleChannelClose(peer, close);
      default:
        // Ignore unexpected control from a node.
        break;
    }
  }

  void _handleNodeSessionOpened(HubPeer peer, NodeSessionOpened opened) {
    final route = router.byNode(peer.id, opened.channel);
    if (route == null) return;
    route.state = SessionState.open;
    route.client.connection.send(
      ControlFrame(
        SessionOpened(
          channel: route.clientChannel,
          // Report the node's stable session id (the original id on a resume),
          // so the client derives the same prompt-marker token across the
          // original connect and every resume. Internal routing still keys on
          // route.sessionId.
          sessionId: opened.sessionId,
          pty: route.mode == SessionMode.shell,
          altScreen: opened.altScreen,
          shell: opened.shell,
          compression: opened.compression,
        ),
      ),
    );
  }

  void _handleNodeSessionRejected(HubPeer peer, NodeSessionRejected rejected) {
    final route = router.byNode(peer.id, rejected.channel);
    if (route == null) return;
    route.client.connection.send(
      ControlFrame(
        SessionRejected(
          channel: route.clientChannel,
          reason: rejected.reason,
          message: rejected.message,
        ),
      ),
    );
    _teardown(route, audit: false);
  }

  // --- Client-role handling -------------------------------------------------

  Future<void> _onClientControl(HubPeer peer, ControlMessage message) async {
    switch (message) {
      case final NodeListRequest req:
        peer.connection.send(
          ControlFrame(NodeListResponse(registry.list(filter: req.filter))),
        );
      case final HubInfoRequest req:
        peer.connection.send(
          ControlFrame(
            HubInfoResponse(requestId: req.requestId, info: _hubInfo(peer)),
          ),
        );
      case final SessionOpen open:
        await _handleSessionOpen(peer, open);
      case final SessionDetachRequest detach:
        _handleSessionDetach(peer, detach);
      case final DetachedSessionsRequest req:
        _handleDetachedSessionsRequest(peer, req);
      case final DetachedSessionKillRequest req:
        _handleDetachedSessionKill(peer, req);
      case final SessionScreenRequest req:
        _handleSessionScreenRequest(peer, req);
      case final DriveCredentialRequest req:
        await _handleDriveCredentialRequest(peer, req);
      case final ActiveSessionDetachRequest req:
        _handleActiveSessionDetach(peer, req);
      case final TunnelOpenRequest req:
        await _handleTunnelOpen(peer, req);
      case final TunnelCloseRequest req:
        _handleTunnelClose(peer, req);
      case final TunnelListRequest req:
        _handleTunnelList(peer, req);
      case final AiConfigRequest req:
        _handleAiConfigRequest(peer, req);
      case final HttpProxyRequest req:
        await _handleHttpProxy(peer, req);
      case final ChannelResize resize:
        _relayClientToNode(peer, resize.channel, resize);
      case final ChannelSignal signal:
        _relayClientToNode(peer, signal.channel, signal);
      case final ChannelEof eof:
        _relayClientToNode(peer, eof.channel, eof);
      case final ChannelWindow window:
        _relayClientToNode(peer, window.channel, window);
      case final ChannelClose close:
        _handleChannelClose(peer, close);
      default:
        break;
    }
  }

  Future<void> _handleSessionOpen(HubPeer peer, SessionOpen open) async {
    final principal = peer.principal!;
    NodeId nodeId;
    try {
      nodeId = NodeId(open.nodeId);
    } on OmnyShellException {
      _rejectSession(
        peer,
        open.channel,
        ErrorCodes.badRequest,
        'Invalid node id',
      );
      return;
    }

    final node = registry.byId(nodeId);
    if (node == null) {
      _rejectSession(
        peer,
        open.channel,
        ErrorCodes.unknownNode,
        'No such node: ${open.nodeId}',
      );
      return;
    }
    if (!node.descriptor.online) {
      _rejectSession(
        peer,
        open.channel,
        ErrorCodes.nodeOffline,
        'Node offline',
      );
      return;
    }

    final allowed = await authorizer.canOpenSession(
      principal: principal,
      node: node.descriptor,
      mode: open.mode,
    );
    if (!allowed) {
      audit.record(
        'session.rejected',
        principal: principal.id.value,
        detail: {'nodeId': nodeId.value, 'reason': ErrorCodes.notAuthorized},
      );
      _rejectSession(
        peer,
        open.channel,
        ErrorCodes.notAuthorized,
        'Not authorized for node ${nodeId.value}',
      );
      return;
    }

    final maxSessions = node.descriptor.capabilities?.maxSessions ?? 1 << 30;
    if (node.activeSessions >= maxSessions) {
      _rejectSession(
        peer,
        open.channel,
        ErrorCodes.capacityExceeded,
        'Node at session capacity',
      );
      return;
    }

    final sessionId = SessionId.generate();
    final nodeChannel = node.peer.allocateChannel();
    final route = SessionRoute(
      sessionId: sessionId,
      nodeId: nodeId,
      principal: principal,
      mode: open.mode,
      client: peer,
      clientChannel: open.channel,
      node: node.peer,
      nodeChannel: nodeChannel,
      perSessionToken: newSecureToken(),
    );
    router.add(route);
    node.activeSessions++;
    audit.record(
      'session.open',
      principal: principal.id.value,
      detail: {
        'sessionId': sessionId.value,
        'nodeId': nodeId.value,
        'mode': open.mode.name,
      },
    );

    node.peer.connection.send(
      ControlFrame(
        NodeSessionOpen(
          channel: nodeChannel,
          sessionId: sessionId.value,
          principal: principal.id.value,
          mode: open.mode,
          command: open.command,
          args: open.args,
          env: open.env,
          cwd: open.cwd,
          pty: open.pty,
          resumeSessionId: open.resumeSessionId,
          shellFamily: open.shellFamily,
          compression: compression
              ? negotiateOutputCompression(open.compression, open.mode)
              : null,
        ),
      ),
    );
  }

  // --- Detachable sessions --------------------------------------------------

  /// Client → Node: forward a detach request for the session on the client's
  /// channel. Ownership is implicit (a client can only name its own channel),
  /// and re-asserted here defensively.
  void _handleSessionDetach(HubPeer peer, SessionDetachRequest detach) {
    final route = router.byClient(peer.id, detach.channel);
    if (route == null) return;
    if (route.principal.id != peer.principal!.id) return;
    route.node.connection.send(
      ControlFrame(
        NodeSessionDetach(
          channel: route.nodeChannel,
          sessionId: route.sessionId.value,
          principal: route.principal.id.value,
          timeoutSeconds: detach.timeoutSeconds,
        ),
      ),
    );
  }

  /// Node → Client: the session detached. Relay the confirmation and tear down
  /// the route *without* signalling the node to close (the shell lives on).
  void _handleNodeSessionDetached(HubPeer peer, NodeSessionDetached detached) {
    final route = router.byNode(peer.id, detached.channel);
    if (route == null) return;
    route.client.connection.send(
      ControlFrame(
        SessionDetached(
          channel: route.clientChannel,
          sessionId: detached.sessionId,
          shortId: detached.shortId,
          expiresAt: detached.expiresAt,
        ),
      ),
    );
    audit.record(
      'session.detach',
      principal: route.principal.id.value,
      detail: {'sessionId': detached.sessionId, 'nodeId': route.nodeId.value},
    );
    _teardown(route, audit: false);
  }

  /// Client → Node: list the caller's detached sessions on a node, correlating
  /// the eventual node response back to this client by request id.
  void _handleDetachedSessionsRequest(
    HubPeer peer,
    DetachedSessionsRequest req,
  ) {
    final node = _onlineNode(req.nodeId);
    if (node == null) {
      peer.connection.send(
        ControlFrame(
          DetachedSessionsResponse(
            requestId: req.requestId,
            sessions: const [],
          ),
        ),
      );
      return;
    }
    _pendingNodeRpc[req.requestId] = peer;
    node.peer.connection.send(
      ControlFrame(
        NodeDetachedSessionsRequest(
          requestId: req.requestId,
          principal: peer.principal!.id.value,
        ),
      ),
    );
  }

  /// Client → Node: fetch the current screen snapshot of one of the caller's
  /// sessions on a node, correlating the eventual node response back to this
  /// client by request id.
  void _handleSessionScreenRequest(HubPeer peer, SessionScreenRequest req) {
    final node = _onlineNode(req.nodeId);
    if (node == null) {
      peer.connection.send(
        ControlFrame(
          SessionScreenResponse(
            requestId: req.requestId,
            ok: false,
            message: 'Node offline',
          ),
        ),
      );
      return;
    }
    _pendingNodeRpc[req.requestId] = peer;
    node.peer.connection.send(
      ControlFrame(
        NodeSessionScreenRequest(
          requestId: req.requestId,
          principal: peer.principal!.id.value,
          sessionRef: req.sessionRef,
        ),
      ),
    );
  }

  /// Client → Node: manage the caller's own git credentials on a node. Gated by
  /// the same authorization as opening a drive session; the principal is stamped
  /// from the authenticated peer so a client can only ever touch its own scope.
  Future<void> _handleDriveCredentialRequest(
    HubPeer peer,
    DriveCredentialRequest req,
  ) async {
    void reply(bool ok, String message) => peer.connection.send(
      ControlFrame(
        DriveCredentialResponse(
          requestId: req.requestId,
          ok: ok,
          message: message,
        ),
      ),
    );

    final node = _onlineNode(req.nodeId);
    if (node == null) {
      reply(false, 'Node offline');
      return;
    }
    final principal = peer.principal;
    if (principal == null) {
      reply(false, 'Not authenticated');
      return;
    }
    final allowed = await authorizer.canOpenSession(
      principal: principal,
      node: node.descriptor,
      mode: SessionMode.drive,
    );
    if (!allowed) {
      reply(false, 'Not authorized');
      return;
    }
    _pendingNodeRpc[req.requestId] = peer;
    node.peer.connection.send(
      ControlFrame(
        NodeDriveCredentialRequest(
          requestId: req.requestId,
          principal: principal.id.value,
          op: req.op,
          host: req.host,
          credential: req.credential,
        ),
      ),
    );
  }

  /// Client → Node: kill one of the caller's detached sessions on a node.
  void _handleDetachedSessionKill(
    HubPeer peer,
    DetachedSessionKillRequest req,
  ) {
    final node = _onlineNode(req.nodeId);
    if (node == null) {
      peer.connection.send(
        ControlFrame(
          DetachedSessionKillResponse(
            requestId: req.requestId,
            ok: false,
            message: 'Node offline',
          ),
        ),
      );
      return;
    }
    _pendingNodeRpc[req.requestId] = peer;
    node.peer.connection.send(
      ControlFrame(
        NodeDetachedSessionKillRequest(
          requestId: req.requestId,
          principal: peer.principal!.id.value,
          sessionRef: req.sessionRef,
        ),
      ),
    );
  }

  /// Client → Node: detach one of the caller's *active* sessions (from another
  /// connection). The node parks it and separately notifies the attached client
  /// via the normal `NodeSessionDetached` path; this RPC only carries the result
  /// back to the requesting connection.
  void _handleActiveSessionDetach(
    HubPeer peer,
    ActiveSessionDetachRequest req,
  ) {
    final node = _onlineNode(req.nodeId);
    if (node == null) {
      peer.connection.send(
        ControlFrame(
          ActiveSessionDetachResponse(
            requestId: req.requestId,
            ok: false,
            message: 'Node offline',
          ),
        ),
      );
      return;
    }
    _pendingNodeRpc[req.requestId] = peer;
    node.peer.connection.send(
      ControlFrame(
        NodeActiveSessionDetach(
          requestId: req.requestId,
          principal: peer.principal!.id.value,
          sessionRef: req.sessionRef,
          timeoutSeconds: req.timeoutSeconds,
        ),
      ),
    );
  }

  /// Returns the online node with [nodeId], or `null` if unknown/offline.
  RegisteredNode? _onlineNode(String nodeId) {
    NodeId id;
    try {
      id = NodeId(nodeId);
    } on OmnyShellException {
      return null;
    }
    final node = registry.byId(id);
    if (node == null || !node.descriptor.online) return null;
    return node;
  }

  /// Delivers a node's RPC reply to the originating client and clears the
  /// pending entry.
  void _completeNodeRpc(String requestId, ControlMessage reply) {
    final client = _pendingNodeRpc.remove(requestId);
    if (client == null) return;
    client.connection.send(ControlFrame(reply));
  }

  // --- AI proxy -------------------------------------------------------------

  /// This Hub's self-description for the authenticated client [peer]: build,
  /// platform and an activity snapshot (tunnel count limited to the caller's
  /// own).
  HubInfo _hubInfo(HubPeer peer) {
    final nodes = registry.all;
    return HubInfo(
      hubUid: hubUid,
      version: omnyShellVersion,
      protocolVersion: kProtocolVersion,
      minProtocolVersion: kMinProtocolVersion,
      platform: _platform,
      startedAt: startedAt,
      uptime: clock.now().difference(startedAt),
      nodes: nodes.length,
      onlineNodes: nodes.where((n) => n.descriptor.online).length,
      clients: _peers.values
          .where((p) => p.role == PeerRole.client && p.isAuthenticated)
          .length,
      sessions: router.all.length,
      tunnels: tunnels.ownedByPrincipal(peer.principal!.id.value).length,
      tunnelPorts: tunnelPortRange?.toString(),
      aiProvider: aiProxy?.defaultConfig?.provider.wireName,
    );
  }

  /// Replies with the Hub's default AI configuration (no key) so a browser
  /// embedder can offer "use the Hub default". Authenticated clients only.
  void _handleAiConfigRequest(HubPeer peer, AiConfigRequest req) {
    if (!peer.isAuthenticated) return;
    final proxy = aiProxy;
    peer.connection.send(
      ControlFrame(
        proxy?.describe(req.requestId) ??
            AiConfigResponse(requestId: req.requestId, available: false),
      ),
    );
  }

  /// Proxies an authenticated client's outbound AI HTTPS request through the
  /// Hub (the browser cannot reach provider APIs directly). The proxy enforces
  /// the host allowlist and optional credential injection; this method only
  /// gates on authentication and forwards the reply.
  Future<void> _handleHttpProxy(HubPeer peer, HttpProxyRequest req) async {
    if (!peer.isAuthenticated) return;
    final proxy = aiProxy;
    if (proxy == null) {
      peer.connection.send(
        ControlFrame(
          HttpProxyResponse(
            requestId: req.requestId,
            statusCode: 0,
            error: 'ai proxy disabled on this hub',
          ),
        ),
      );
      return;
    }
    audit.record(
      'ai.proxy',
      principal: peer.principal?.id.value,
      detail: {'host': Uri.tryParse(req.url)?.host ?? req.url},
    );
    final response = await proxy.handle(req);
    // The peer may have disconnected during the round-trip.
    if (_peers.containsKey(peer.id)) {
      peer.connection.send(ControlFrame(response));
    }
  }

  // --- Tunnels --------------------------------------------------------------

  String _linkKey(String connId, int channel) => '$connId#$channel';

  bool _isTunnelChannel(HubPeer peer, int channel) =>
      _tunnelChannels.containsKey(_linkKey(peer.id, channel));

  /// Intercepts tunnel data-channel control and the connect handshake from an
  /// exposer. Returns `true` when the message was a tunnel message and handled.
  bool _handleTunnelControl(HubPeer peer, ControlMessage message) {
    switch (message) {
      case final NodeTunnelConnected m:
        _tunnelChannels[_linkKey(peer.id, m.channel)]?.markReady();
        return true;
      case final NodeTunnelConnectFailed m:
        _tunnelChannels[_linkKey(peer.id, m.channel)]?.onExposerClosed(
          m.reason,
        );
        return true;
      case final ChannelWindow w when _isTunnelChannel(peer, w.channel):
        if (w.stream == 'stdin') {
          _tunnelChannels[_linkKey(peer.id, w.channel)]?.onStdinWindow(
            w.credit,
          );
        }
        return true;
      case final ChannelClose c when _isTunnelChannel(peer, c.channel):
        _tunnelChannels[_linkKey(peer.id, c.channel)]?.onExposerClosed(
          c.reason,
        );
        return true;
      case final ChannelEof _ when _isTunnelChannel(peer, message.channelId!):
        return true;
      case final ChannelExit _ when _isTunnelChannel(peer, message.channelId!):
        return true;
      default:
        return false;
    }
  }

  Future<void> _handleTunnelOpen(HubPeer peer, TunnelOpenRequest req) async {
    final principal = peer.principal!;
    final range = tunnelPortRange;
    if (range == null) {
      _rejectTunnel(
        peer,
        req.requestId,
        'tunnel_disabled',
        'Tunneling is disabled on this hub',
      );
      return;
    }

    if (req.secure && tunnelSecurityContext == null) {
      _rejectTunnel(
        peer,
        req.requestId,
        'secure_unavailable',
        'Secure tunnels are not configured on this hub (no TLS certificate)',
      );
      return;
    }

    final protocol = req.protocol;
    if (protocol == null) {
      _rejectTunnel(
        peer,
        req.requestId,
        'unsupported_protocol',
        'Unsupported tunnel protocol (supported: '
            '${TunnelProtocol.values.map((p) => p.wireName).join(', ')})',
      );
      return;
    }
    if (protocol != TunnelProtocol.http &&
        (req.cache != null || req.timeouts != null)) {
      _rejectTunnel(
        peer,
        req.requestId,
        'requires_http',
        'Caching and HTTP timeouts need an HTTP tunnel (--protocol http)',
      );
      return;
    }

    final HubPeer exposer;
    final String nodeId;
    if (req.nodeId.isEmpty || req.nodeId == TunnelOpenRequest.localNode) {
      // `@local`: expose the requesting client's own machine. Any authenticated
      // principal may expose its own client (the range must still be configured).
      exposer = peer;
      nodeId = TunnelRegistration.localNode;
    } else {
      final node = _onlineNode(req.nodeId);
      if (node == null) {
        _rejectTunnel(
          peer,
          req.requestId,
          ErrorCodes.nodeOffline,
          'No such online node: ${req.nodeId}',
        );
        return;
      }
      final allowed = await authorizer.canOpenSession(
        principal: principal,
        node: node.descriptor,
        mode: SessionMode.tunnel,
      );
      if (!allowed) {
        audit.record(
          'tunnel.rejected',
          principal: principal.id.value,
          detail: {
            'nodeId': node.descriptor.id.value,
            'reason': ErrorCodes.notAuthorized,
          },
        );
        _rejectTunnel(
          peer,
          req.requestId,
          ErrorCodes.notAuthorized,
          'Not authorized for node ${req.nodeId}',
        );
        return;
      }
      if (node.descriptor.capabilities?.supports('tunnel') == false) {
        _rejectTunnel(
          peer,
          req.requestId,
          'unsupported',
          'Node ${req.nodeId} does not support tunnels',
        );
        return;
      }
      exposer = node.peer;
      nodeId = node.descriptor.id.value;
    }

    final requested = req.publicPort;
    if (requested != null) {
      if (!range.contains(requested)) {
        _rejectTunnel(
          peer,
          req.requestId,
          'port_out_of_range',
          'Port $requested is outside the allowed range $range',
        );
        return;
      }
      if (tunnels.isPortInUse(requested)) {
        _rejectTunnel(
          peer,
          req.requestId,
          'port_in_use',
          'Port $requested is already in use',
        );
        return;
      }
    }

    final ServerSocket server;
    final int publicPort;
    try {
      if (requested != null) {
        server = await ServerSocket.bind(tunnelBindHost, requested);
        publicPort = requested;
      } else {
        final bound = await _bindInRange(range);
        if (bound == null) {
          _rejectTunnel(
            peer,
            req.requestId,
            'port_in_use',
            'No free port in range $range',
          );
          return;
        }
        server = bound;
        publicPort = bound.port;
      }
    } on SocketException catch (e) {
      _rejectTunnel(
        peer,
        req.requestId,
        'port_in_use',
        'Failed to bind public port: ${e.message}',
      );
      return;
    }

    final tunnelId = newSecureToken();
    final grantedCache = _grantCache(req.cache);
    final timeouts = protocol == TunnelProtocol.http
        ? (req.timeouts ?? const TunnelHttpTimeouts())
        : null;
    final reg = TunnelRegistration(
      tunnelId: tunnelId,
      ownerConnId: peer.id,
      exposerConnId: exposer.id,
      owner: principal,
      nodeId: nodeId,
      targetHost: req.targetHost,
      targetPort: req.targetPort,
      publicHost: _advertisedHost(),
      publicPort: publicPort,
      serverSocket: server,
      secure: req.secure,
      protocol: protocol,
      cache: grantedCache == null
          ? null
          : HttpCache(
              HttpCacheOptions(
                maxBytes: grantedCache.maxBytes!,
                maxEntryBytes: grantedCache.maxEntryBytes!,
                cachePrivate: grantedCache.cachePrivate,
                defaultTtl: grantedCache.defaultTtl,
              ),
              budget: tunnelCacheBudget,
              now: clock.now,
            ),
      cacheOptions: grantedCache,
      timeouts: timeouts,
      createdAt: clock.now(),
    );
    tunnels.add(reg);
    server.listen(
      (socket) => _onTunnelExternalConnection(reg, socket),
      onError: (Object _) {},
      cancelOnError: false,
    );
    audit.record(
      'tunnel.open',
      principal: principal.id.value,
      detail: {
        'tunnelId': tunnelId,
        'nodeId': nodeId,
        'publicPort': publicPort,
        'target': '${req.targetHost}:${req.targetPort}',
        'protocol': protocol.wireName,
        if (grantedCache != null) 'cacheBytes': grantedCache.maxBytes,
      },
    );
    peer.connection.send(
      ControlFrame(
        TunnelOpened(
          requestId: req.requestId,
          tunnelId: tunnelId,
          publicHost: _advertisedHost(),
          publicPort: publicPort,
          secure: req.secure,
          protocol: protocol,
          cache: grantedCache,
          timeouts: timeouts,
        ),
      ),
    );
  }

  /// The cache granted for a [requested] one: sizes defaulted and clamped to
  /// [tunnelCacheMaxPerTunnel], or `null` when none was asked for or caching
  /// is disabled on this Hub.
  TunnelCacheOptions? _grantCache(TunnelCacheOptions? requested) {
    if (requested == null || !tunnelCachingEnabled) return null;
    int clamp(int v, int max) => v < 1 ? 1 : (v > max ? max : v);
    final maxBytes = clamp(
      requested.maxBytes ?? tunnelCacheMaxPerTunnel,
      tunnelCacheMaxPerTunnel,
    );
    return TunnelCacheOptions(
      maxBytes: maxBytes,
      maxEntryBytes: clamp(
        requested.maxEntryBytes ?? TunnelCacheOptions.defaultMaxEntryBytes,
        maxBytes,
      ),
      cachePrivate: requested.cachePrivate,
      defaultTtl: requested.defaultTtl,
    );
  }

  void _handleTunnelClose(HubPeer peer, TunnelCloseRequest req) {
    final reg = tunnels.resolveOwned(peer.principal!.id.value, req.tunnelRef);
    if (reg == null) {
      peer.connection.send(
        ControlFrame(
          TunnelCloseResponse(
            requestId: req.requestId,
            ok: false,
            message: 'No such tunnel: ${req.tunnelRef}',
          ),
        ),
      );
      return;
    }
    _destroyTunnel(reg, notifyExposer: true);
    audit.record(
      'tunnel.close',
      principal: peer.principal!.id.value,
      detail: {'tunnelId': reg.tunnelId},
    );
    peer.connection.send(
      ControlFrame(TunnelCloseResponse(requestId: req.requestId, ok: true)),
    );
  }

  void _handleTunnelList(HubPeer peer, TunnelListRequest req) {
    final list = tunnels
        .ownedByPrincipal(peer.principal!.id.value)
        .map((r) => r.toInfo())
        .toList();
    peer.connection.send(
      ControlFrame(TunnelListResponse(requestId: req.requestId, tunnels: list)),
    );
  }

  /// Binds a free port in [range], skipping ports already in use. Returns the
  /// bound socket, or `null` when the whole range is exhausted.
  Future<ServerSocket?> _bindInRange(PortRange range) async {
    for (var p = range.start; p <= range.end; p++) {
      if (tunnels.isPortInUse(p)) continue;
      try {
        return await ServerSocket.bind(tunnelBindHost, p);
      } on SocketException {
        continue;
      }
    }
    return null;
  }

  /// The host advertised to clients for tunnel public ports. Falls back to the
  /// bind host unless it is a wildcard, in which case it returns empty (the
  /// client substitutes the Hub's own hostname).
  String _advertisedHost() {
    if (tunnelPublicHost.isNotEmpty) return tunnelPublicHost;
    final host = tunnelBindHost is InternetAddress
        ? (tunnelBindHost as InternetAddress).address
        : tunnelBindHost.toString();
    const wildcards = {'0.0.0.0', '::', '::0', 'any'};
    return wildcards.contains(host) ? '' : host;
  }

  /// Handles one external TCP connection on a tunnel's public port: allocate a
  /// channel toward the exposer, register the bridge, and ask the exposer to
  /// dial the target.
  Future<void> _onTunnelExternalConnection(
    TunnelRegistration reg,
    Socket socket,
  ) async {
    final exposer = _peers[reg.exposerConnId];
    if (exposer == null) {
      socket.destroy();
      return;
    }
    if (reg.secure) {
      try {
        socket = await SecureSocket.secureServer(socket, tunnelSecurityContext);
      } on Object {
        // Failed TLS handshake (plaintext client, SNI mismatch, etc.).
        socket.destroy();
        return;
      }
      // The exposer may have dropped while the handshake was in flight.
      if (_peers[reg.exposerConnId] == null) {
        socket.destroy();
        return;
      }
    }
    final channel = reg.nodeId == TunnelRegistration.localNode
        ? exposer.allocateReverseChannel()
        : exposer.allocateChannel();
    final link = _TunnelLink(
      exposer: exposer,
      channel: channel,
      socket: socket,
      tunnelId: reg.tunnelId,
      onClosed: _removeTunnelLink,
      http: reg.protocol == TunnelProtocol.http
          ? _httpLinkConfig(reg, socket)
          : null,
    );
    _tunnelChannels[_linkKey(exposer.id, channel)] = link;
    link.start();
    exposer.connection.send(
      ControlFrame(
        NodeTunnelConnect(
          channel: channel,
          tunnelId: reg.tunnelId,
          targetHost: reg.targetHost,
          targetPort: reg.targetPort,
          principal: reg.owner.id.value,
        ),
      ),
    );
  }

  void _removeTunnelLink(_TunnelLink link) {
    _tunnelChannels.remove(_linkKey(link.exposer.id, link.channel));
  }

  /// The `Via` pseudonym the Hub adds to requests on HTTP tunnels.
  static const String tunnelViaName = 'omnyshell-hub';

  /// How an HTTP tunnel [reg]'s link relays the external [socket]: forwarding
  /// headers on every request (only the Hub can add them — it alone sees the
  /// consumer's address and terminates its TLS), the tunnel's shared cache,
  /// and its timeouts.
  _HttpLinkConfig _httpLinkConfig(TunnelRegistration reg, Socket socket) {
    String? clientAddress;
    try {
      clientAddress = socket.remoteAddress.address;
    } on Object {
      // The consumer may already be gone; the headers then omit it.
    }
    final forwarded = ForwardedHeaders(
      clientAddress: clientAddress,
      secure: reg.secure,
      host: reg.publicHost.isEmpty
          ? null
          : '${reg.publicHost}:${reg.publicPort}',
      port: reg.publicPort,
      via: tunnelViaName,
      extra: {
        'X-OmnyShell-Tunnel-Id': reg.shortId,
        'X-OmnyShell-Node': reg.nodeId,
        'X-OmnyShell-Owner': reg.owner.id.value,
      },
      requestId: newId,
    );
    final t = reg.timeouts ?? const TunnelHttpTimeouts();
    return (
      cache: reg.cache,
      timeouts: HttpRelayTimeouts(
        responseHeader: t.responseHeader,
        idle: t.idle,
        clientHeader: t.clientHeader,
        maxDuration: t.maxDuration,
      ),
      rewrite: (head) =>
          forwarded.apply(head.headers, httpVersion: head.version),
    );
  }

  /// Closes a tunnel: shuts the public listener, destroys every child bridge
  /// (notifying the exposer when it is still connected), and frees the port.
  void _destroyTunnel(TunnelRegistration reg, {required bool notifyExposer}) {
    tunnels.remove(reg.tunnelId);
    unawaited(reg.serverSocket.close());
    final children = _tunnelChannels.values
        .where((l) => l.tunnelId == reg.tunnelId)
        .toList();
    for (final link in children) {
      link.close(notifyExposer: notifyExposer, reason: 'tunnel_closed');
    }
    // The cache lives only in memory: give its bytes back to the budget.
    reg.cache?.clear();
  }

  void _rejectTunnel(
    HubPeer peer,
    String requestId,
    String reason,
    String message,
  ) {
    peer.connection.send(
      ControlFrame(
        TunnelRejected(requestId: requestId, reason: reason, message: message),
      ),
    );
  }

  // --- Relay helpers --------------------------------------------------------

  void _relayClientToNode(HubPeer peer, int channel, ControlMessage message) {
    final route = router.byClient(peer.id, channel);
    if (route == null) return;
    route.node.connection.send(
      ControlFrame(_reChannelControl(message, route.nodeChannel)),
    );
  }

  void _relayNodeToClient(HubPeer peer, int channel, ControlMessage message) {
    final route = router.byNode(peer.id, channel);
    if (route == null) return;
    route.client.connection.send(
      ControlFrame(_reChannelControl(message, route.clientChannel)),
    );
  }

  void _handleChannelClose(HubPeer peer, ChannelClose close) {
    if (peer.role == PeerRole.client) {
      final route = router.byClient(peer.id, close.channel);
      if (route == null) return;
      route.node.connection.send(
        ControlFrame(_reChannelControl(close, route.nodeChannel)),
      );
      _teardown(route);
    } else {
      final route = router.byNode(peer.id, close.channel);
      if (route == null) return;
      route.client.connection.send(
        ControlFrame(_reChannelControl(close, route.clientChannel)),
      );
      _teardown(route);
    }
  }

  void _teardown(SessionRoute route, {bool audit = true}) {
    router.remove(route.sessionId);
    final node = registry.byId(route.nodeId);
    if (node != null && node.activeSessions > 0) node.activeSessions--;
    if (audit) {
      this.audit.record(
        'session.close',
        principal: route.principal.id.value,
        detail: {'sessionId': route.sessionId.value},
      );
    }
  }

  void _rejectSession(
    HubPeer peer,
    int channel,
    String reason,
    String message,
  ) {
    peer.connection.send(
      ControlFrame(
        SessionRejected(channel: channel, reason: reason, message: message),
      ),
    );
  }

  // --- Peer / node teardown -------------------------------------------------

  void _onPeerGone(HubPeer peer) {
    _peers.remove(peer.id);
    _pendingNodeRpc.removeWhere((_, client) => client.id == peer.id);
    // Tunnels exposed by this peer (a node, or a local client) can no longer be
    // served, so close their listeners and drop the bridges. Tunnels merely
    // *owned* by this peer but exposed by a still-connected node survive — they
    // are owned by the principal and can be managed from a later connection.
    for (final reg in tunnels.exposedBy(peer.id)) {
      _destroyTunnel(reg, notifyExposer: false);
    }
    final affected = router.removeForPeer(peer.id);
    for (final route in affected) {
      if (route.client.id == peer.id) {
        // Client vanished involuntarily (drop/crash) — distinct from a
        // deliberate `:exit` (which sends `client_closed`). The node uses this
        // reason to auto-detach (preserve the shell) when enabled.
        route.node.connection.send(
          ControlFrame(
            ChannelClose(
              channel: route.nodeChannel,
              reason: 'client_disconnected',
            ),
          ),
        );
      } else {
        // Node vanished: tell the client.
        route.client.connection.send(
          ControlFrame(
            ChannelClose(
              channel: route.clientChannel,
              reason: 'node_closed',
              message: 'Node disconnected',
            ),
          ),
        );
      }
    }
    final nodeId = peer.nodeId;
    if (nodeId != null) {
      registry.remove(nodeId);
      audit.record('node.offline', detail: {'nodeId': nodeId.value});
    }
  }

  void _onNodeTimeout(RegisteredNode node) {
    logger?.call('node ${node.id.value} timed out');
    for (final reg in tunnels.exposedBy(node.peer.id)) {
      _destroyTunnel(reg, notifyExposer: false);
    }
    final affected = router.removeForPeer(node.peer.id);
    for (final route in affected) {
      route.client.connection.send(
        ControlFrame(
          ChannelClose(
            channel: route.clientChannel,
            reason: 'node_closed',
            message: 'Node heartbeat timeout',
          ),
        ),
      );
    }
    registry.remove(node.id);
    audit.record('node.timeout', detail: {'nodeId': node.id.value});
    unawaited(node.peer.connection.close(4408, 'heartbeat timeout'));
  }

  // --- Small helpers --------------------------------------------------------

  void _fail(HubPeer peer, String code, String message) {
    peer.connection.send(
      ControlFrame(ProtocolError(code: code, message: message, fatal: true)),
    );
    unawaited(peer.connection.close(4400, code));
  }

  PeerRole _roleFrom(String role) => switch (role) {
    'node' => PeerRole.node,
    'client' => PeerRole.client,
    _ => PeerRole.unknown,
  };

  DataFrame _reChannelData(DataFrame frame, int channel) => DataFrame(
    opcode: frame.opcode,
    channel: channel,
    payload: frame.payload,
    compressed: frame.compressed,
    version: frame.version,
  );

  ControlMessage _reChannelControl(ControlMessage message, int channel) =>
      switch (message) {
        final ChannelResize m => ChannelResize(
          channel: channel,
          cols: m.cols,
          rows: m.rows,
        ),
        final ChannelSignal m => ChannelSignal(
          channel: channel,
          signal: m.signal,
        ),
        final ChannelEof m => ChannelEof(channel: channel, stream: m.stream),
        final ChannelExit m => ChannelExit(
          channel: channel,
          exitCode: m.exitCode,
          signal: m.signal,
          ts: m.ts,
        ),
        final ChannelClose m => ChannelClose(
          channel: channel,
          reason: m.reason,
          message: m.message,
        ),
        final ChannelWindow m => ChannelWindow(
          channel: channel,
          stream: m.stream,
          credit: m.credit,
        ),
        _ => message,
      };
}

/// The Hub's bridge between one external TCP [socket] and an exposer-side tunnel
/// [channel]. The Hub does not materialise a [Channel] for relayed traffic, so
/// this class owns the credit bookkeeping for both directions:
///
/// - **external → target (stdin):** external bytes are framed and sent to the
///   exposer, gated by a credit window the exposer replenishes as it writes to
///   the target. When credit runs out the external read is paused (TCP
///   backpressure).
/// - **target → external (stdout):** the exposer's [Channel] credit-gates its
///   writes; the Hub drains each chunk to the external socket and only then
///   grants fresh stdout credit, so a slow consumer throttles the producer.
///
/// For an HTTP tunnel every byte also passes through an [HttpRelay], which adds
/// the forwarding headers, answers cache hits itself and enforces the
/// timeouts. Bytes the relay writes to the consumer on its own (hits, `504`s)
/// are counted as an output backlog that pauses the external read, so a
/// consumer that pipelines requests without reading cannot make the Hub buffer
/// without bound.
class _TunnelLink {
  /// The exposer peer (a node, or a local client).
  final HubPeer exposer;

  /// The exposer-side channel id.
  final int channel;

  /// The external consumer socket.
  final Socket socket;

  /// The owning tunnel id.
  final String tunnelId;

  /// Called once the link has torn down so the broker forgets it.
  final void Function(_TunnelLink link) onClosed;

  /// The HTTP relay (HTTP tunnels only).
  HttpRelay? _relay;

  bool _ready = false;
  bool _closed = false;
  bool _closing = false;
  int _stdinCredit = Channel.defaultWindow;
  final List<Uint8List> _pendingStdin = [];
  int _pendingBytes = 0;
  int _outBacklog = 0;
  StreamSubscription<Uint8List>? _sub;
  Future<void> _writeChain = Future.value();

  _TunnelLink({
    required this.exposer,
    required this.channel,
    required this.socket,
    required this.tunnelId,
    required this.onClosed,
    _HttpLinkConfig? http,
  }) {
    if (http != null) {
      _relay = HttpRelay(
        cache: http.cache,
        timeouts: http.timeouts,
        rewriteRequest: http.rewrite,
        toUpstream: _queueToExposer,
        toClient: _writeToExternal,
        closeConnection: _closeAfterFlush,
      );
    }
  }

  /// Subscribes to the external socket. A plain tunnel holds reads until the
  /// exposer has dialled the target ([markReady]); an HTTP tunnel reads up to
  /// one window ahead so it can answer the consumer even if the dial fails.
  void start() {
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort.
    }
    _sub = socket.listen(
      _onExternalData,
      onDone: () => close(notifyExposer: true, reason: 'external_closed'),
      onError: (Object _) =>
          close(notifyExposer: true, reason: 'external_error'),
      cancelOnError: false,
    );
    _syncPause();
  }

  /// The exposer connected to the target; start relaying external bytes.
  void markReady() {
    if (_closed || _ready) return;
    _ready = true;
    _flushStdin();
  }

  void _onExternalData(Uint8List raw) {
    if (_closed || _closing) return;
    final relay = _relay;
    if (relay != null) {
      relay.addFromClient(raw);
    } else {
      _queueToExposer(raw);
    }
  }

  /// Queues [data] for the exposer, in frame-sized chunks.
  void _queueToExposer(Uint8List data) {
    var offset = 0;
    while (offset < data.length) {
      final end = (offset + FrameCodec.maxDataPayload).clamp(0, data.length);
      _pendingStdin.add(Uint8List.sublistView(data, offset, end));
      _pendingBytes += end - offset;
      offset = end;
    }
    _flushStdin();
  }

  void _flushStdin() {
    if (_ready && !_closing) {
      while (_pendingStdin.isNotEmpty &&
          _stdinCredit >= _pendingStdin.first.length) {
        final chunk = _pendingStdin.removeAt(0);
        _stdinCredit -= chunk.length;
        _pendingBytes -= chunk.length;
        exposer.connection.send(
          DataFrame(opcode: DataOpcode.stdin, channel: channel, payload: chunk),
        );
      }
    }
    _syncPause();
  }

  /// Applies TCP backpressure to the external read: paused while bytes wait
  /// for exposer credit (or, before the dial completes, past one window), or
  /// while the relay's own output to the consumer is backed up.
  void _syncPause() {
    final sub = _sub;
    if (sub == null) return;
    final bool waitingForExposer;
    if (_relay == null) {
      waitingForExposer = !_ready || _pendingStdin.isNotEmpty;
    } else {
      waitingForExposer = _ready
          ? _pendingStdin.isNotEmpty
          : _pendingBytes >= Channel.defaultWindow;
    }
    final want = waitingForExposer || _outBacklog >= Channel.defaultWindow;
    if (want && !sub.isPaused) {
      sub.pause();
    } else if (!want && sub.isPaused) {
      sub.resume();
    }
  }

  /// The exposer granted more stdin credit; flush queued external bytes.
  void onStdinWindow(int credit) {
    if (_closed) return;
    _stdinCredit += credit;
    _flushStdin();
  }

  /// Writes [bytes] to the consumer in order, counting them as backlog until
  /// the OS accepts them.
  void _writeToExternal(Uint8List bytes) {
    if (bytes.isEmpty) return;
    _outBacklog += bytes.length;
    _syncPause();
    _writeChain = _writeChain
        .then((_) async {
          if (_closed) return;
          socket.add(bytes);
          await socket.flush();
          _outBacklog -= bytes.length;
          _syncPause();
        })
        .catchError((Object _) {
          close(notifyExposer: true, reason: 'external_error');
        });
  }

  /// Relays a stdout frame from the exposer to the external socket (through
  /// the relay for an HTTP tunnel), then grants fresh stdout credit once the
  /// bytes have been accepted by the OS.
  void onExposerData(DataFrame frame) {
    if (_closed || frame.opcode != DataOpcode.stdout) return;
    if (frame.compressed) {
      // Tunnels never agree on compression, and the consumer is a plain TCP
      // client: it would get the compressed bytes as if they were the data.
      close(notifyExposer: true, reason: 'protocol_error');
      return;
    }
    final payload = frame.payload;
    final relay = _relay;
    if (relay != null) {
      relay.addFromUpstream(payload);
    } else {
      _writeToExternal(payload);
    }
    _writeChain = _writeChain
        .then((_) {
          if (_closed) return;
          exposer.connection.send(
            ControlFrame(
              ChannelWindow(
                channel: channel,
                stream: 'stdout',
                credit: payload.length,
              ),
            ),
          );
        })
        .catchError((Object _) {
          close(notifyExposer: true, reason: 'external_error');
        });
  }

  /// The exposer's side ended (the target closed, or the dial failed). An HTTP
  /// relay may still owe the consumer a `502` (or a stale copy); everything
  /// already queued for the consumer is flushed before the socket closes.
  void onExposerClosed(String reason) {
    if (_closed) return;
    final relay = _relay;
    if (relay == null) {
      close(notifyExposer: false, reason: reason);
      return;
    }
    relay.closeUpstream();
    _closeAfterFlush(notifyExposer: false);
  }

  /// Closes once every byte queued for the consumer has been written.
  void _closeAfterFlush({bool notifyExposer = true}) {
    if (_closed || _closing) return;
    _closing = true;
    _pendingStdin.clear();
    _pendingBytes = 0;
    _writeChain = _writeChain.whenComplete(
      () => close(notifyExposer: notifyExposer, reason: 'http_closed'),
    );
  }

  /// Tears down the link. When [notifyExposer] is set and the exposer is still
  /// connected, sends a `channel.close` so its bridge drops the target socket.
  void close({required bool notifyExposer, String reason = 'normal'}) {
    if (_closed) return;
    _closed = true;
    _relay?.dispose();
    unawaited(_sub?.cancel());
    _sub = null;
    socket.destroy();
    if (notifyExposer) {
      exposer.connection.send(
        ControlFrame(ChannelClose(channel: channel, reason: reason)),
      );
    }
    onClosed(this);
  }
}

/// How an HTTP tunnel's link relays: its cache, timeouts and request rewrite.
typedef _HttpLinkConfig = ({
  HttpCache? cache,
  HttpRelayTimeouts timeouts,
  List<HeaderField> Function(HttpRequestHead head) rewrite,
});
