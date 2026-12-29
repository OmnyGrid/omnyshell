@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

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

  group('inflatePayload', () {
    test('restores what deflatePayload made', () {
      for (final data in [_text(limit), _noise(limit), _text(1)]) {
        expect(inflatePayload(deflatePayload(data), maxLength: limit), data);
      }
    });

    /// [data] deflated behind a length field that states [length].
    Uint8List stating(int length, List<int> data) {
      final deflated = ZLibCodec(raw: true).encode(data);
      final out = Uint8List(4 + deflated.length);
      ByteData.sublistView(out).setUint32(0, length);
      out.setAll(4, deflated);
      return out;
    }

    void refuses(Uint8List payload, {String? reason}) => expect(
      () => inflatePayload(payload, maxLength: limit),
      throwsA(isA<ProtocolException>()),
      reason: reason,
    );

    test('refuses a payload that expands beyond the limit', () {
      final zeros = Uint8List(32 * 1024 * 1024);
      final honest = stating(zeros.length, zeros);
      expect(honest.length, lessThan(limit));
      refuses(honest, reason: 'states its size');
      refuses(stating(limit, zeros), reason: 'understates its size');
    });

    test('refuses a payload cut off at any point', () {
      // dart:io alone would return the part that did arrive.
      final whole = deflatePayload(_text(20000));
      for (final keep in [0, 3, 4, 5, whole.length ~/ 2]) {
        refuses(Uint8List.sublistView(whole, 0, keep), reason: '$keep bytes');
      }
    });

    test('refuses a payload that holds less than it states', () {
      refuses(stating(101, _text(100)));
    });

    test('reports corrupt data', () {
      final corrupt = Uint8List.fromList([0, 0, 1, 0, ..._noise(500)]);
      refuses(corrupt);
    });
  });

  group('PayloadCompressor', () {
    test('compresses text, but not a small payload', () {
      final compressor = PayloadCompressor();
      expect(compressor.compress(_text(4096))!.length, lessThan(400));
      expect(
        compressor.compress(_text(PayloadCompressor.minBytes - 1)),
        isNull,
      );
    });

    test('pauses on output that does not shrink, then tries again', () {
      final compressor = PayloadCompressor();
      for (var i = 0; i < PayloadCompressor.maxPoorResults; i++) {
        expect(compressor.compress(_noise(4096)), isNull);
      }
      // Paused: even text goes as is, until the pause is over.
      for (var i = 0; i < PayloadCompressor.pausedPayloads; i++) {
        expect(compressor.compress(_text(4096)), isNull, reason: 'payload $i');
      }
      expect(compressor.compress(_text(4096)), isNotNull);
      // That good result cleared the count: one poor result does not pause.
      expect(compressor.compress(_noise(4096)), isNull);
      expect(compressor.compress(_text(4096)), isNotNull);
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
      final receiver = Channel(1, (_) {});
      final sender = Channel(1, (f) => receiver.deliverData(f as DataFrame))
        ..enableOutputCompression();
      final parts = [_text(9000), _text(10), _noise(5000), _text(9000)];
      parts.forEach(sender.sendStdout);
      final received = receiver.stdout.expand((b) => b).toList();
      await receiver.close();
      expect(await received, parts.expand((b) => b).toList());
    });

    test('a corrupt payload ends the session, saying why', () async {
      final sent = <OmnyShellFrame>[];
      final channel = Channel(5, sent.add);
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
