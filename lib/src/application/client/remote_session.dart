import 'dart:async';
import 'dart:typed_data';

import '../../domain/backend/shell_family.dart';
import '../../domain/entities/session.dart';
import '../../domain/value_objects/session_id.dart';
import '../../protocol/channel.dart';
import '../../protocol/control_message.dart';
import '../../shared/errors/omnyshell_exception.dart';
import 'shell_session_port.dart';

/// A client-side handle to one open session on a node.
///
/// Wraps the session's [Channel]: writes go to the remote stdin, [stdout] and
/// [stderr] stream the remote output in real time, and [exitCode] completes
/// when the remote process exits. Control helpers ([resize], [interrupt],
/// [sendSignal], [sendEof]) issue the matching protocol messages.
class RemoteSession implements ShellSessionPort {
  /// Exec or interactive shell.
  final SessionMode mode;

  final Channel _channel;
  final Completer<void> _opened = Completer<void>();
  final Completer<int> _exit = Completer<int>();
  final Completer<DetachOutcome> _detached = Completer<DetachOutcome>();
  late final StreamSubscription<ControlMessage> _controlSub;
  SessionId? _id;
  DetachOutcome? _detachOutcome;
  bool _resumedInAltScreen = false;
  ShellFamily _shellFamily = ShellFamily.posix;
  bool _outputCompressed = false;

  /// Creates a remote-session handle over the given channel.
  RemoteSession(this._channel, this.mode) {
    _controlSub = _channel.control.listen(_onControl);
  }

  /// The session id (available once [opened] completes).
  @override
  SessionId? get id => _id;

  /// The command-language family of the remote shell (available once [opened]
  /// completes; `posix` until then and for older nodes). The interactive host
  /// uses it to pick the matching `ShellDialect`.
  @override
  ShellFamily get shellFamily => _shellFamily;

  /// Whether this session was detached (by this client's [detach], or from
  /// another connection) rather than closed/exited.
  @override
  bool get wasDetached => _detachOutcome != null;

  /// The detach result if the session was detached, else `null`. Carries the
  /// short id to resume with — useful when the detach was triggered externally.
  DetachOutcome? get detachOutcome => _detachOutcome;

  /// Whether this (resumed) session opened inside a full-screen program's
  /// alternate screen. When true, the host should attach in passthrough and not
  /// prime a prompt (the replayed output repaints the program; its already-
  /// queued completion marker restores the prompt when it exits).
  bool get resumedInAltScreen => _resumedInAltScreen;

  /// Whether the node may send this session's output compressed (available once
  /// [opened] completes). Informational: [stdout] and [stderr] are always
  /// decompressed.
  bool get outputCompressed => _outputCompressed;

  /// Completes once the node confirms the session is open, or completes with a
  /// [SessionRejectedException] if it was refused.
  Future<void> get opened => _opened.future;

  /// Remote standard output bytes, streamed live.
  @override
  Stream<Uint8List> get stdout => _channel.stdout;

  /// Remote standard error bytes, streamed live.
  @override
  Stream<Uint8List> get stderr => _channel.stderr;

  /// Completes with the remote process exit code (or `-1` if the session closed
  /// without a clean exit).
  @override
  Future<int> get exitCode => _exit.future;

  /// Writes [data] to the remote standard input.
  ///
  /// When [onFlushed] is supplied it reports the cumulative bytes of [data] put
  /// on the wire as send credit allows — see [Channel.sendStdin].
  @override
  void writeStdin(List<int> data, {void Function(int sentSoFar)? onFlushed}) =>
      _channel.sendStdin(data, onFlushed: onFlushed);

  /// Bytes queued locally awaiting send credit (for transfer backpressure).
  int get queuedBytes => _channel.queuedBytes;

  /// Grants the peer [credit] more bytes of send window (transfer flow control).
  @override
  void grantWindow(int credit) => _channel.sendControl(
    ChannelWindow(channel: _channel.id, stream: 'stdout', credit: credit),
  );

