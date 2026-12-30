@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:omnyhub/omnyhub_compression.dart' show PayloadCompression;
import 'package:omnyshell/omnyshell_client.dart';
import 'package:omnyshell/omnyshell_hub.dart'
    show HubBroker, HubConfig, PortRange, TokenAuthenticator;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/fake_shell_backend.dart';
import '../support/harness.dart';

const _timeout = Duration(seconds: 20);

/// Forwards every connection to [port] and counts the bytes sent to it. The
/// traffic is TLS, whose size follows what the peer handed to it.
class _CountingProxy {
  _CountingProxy._(this._server);

  final ServerSocket _server;

  /// Bytes sent by the connecting side to the Hub.
  int toHub = 0;

  Uri get uri => Uri.parse('wss://127.0.0.1:${_server.port}');

  static Future<_CountingProxy> start(int port) async {
    final proxy = _CountingProxy._(await ServerSocket.bind('127.0.0.1', 0));
    addTearDown(proxy._server.close);
    proxy._server.listen((peer) async {
      final hub = await Socket.connect('127.0.0.1', port);
      addTearDown(peer.destroy);
      addTearDown(hub.destroy);
      peer.listen(
        (data) {
          proxy.toHub += data.length;
          hub.add(data);
        },
        onDone: hub.destroy,
        onError: (Object _) => hub.destroy(),
      );
      hub.listen(
        peer.add,
        onDone: peer.destroy,
        onError: (Object _) => peer.destroy(),
      );
    });
    return proxy;
  }
}

/// A client connection that records the data frames received and asks for
/// compression on *every* session, whatever its mode, as a client that does not
/// know better might.
class _GreedyConnection implements OmnyShellConnection {
  _GreedyConnection(this._inner, {this.compressSentData = false});

  final OmnyShellConnection _inner;

  /// Also sends its own data compressed, which nothing ever allows.
  final bool compressSentData;
  final List<DataFrame> received = [];

  /// The reasons of the channels that the Hub closed.
  final List<String?> closeReasons = [];

  @override
  late final Stream<OmnyShellFrame> incoming = _inner.incoming.map((frame) {
    if (frame is DataFrame) received.add(frame);
    if (frame case ControlFrame(message: final ChannelClose close)) {
      closeReasons.add(close.reason);
    }
    return frame;
  });

  @override
  void send(OmnyShellFrame frame) => _inner.send(switch (frame) {
    ControlFrame(message: final SessionOpen open) => ControlFrame(
      SessionOpen(
        channel: open.channel,
        nodeId: open.nodeId,
        mode: open.mode,
        command: open.command,
        args: open.args,
        env: open.env,
        cwd: open.cwd,
        pty: open.pty,
        resumeSessionId: open.resumeSessionId,
        shellFamily: open.shellFamily,
        compression: 'deflate',
      ),
    ),
    final DataFrame data when compressSentData => DataFrame(
      opcode: data.opcode,
      channel: data.channel,
      payload: PayloadCompression.compress(data.payload),
      compressed: true,
    ),
    _ => frame,
  });

  @override
  bool get isOpen => _inner.isOpen;

  @override
  Future<void> get done => _inner.done;

  @override
  Future<void> close([int? code, String? reason]) => _inner.close(code, reason);
}

Future<String> _collect(Stream<List<int>> stream) =>
    stream.cast<List<int>>().transform(utf8.decoder).join().timeout(_timeout);

