import 'dart:io';
import 'dart:typed_data';

import '../shared/errors/error_codes.dart';
import '../shared/errors/omnyshell_exception.dart';
import '../shared/utils/bytes.dart';

/// Whether this platform can compress and decompress payloads. A client asks
/// for compression only when it can.
const bool payloadCompressionSupported = true;

/// Level 4 (as file transfers use): close to the default level's ratio, for
/// clearly less CPU.
final ZLibCodec _codec = ZLibCodec(level: 4, raw: true);

/// The size of the uncompressed length (uint32) in front of the DEFLATE data.
///
/// `dart:io` accepts a DEFLATE stream that ends early and returns what it got,
/// so without the length a cut-off payload would pass as shorter output.
const int _lengthPrefixSize = 4;

/// Compresses [payload]: its length, then an independent raw DEFLATE stream.
Uint8List deflatePayload(Uint8List payload) {
  final deflated = _codec.encoder.convert(payload);
  final out = Uint8List(_lengthPrefixSize + deflated.length);
  Bytes.writeUint32(out, 0, payload.length);
  out.setRange(_lengthPrefixSize, out.length, deflated);
  return out;
}

/// Decompresses a [payload] made by [deflatePayload].
///
/// Throws [ProtocolException] when it is corrupt, does not hold exactly the
/// length it states, or states more than [maxLength]: DEFLATE can shrink data a
/// thousandfold, so a small frame could otherwise claim a lot of memory.
Uint8List inflatePayload(Uint8List payload, {required int maxLength}) {
  if (payload.length < _lengthPrefixSize) {
    throw _corrupt('shorter than its length field');
  }
  final length = Bytes.readUint32(payload, 0);
  if (length > maxLength) {
    throw _corrupt('it expands to $length bytes, more than $maxLength');
  }
  final filter = RawZLibFilter.inflateFilter(raw: true);
  final out = BytesBuilder(copy: false);
  try {
    filter.process(payload, _lengthPrefixSize, payload.length);
    // The filter hands out its output in small blocks, so data that exceeds
    // the stated length is caught long before a huge result was produced.
    for (
      var block = filter.processed(end: true);
      block != null && out.length <= length;
      block = filter.processed(end: true)
    ) {
      out.add(block);
    }
  } on FormatException catch (e) {
    throw _corrupt(e.message);
  }
  if (out.length != length) {
    throw _corrupt('it does not hold the $length bytes it states');
  }
  return out.takeBytes();
}

/// The error [inflatePayload] reports for a payload it cannot trust.
ProtocolException _corrupt(String detail) => ProtocolException(
  'Corrupt compressed payload: $detail',
  code: ErrorCodes.malformedFrame,
);
