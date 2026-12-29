/// Compression of session output, one data-frame payload at a time.
///
/// Only the channels that gain from it are compressed (see
/// [negotiateOutputCompression]). Each payload is its uncompressed length and
/// an independent raw DEFLATE stream, so a connection keeps no compression
/// state between frames and any frame can be sent as is;
/// `DataFrame.compressed` tells which were not.
library;

import 'dart:typed_data';

import '../domain/entities/session.dart';
import 'channel_compression_io.dart'
    if (dart.library.js_interop) 'channel_compression_web.dart';

export 'channel_compression_io.dart'
    if (dart.library.js_interop) 'channel_compression_web.dart';

/// The only compression there is so far, as named in the `compression` field of
/// the session-open messages: raw DEFLATE per payload.
const String kDeflateCompression = 'deflate';

/// The compression to use for the output of a [mode] session whose peer asked
/// for [requested], or `null` for none.
///
/// The Hub and the node both apply it, so neither depends on the client asking
/// sensibly: transfers and drives already gzip their own data, and compressing
/// it again only costs CPU. An unknown name reads as none, which leaves room
/// for other algorithms.
String? negotiateOutputCompression(String? requested, SessionMode mode) =>
    switch (mode) {
      SessionMode.shell || SessionMode.exec
          when requested == kDeflateCompression =>
        kDeflateCompression,
      _ => null,
    };

/// Chooses which payloads of one channel are worth compressing.
///
/// Used by `Channel` for its outbound stdout/stderr once compression was
/// agreed on. Output that does not shrink (`cat photo.jpg`, `tar cz`) is mostly
/// sent as is after a few attempts, so it costs almost no CPU.
class PayloadCompressor {
  /// Payloads below this many bytes are never compressed: a prompt or an echoed
  /// key gains nothing.
  static const int minBytes = 256;

  /// How many payloads in a row may shrink by less than 10% before pausing.
  static const int maxPoorResults = 4;

  /// How many payloads are sent as is before trying again, since the output may
  /// have changed to something compressible.
  static const int pausedPayloads = 16;

  int _poorResults = 0;
  int _pausedLeft = 0;

  /// Returns [payload] compressed, or `null` to send it as is.
  Uint8List? compress(Uint8List payload) {
    if (payload.length < minBytes) return null;
    if (_pausedLeft > 0) {
      _pausedLeft--;
      return null;
    }
    final compressed = deflatePayload(payload);
    if (compressed.length * 10 <= payload.length * 9) {
      _poorResults = 0;
    } else if (++_poorResults >= maxPoorResults) {
      _pausedLeft = pausedPayloads;
      // One more poor result after the pause is enough to pause again.
      _poorResults = maxPoorResults - 1;
    }
    return compressed.length < payload.length ? compressed : null;
  }
}
