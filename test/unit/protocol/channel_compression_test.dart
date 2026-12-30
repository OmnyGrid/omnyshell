@TestOn('vm')
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:omnyhub/omnyhub_compression.dart' show PayloadCompression;
import 'package:omnyshell/omnyshell.dart';
import 'package:omnyshell/src/application/client/remote_session.dart';
import 'package:omnyshell/src/protocol/channel_compression.dart';
import 'package:test/test.dart';

/// [length] bytes of repetitive text, like command output.
Uint8List _text(int length) => Uint8List.fromList(
  List.generate(length, (i) => 'line of output 0123\n'.codeUnitAt(i % 20)),
);

/// [length] bytes that do not compress.
Uint8List _noise(int length) {
  final random = Random(7);
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}

void main() {
  const limit = FrameCodec.maxDataPayload;

  group('negotiateOutputCompression', () {
    test('accepts deflate for shell and exec only', () {
      for (final mode in SessionMode.values) {
        expect(
          negotiateOutputCompression('deflate', mode),
          mode == SessionMode.shell || mode == SessionMode.exec
              ? 'deflate'
              : isNull,
          reason: mode.name,
        );
      }
    });

    test('reads no request, or an unknown algorithm, as none', () {
      expect(negotiateOutputCompression(null, SessionMode.exec), isNull);
      expect(negotiateOutputCompression('zstd', SessionMode.exec), isNull);
    });
  });

  group('frame flag', () {
    final codec = FrameCodec.standard();

    test('is the high bit of the opcode byte and survives a round trip', () {
      for (final compressed in [false, true]) {
        final bytes = codec.encodeData(
          DataFrame(
            opcode: DataOpcode.stderr,
            channel: 9,
            payload: Uint8List(3),
            compressed: compressed,
          ),
        );
        expect(bytes[1], compressed ? 0x83 : 0x03);
        final decoded = codec.decodeData(bytes);
        expect(decoded.compressed, compressed);
        expect(decoded.opcode, DataOpcode.stderr);
      }
    });
  });

  group('session messages', () {
    const deflate = 'deflate';
    // Each message with the field and without it, plus how to decode it.
    final cases =
        <
          String,
          (
            ControlMessage,
            ControlMessage,
            String? Function(Map<String, dynamic>),
          )
        >{
          'SessionOpen': (
            const SessionOpen(
              channel: 1,
              nodeId: 'n',
              mode: SessionMode.exec,
              compression: deflate,
            ),
            const SessionOpen(channel: 1, nodeId: 'n', mode: SessionMode.exec),
            (d) => SessionOpen.fromJson(1, d).compression,
          ),
          'NodeSessionOpen': (
            const NodeSessionOpen(
              channel: 1,
              sessionId: 's',
              principal: 'p',
              mode: SessionMode.exec,
              compression: deflate,
            ),
            const NodeSessionOpen(
              channel: 1,
              sessionId: 's',
              principal: 'p',
              mode: SessionMode.exec,
            ),
            (d) => NodeSessionOpen.fromJson(1, d).compression,
          ),
          'NodeSessionOpened': (
            const NodeSessionOpened(
              channel: 1,
              sessionId: 's',
              compression: deflate,
            ),
            const NodeSessionOpened(channel: 1, sessionId: 's'),
            (d) => NodeSessionOpened.fromJson(1, d).compression,
          ),
          'SessionOpened': (
            const SessionOpened(
              channel: 1,
              sessionId: 's',
              compression: deflate,
            ),
            const SessionOpened(channel: 1, sessionId: 's'),
            (d) => SessionOpened.fromJson(1, d).compression,
          ),
        };
    cases.forEach((name, c) {
      final (withField, without, decode) = c;
      test('$name carries compression only when set', () {
        expect(decode(withField.toJson()), deflate);
        expect(without.toJson(), isNot(contains('compression')));
        expect(decode(without.toJson()), isNull);
      });
    });
  });

  group('Channel', () {
    test('compresses output, never input, and only once enabled', () {
      final sent = <DataFrame>[];
      final channel = Channel(1, (f) => sent.add(f as DataFrame));
      channel.sendStdout(_text(4096));
      channel.enableOutputCompression();
      channel
        ..sendStdout(_text(4096))
        ..sendStderr(_text(4096))
        ..sendStdin(_text(4096));
      expect(sent.map((f) => f.compressed), [false, true, true, false]);
    });

    test('counts credit and queued bytes uncompressed', () {
      final sent = <DataFrame>[];
      final channel = Channel(1, (f) => sent.add(f as DataFrame))
        ..enableOutputCompression();
      // One frame more than the window holds. If the few compressed bytes were
      // charged instead, all of it would go out at once.
      channel.sendStdout(_text(Channel.defaultWindow + limit));
      expect(sent, hasLength(Channel.defaultWindow ~/ limit));
      expect(channel.queuedBytes, limit);
      channel.grantCredit(limit - 1);
      expect(channel.queuedBytes, limit);
      channel.grantCredit(1);
      expect(channel.queuedBytes, 0);
    });

    test('delivers compressed and plain frames in order', () async {
      final receiver = Channel(1, (_) {})..acceptCompressedOutput();
      final sender = Channel(1, (f) => receiver.deliverData(f as DataFrame))
        ..enableOutputCompression();
      final parts = [_text(9000), _text(10), _noise(5000), _text(9000)];
      parts.forEach(sender.sendStdout);
      final received = receiver.stdout.expand((b) => b).toList();
      await receiver.close();
      expect(await received, parts.expand((b) => b).toList());
    });

    test('delivers each frame to its own stream', () async {
      final channel = Channel(1, (_) {})..acceptCompressedOutput();
      // A different text each, so that a mix-up cannot go unnoticed.
      for (final (opcode, text, compressed) in [
        (DataOpcode.stdin, 'typed', false),
        (DataOpcode.stdout, 'output', true),
        (DataOpcode.stderr, 'error', true),
      ]) {
        final bytes = utf8.encode(text);
        channel.deliverData(
          DataFrame(
            opcode: opcode,
            channel: 1,
            payload: compressed ? PayloadCompression.compress(bytes) : bytes,
            compressed: compressed,
          ),
        );
      }
      final received = Future.wait([
        for (final stream in [channel.stdin, channel.stdout, channel.stderr])
          stream.cast<List<int>>().transform(utf8.decoder).join(),
      ]);
      await channel.close();
      expect(await received, ['typed', 'output', 'error']);
    });

    test('accepts a full frame, but none that expands beyond one', () async {
      for (final (size, accepted) in [(limit, true), (limit + 1, false)]) {
        final sent = <OmnyShellFrame>[];
        final channel = Channel(1, sent.add)
          ..acceptCompressedOutput()
          ..deliverData(
            DataFrame(
              opcode: DataOpcode.stdout,
              channel: 1,
              payload: PayloadCompression.compress(_text(size)),
              compressed: true,
            ),
          );
        final received = channel.stdout.expand((b) => b).length;
        await channel.close();
        expect(await received, accepted ? size : 0);
        expect(
          sent.whereType<ControlFrame>().map((frame) => frame.message),
          accepted ? isEmpty : [isA<ChannelClose>()],
        );
      }
    });

    test('sends what does not shrink as it is', () {
      final sent = <DataFrame>[];
      final noise = _noise(4096);
      Channel(1, (f) => sent.add(f as DataFrame))
        ..enableOutputCompression()
        ..sendStdout(noise);
      expect(sent.single.compressed, isFalse);
      expect(sent.single.payload, noise);
    });

    test('a session knows whether its output is compressed', () async {
      for (final agreed in [null, 'deflate']) {
        final channel = Channel(1, (_) {});
        final session = RemoteSession(channel, SessionMode.exec);
        expect(session.outputCompressed, isFalse, reason: 'not open yet');
        channel.deliverControl(
          SessionOpened(channel: 1, sessionId: 's', compression: agreed),
        );
        await session.opened;
        expect(session.outputCompressed, agreed != null, reason: '$agreed');
        await channel.close();
      }
    });

    test('reads a frame as released versions send it', () async {
      // A whole stdout frame for channel 1, its payload made with Python's
      // zlib. The payload format is omnyhub's: if this fails, an omnyhub update
      // broke compatibility with released OmnyShell versions.
      final wire = Uint8List.fromList([
        0x01, 0x82, 0, 0, 0, 1, 0, 0, 0, 20, // header: compressed stdout
        0, 0, 0, 23, // uncompressed length
        0x78, 0x9c, // zlib header
        0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0xc8, 0x40, 0x27, 0x01, // DEFLATE
        0x68, 0x03, 0x08, 0xb1, // checksum
      ]);
      final channel = Channel(1, (_) {})
        ..acceptCompressedOutput()
        ..deliverData(FrameCodec.standard().decodeData(wire));
      final output = channel.stdout.expand((b) => b).toList();
      await channel.close();
      expect(utf8.decode(await output), 'hello hello hello hello');
    });

    test(
      'refuses compression it did not ask for, and always on stdin',
      () async {
        // Valid payloads, so that only the agreement can be the reason.
        final payload = PayloadCompression.compress(_text(1000));
        for (final (opcode, asked) in [
          (DataOpcode.stdout, false),
          (DataOpcode.stderr, false),
          (DataOpcode.stdin, true),
        ]) {
          final sent = <OmnyShellFrame>[];
          final channel = Channel(1, sent.add);
          if (asked) channel.acceptCompressedOutput();
          channel.deliverData(
            DataFrame(
              opcode: opcode,
              channel: 1,
              payload: payload,
              compressed: true,
            ),
          );
          final close = sent.whereType<ControlFrame>().single.message;
          expect(close, isA<ChannelClose>(), reason: opcode.name);
          expect((close as ChannelClose).message, contains('Unexpected'));
          final received = Future.wait([
            channel.stdin.length,
            channel.stdout.length,
          ]);
          await channel.close();
          expect(await received, [0, 0], reason: opcode.name);
        }
      },
    );

    test('a corrupt payload ends the session, saying why', () async {
      final sent = <OmnyShellFrame>[];
      final channel = Channel(5, sent.add)..acceptCompressedOutput();
      final session = RemoteSession(channel, SessionMode.exec);
      session.opened.ignore();
      final stdout = session.stdout.expand((b) => b).toList();
      final stderr = session.stderr
          .cast<List<int>>()
          .transform(utf8.decoder)
          .join();
      DataFrame frame(Uint8List payload, {bool compressed = false}) =>
          DataFrame(
            opcode: DataOpcode.stdout,
            channel: 5,
            payload: payload,
            compressed: compressed,
          );
      channel
        ..deliverData(frame(_text(4)))
        ..deliverData(frame(_noise(500), compressed: true))
        // After a hole in the stream, nothing more may be delivered.
        ..deliverData(frame(_text(4)));

      expect(await session.exitCode, -1);
      expect(await stdout, _text(4));
      expect(await stderr, contains('session closed'));
      final close = sent.whereType<ControlFrame>().single.message;
      expect(close, isA<ChannelClose>());
      expect((close as ChannelClose).reason, 'error');
    });
  });
}
