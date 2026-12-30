/// Which sessions have their output compressed.
///
/// The compression itself, one data-frame payload at a time, is omnyhub's
/// [PayloadCompression]; `DataFrame.compressed` tells which payloads are.
library;

import 'package:omnyhub/omnyhub_compression.dart';

import '../domain/entities/session.dart';

/// The compression to use for the output of a [mode] session whose peer asked
/// for [requested], or `null` for none. Both are names as in the `compression`
/// field of the session-open messages.
///
/// The Hub and the node both apply it, so neither depends on the client asking
/// sensibly: transfers and drives already gzip their own data, and compressing
/// it again only costs CPU. An unknown name reads as none, which leaves room
/// for other algorithms.
String? negotiateOutputCompression(String? requested, SessionMode mode) =>
    switch (mode) {
      SessionMode.shell || SessionMode.exec
          when requested == PayloadCompression.deflate =>
        PayloadCompression.deflate,
      _ => null,
    };
