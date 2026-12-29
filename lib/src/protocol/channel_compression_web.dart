import 'dart:typed_data';

import '../shared/errors/omnyshell_exception.dart';

/// The browser build has no synchronous DEFLATE, so web clients never ask for
/// compression and their sessions run uncompressed.
const bool payloadCompressionSupported = false;

/// Unsupported on the web; never reached, as nothing there is compressed.
Uint8List deflatePayload(Uint8List payload) =>
    throw UnsupportedError('Payload compression is not available on the web');

/// Unsupported on the web: a compressed payload here is a peer's mistake, since
/// this client did not ask for it.
Uint8List inflatePayload(Uint8List payload, {required int maxLength}) =>
    throw const ProtocolException('Unexpected compressed payload');
