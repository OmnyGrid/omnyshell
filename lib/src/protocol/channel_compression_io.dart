import 'dart:io';
import 'dart:typed_data';

import '../shared/errors/error_codes.dart';
import '../shared/errors/omnyshell_exception.dart';

/// Whether this platform can compress and decompress payloads. A client asks
/// for compression only when it can.
const bool payloadCompressionSupported = true;

/// Level 4 (as file transfers use): close to the default level's ratio, for
/// clearly less CPU.
final ZLibCodec _codec = ZLibCodec(level: 4, raw: true);

/// Compresses [payload] into an independent raw DEFLATE stream.
Uint8List deflatePayload(Uint8List payload) {
  final compressed = _codec.encoder.convert(payload);
  return compressed is Uint8List ? compressed : Uint8List.fromList(compressed);
}

/// Decompresses a [payload] made by [deflatePayload].
///
/// Throws [ProtocolException] when it is corrupt, or once it exceeds
/// [maxLength]: DEFLATE can shrink data a thousandfold, so a small frame could
/// otherwise claim a lot of memory.
Uint8List inflatePayload(Uint8List payload, {required int maxLength}) {
  final filter = RawZLibFilter.inflateFilter(raw: true);
  final out = BytesBuilder(copy: false);
  try {
    filter.process(payload, 0, payload.length);
    // The filter hands out its output in small blocks, so the limit is checked
    // long before a huge result has been produced.
    for (
      var block = filter.processed(end: true);
      block != null;
      block = filter.processed(end: true)
    ) {
      out.add(block);
      if (out.length > maxLength) {
        throw ProtocolException(
          'Compressed payload expands beyond $maxLength bytes',
          code: ErrorCodes.malformedFrame,
        );
      }
    }
  } on FormatException catch (e) {
    throw ProtocolException(
      'Corrupt compressed payload: ${e.message}',
      code: ErrorCodes.malformedFrame,
    );
  }
  return out.takeBytes();
}
