/// The command-language family of a node's interactive shell.
///
/// The interactive `connect`/`resume` loop drives the remote shell with a
/// prompt-completion marker and a command wrapper whose *syntax* depends on the
/// shell: a POSIX shell (`/bin/sh`, `bash`, including Git Bash/WSL on Windows),
/// Windows PowerShell, or `cmd.exe`. The node reports which family it launched so
/// the client emits the matching dialect (see `ShellDialect`).
enum ShellFamily {
  /// A POSIX shell (`sh`, `bash`, `zsh`, Git Bash/WSL). Uses `trap`/`eval`/`stty`
  /// and a `printf`/`git`/`id` marker.
  posix,

  /// Windows PowerShell (`pwsh` or `powershell`).
  powershell,

  /// The Windows command prompt (`cmd.exe`). Degraded marker (no rich git/priv).
  cmd;

  /// The statement that switches a Windows session of this family to UTF-8,
  /// or `null` for [posix] (no code page to switch).
  ///
  /// A Windows console program over pipes speaks its console's code page — the
  /// OEM one, cp850 on a Portuguese system — while clients speak UTF-8.
  /// - The node starts PowerShell and `cmd` on a UTF-8 console (see
  ///   `windowsUtf8Launch`). That is the only full fix, because both shells pick
  ///   how they decode stdin, and cmd its output code page, once, at startup.
  /// - The PowerShell form is also put before an exec's command, and the
  ///   client's PowerShell init line runs it (`ShellDialect.initLine`), which
  ///   still fixes the output of a session on an older node. The cmd form is
  ///   not in cmd's init line: in a running cmd it changes nothing for output
  ///   and would turn typed accented text into `�`.
  ///
  /// The PowerShell form sets only the output side: `[Console]::OutputEncoding`
  /// and `$OutputEncoding`, the encoding of text piped into native programs
  /// (ASCII by default in Windows PowerShell 5.1), with no byte-order mark. It
  /// leaves `[Console]::InputEncoding` alone, because setting it drops .NET's
  /// cached stdin reader and anything already buffered in it, such as the line
  /// the client sent after the init line. It is pure ASCII: the client matches
  /// the init line's echo byte for byte.
  String? get utf8Switch => switch (this) {
    posix => null,
    powershell =>
      r'$OutputEncoding=[Console]::OutputEncoding='
          r'New-Object Text.UTF8Encoding $false',
    cmd => 'chcp 65001 >nul 2>nul',
  };

  /// The wire/JSON token for this family.
  String get wireName => name;

  /// Decodes a wire token, defaulting to [posix] for unknown/absent values so
  /// older peers (which never send the field) are treated as POSIX.
  static ShellFamily fromWire(String? value) => switch (value) {
    'powershell' => ShellFamily.powershell,
    'cmd' => ShellFamily.cmd,
    _ => ShellFamily.posix,
  };
}