void main() {
  // Text shaped like command output: repetitive, but not a single byte run.
  // Larger than the 256 KiB send window, so it only arrives whole if credit is
  // counted the same way on both ends.
  final output = [
    for (var i = 0; i < 12000; i++)
      '-rw-r--r--  1 deploy staff ${i * 37 % 9973} Dec 28 10:15 file_$i.log\n',
  ].join();

  test('the sample output is larger than the send window', () {
    expect(output.length, greaterThan(2 * Channel.defaultWindow));
  });

  test('compression is on unless it is turned off', () {
    final authenticator = TokenAuthenticator(const {});
    expect(
      HubConfig(
        authenticator: authenticator,
        securityContext: hubSecurityContext(),
      ).compression,
      isTrue,
    );
    expect(
      HubBroker(
        authenticator: authenticator,
        authorizer: RoleBasedAuthorizer(),
      ).compression,
      isTrue,
    );
    expect(
      ClientConfig(
        hubUri: Uri.parse('wss://hub.invalid'),
        credentials: TokenCredentialProvider(principal: 'p', token: 't'),
      ).compression,
      isTrue,
    );
  });

  /// Runs a command whose output is [output] and checks that it arrives whole.
  /// Returns whether compression was agreed on, and the bytes the node sent.
  Future<({bool agreed, int bytes})> run({
    bool hub = true,
    bool client = true,
  }) async {
    final cluster = await TestCluster.start(compression: hub);
    addTearDown(cluster.dispose);
    final proxy = await _CountingProxy.start(cluster.hub.port);
    final backend = FakeShellBackend();
    await cluster.startNode(id: 'web-01', backend: backend, dial: proxy.uri);
    final runtime = await cluster.connectClient(compression: client);
    final before = proxy.toHub;
    final received = BytesBuilder();
    final errors = BytesBuilder();
    final done = runtime.executeStreaming(
      nodeId: 'web-01',
      command: 'ls',
      onStdout: received.add,
      onStderr: errors.add,
    );
    while (backend.sessions.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final shell = backend.sessions.single;
    final half = output.length ~/ 2;
    shell
      ..emitStdout(output.substring(0, half))
      ..emitStderr('warning: ' * 100)
      ..emitStdout(output.substring(half));
    await shell.complete(3);
    expect(await done.timeout(_timeout), 3);
    expect(utf8.decode(received.takeBytes()), output);
    expect(utf8.decode(errors.takeBytes()), 'warning: ' * 100);
    final bytes = proxy.toHub - before;

    final session = await runtime.openSession(nodeId: 'web-01', command: 'x');
    return (agreed: session.outputCompressed, bytes: bytes);
  }

  test(
    'command output is compressed only if Hub and client allow it',
    () async {
      final compressed = await run();
      final hubOff = await run(hub: false);
      final clientOff = await run(client: false);
      expect(compressed.agreed, isTrue);
      expect(hubOff.agreed, isFalse);
      expect(clientOff.agreed, isFalse);
      expect(hubOff.bytes, greaterThan(output.length));
      expect(clientOff.bytes, greaterThan(output.length));
      expect(compressed.bytes, lessThan(output.length ~/ 4));
    },
  );

  test('a shell stays compressed across detach and resume', () async {
    final cluster = await TestCluster.start();
    addTearDown(cluster.dispose);
    final backend = FakeShellBackend();
    await cluster.startNode(id: 'n1', backend: backend);
    late _GreedyConnection connection;
    final client = await cluster.connectClient(
      wrap: (inner) => connection = _GreedyConnection(inner),
    );

    final session = await client.openSession(
      nodeId: 'n1',
      mode: SessionMode.shell,
      pty: const PtySpec(term: 'xterm-256color', cols: 80, rows: 24),
    );
    expect(session.outputCompressed, isTrue);
    final live = _collect(session.stdout);
    final screenful = output.substring(0, 4000);
    backend.sessions.single.emitStdout(screenful);
    while (connection.received.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final outcome = await session.detach();
    expect(await live, screenful);

    connection.received.clear();
    final resumed = await client.resumeSession(
      nodeId: 'n1',
      sessionId: outcome.shortId,
    );
    expect(resumed.outputCompressed, isTrue);
    final replay = _collect(resumed.stdout);
    await backend.sessions.single.complete(0);
    expect(await replay, contains(screenful.substring(2000)));
    expect(connection.received.first.compressed, isTrue);
  });

  test('a client that compresses its input has the session ended', () async {
    final cluster = await TestCluster.start();
    addTearDown(cluster.dispose);
    final backend = FakeShellBackend();
    await cluster.startNode(id: 'web-01', backend: backend);
    final client = await cluster.connectClient(
      wrap: (inner) => _GreedyConnection(inner, compressSentData: true),
    );
    final session = await client.openSession(nodeId: 'web-01', command: 'cat');
    session.writeStdin(utf8.encode(output.substring(0, 1000)));
    expect(await session.exitCode.timeout(_timeout), -1);
  });

  test('a tunnel closes instead of relaying compressed bytes', () async {
    final cluster = await TestCluster.start(
      tunnelPortRange: PortRange(28960, 28969),
    );
    addTearDown(cluster.dispose);
    final target = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(target.close);
    target.listen((socket) => socket.write('secret ' * 100));
    // With a local tunnel the client is the one that sends the target's data.
    late _GreedyConnection connection;
    final client = await cluster.connectClient(
      wrap: (inner) =>
          connection = _GreedyConnection(inner, compressSentData: true),
    );
    final tunnel = await client.openTunnel(
      targetPort: target.port,
      local: true,
    );
    final consumer = await Socket.connect('127.0.0.1', tunnel.publicPort);
    addTearDown(consumer.destroy);
    expect(await consumer.expand((b) => b).toList().timeout(_timeout), isEmpty);
    // The sender is told why, so that it does not keep its end open.
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return connection.closeReasons.isEmpty;
    }).timeout(_timeout);
    expect(connection.closeReasons, ['protocol_error']);
  });

  test('a transfer is refused compression and still works', () async {
    final cluster = await TestCluster.start();
    addTearDown(cluster.dispose);
    await cluster.startNode(id: 'n1');
    late _GreedyConnection connection;
    final client = await cluster.connectClient(
      wrap: (inner) => connection = _GreedyConnection(inner),
    );
    final tmp = Directory.systemTemp.createTempSync('omnyshell_compression_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final random = Random(3);
    final bytes = List.generate(200 * 1024, (_) => random.nextInt(256));
    final source = File(p.join(tmp.path, 'a.bin'))..writeAsBytesSync(bytes);
    final dest = Directory(p.join(tmp.path, 'local'))..createSync();

    final result = await downloadPath(
      client: client,
      nodeId: 'n1',
      remotePath: source.path,
      localDest: dest.path,
    );
    expect(result.ok, isTrue);
    expect(File(p.join(dest.path, 'a.bin')).readAsBytesSync(), bytes);
    expect(connection.received, isNotEmpty);
    expect(connection.received.where((f) => f.compressed), isEmpty);
  });

  test('a drive session is refused compression', () async {
    final cluster = await TestCluster.start();
    addTearDown(cluster.dispose);
    await cluster.startNode(id: 'n1');
    late _GreedyConnection connection;
    final client = await cluster.connectClient(
      wrap: (inner) => connection = _GreedyConnection(inner),
    );
    final tmp = Directory.systemTemp.createTempSync('omnyshell_compression_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final local = Directory(p.join(tmp.path, 'src'))..createSync();
    File(p.join(local.path, 'big.txt')).writeAsStringSync(output);
    final remote = p.join(tmp.path, 'remote');

    final drives = await DriveManager.open(
      client,
      home: p.join(tmp.path, 'home'),
    );
    await drives.mountDirectory(
      localDir: local.path,
      nodeId: 'n1',
      remotePath: remote,
    );
    expect(File(p.join(remote, 'big.txt')).readAsStringSync(), output);
    expect(connection.received, isNotEmpty);
    expect(connection.received.where((f) => f.compressed), isEmpty);
  });
}
