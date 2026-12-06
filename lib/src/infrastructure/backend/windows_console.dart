/// Puts this process's Windows console in UTF-8 (code page 65001), so the
/// shells and programs a node starts read and write UTF-8 over their pipes.
///
/// A console program on Windows encodes what it writes to a pipe — and decodes
/// what it reads from one — in its console's code page: on a Portuguese
/// system the OEM page 850, where `ç` is the byte `0x87`. A node forwards
/// session bytes unchanged and clients speak UTF-8, so accented output arrived
/// garbled and accented input (`cd ação`) reached the shell mangled. Session
/// children inherit the node's console, so switching that console once fixes
/// every session: `cmd` builtins, native tools and PowerShell's default
/// `[Console]::InputEncoding`/`OutputEncoding` all follow it.
library;

import 'dart:ffi';
import 'dart:io';

/// The UTF-8 code page.
const int utf8CodePage = 65001;

/// A console's input and output code pages, as they were before
/// [useUtf8Console] changed them.
class ConsoleCodePages {
  /// The input code page (`GetConsoleCP`).
  final int input;

  /// The output code page (`GetConsoleOutputCP`).
  final int output;

  const ConsoleCodePages(this.input, this.output);

  /// Puts these pages back. A console keeps its code page after the process
  /// that set it exits, so an interactive `node start` restores the user's
  /// window on shutdown.
  void restore() {
    final k = _Kernel32.open();
    if (k == null) return;
    k.setConsoleCP(input);
    k.setConsoleOutputCP(output);
  }

  @override
  String toString() => 'input $input, output $output';
}

/// Switches this process's console to UTF-8 for input and output and returns
/// the pages it had (to [ConsoleCodePages.restore] later).
///
/// Returns `null`, changing nothing, when not on Windows or when the process
/// has no console to switch (the calls fail). Already-UTF-8 consoles are left
/// alone and also return their (UTF-8) pages.
ConsoleCodePages? useUtf8Console() {
  if (!Platform.isWindows) return null;
  final k = _Kernel32.open();
  if (k == null) return null;
  final input = k.getConsoleCP();
  final output = k.getConsoleOutputCP();
  // 0 means "no console" (the call failed).
  if (input == 0 || output == 0) return null;
  final previous = ConsoleCodePages(input, output);
  if (input != utf8CodePage && k.setConsoleCP(utf8CodePage) == 0) return null;
  if (output != utf8CodePage && k.setConsoleOutputCP(utf8CodePage) == 0) {
    k.setConsoleCP(input);
    return null;
  }
  return previous;
}

/// The current console code pages, or `null` without a console (or off
/// Windows). For tests and diagnostics.
ConsoleCodePages? currentConsoleCodePages() {
  if (!Platform.isWindows) return null;
  final k = _Kernel32.open();
  if (k == null) return null;
  final input = k.getConsoleCP();
  final output = k.getConsoleOutputCP();
  return input == 0 || output == 0 ? null : ConsoleCodePages(input, output);
}

typedef _GetCpC = Uint32 Function();
typedef _GetCpDart = int Function();
typedef _SetCpC = Int32 Function(Uint32 codePage);
typedef _SetCpDart = int Function(int codePage);

/// The four kernel32 console code-page calls.
class _Kernel32 {
  final _GetCpDart getConsoleCP;
  final _GetCpDart getConsoleOutputCP;
  final _SetCpDart setConsoleCP;
  final _SetCpDart setConsoleOutputCP;

  _Kernel32(DynamicLibrary lib)
    : getConsoleCP = lib.lookupFunction<_GetCpC, _GetCpDart>('GetConsoleCP'),
      getConsoleOutputCP = lib.lookupFunction<_GetCpC, _GetCpDart>(
        'GetConsoleOutputCP',
      ),
      setConsoleCP = lib.lookupFunction<_SetCpC, _SetCpDart>('SetConsoleCP'),
      setConsoleOutputCP = lib.lookupFunction<_SetCpC, _SetCpDart>(
        'SetConsoleOutputCP',
      );

  /// kernel32, or `null` if it cannot be loaded (never on real Windows).
  static _Kernel32? open() {
    try {
      return _Kernel32(DynamicLibrary.open('kernel32.dll'));
    } on Object {
      return null;
    }
  }
}