  /// Signals end-of-input on the remote standard input.
  void sendEof() =>
      _channel.sendControl(ChannelEof(channel: _channel.id, stream: 'stdin'));

  /// Resizes the remote terminal.
  @override
  void resize({required int cols, required int rows}) => _channel.sendControl(
    ChannelResize(channel: _channel.id, cols: cols, rows: rows),
  );

  /// Sends `SIGINT` to the remote process (Ctrl+C).
  @override
  void interrupt() => sendSignal('SIGINT');

  /// Sends the named POSIX [signal] to the remote process.
  void sendSignal(String signal) =>
      _channel.sendControl(ChannelSignal(channel: _channel.id, signal: signal));

  /// Detaches this session: asks the node to keep the PTY, shell and child
  /// processes running while the client disconnects. Completes with the detached
  /// session's id and short handle once the node confirms.
  ///
  /// Unlike [close], this never terminates the remote shell. After it completes
  /// the caller should drop the connection (without calling [close]).
  @override
  Future<DetachOutcome> detach({Duration? timeout}) {
    _channel.sendControl(
      SessionDetachRequest(
        channel: _channel.id,
        timeoutSeconds: timeout?.inSeconds,
      ),
    );
    return _detached.future;
  }

  void _onControl(ControlMessage message) {
    switch (message) {
      case final SessionOpened opened:
        _id = SessionId(opened.sessionId);
        _resumedInAltScreen = opened.altScreen;
        _shellFamily = ShellFamily.fromWire(opened.shell);
        _outputCompressed = opened.compression != null;
        if (!_opened.isCompleted) _opened.complete();
      case final SessionRejected rejected:
        if (!_opened.isCompleted) {
          _opened.completeError(
            SessionRejectedException(rejected.message, code: rejected.reason),
          );
        }
      case final SessionDetached detached:
        final outcome = DetachOutcome(
          sessionId: detached.sessionId,
          shortId: detached.shortId,
          expiresAt: detached.expiresAt,
        );
        _detachOutcome = outcome;
        if (!_detached.isCompleted) _detached.complete(outcome);
        // The session lives on at the node; tear down our local side without a
        // ChannelClose (which would kill the shell).
        if (!_exit.isCompleted) _exit.complete(0);
        unawaited(_controlSub.cancel());
        unawaited(_channel.close());
      case final ChannelExit exit:
        if (!_exit.isCompleted) _exit.complete(exit.exitCode);
      case final ChannelClose _:
        _completeClosed();
      default:
        break;
    }
  }

  void _completeClosed() {
    if (!_opened.isCompleted) {
      _opened.completeError(
        const SessionRejectedException('Session closed before opening'),
      );
    }
    if (!_exit.isCompleted) _exit.complete(-1);
    // The node finished and closed its side: end our output streams so consumers
    // (e.g. `execute`) observe completion. Already-buffered output is delivered
    // before the streams close.
    unawaited(_controlSub.cancel());
    unawaited(_channel.close());
  }

  /// Closes the session, asking the node to terminate the process.
  @override
  Future<void> close() async {
    _channel.sendControl(
      ChannelClose(channel: _channel.id, reason: 'client_closed'),
    );
    await _controlSub.cancel();
    if (!_exit.isCompleted) _exit.complete(-1);
    await _channel.close();
  }
}

/// The result of [RemoteSession.detach]: the detached session's identifiers and
/// optional expiry, used to print the resume hint.
class DetachOutcome {
  /// The full session id.
  final String sessionId;

  /// The short, display-only handle used to resume/kill the session.
  final String shortId;

  /// When the session expires, or `null` for indefinite.
  final DateTime? expiresAt;

  /// Creates a detach outcome.
  const DetachOutcome({
    required this.sessionId,
    required this.shortId,
    this.expiresAt,
  });
}
