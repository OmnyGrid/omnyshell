import 'dart:io';

/// The locale variables that decide how a POSIX program decodes characters, by
/// precedence: any one of them set means the session already has a locale.
const _localeVariables = ['LC_ALL', 'LC_CTYPE', 'LANG'];

/// Returns [environment] with `LC_CTYPE` set to [locale], a UTF-8 locale (see
/// [utf8Locale]), when nothing in it chose a locale. Otherwise, when [locale]
/// is `null`, or on Windows, returns it unchanged.
///
/// Why: a node run as a service is handed no `LANG` (launchd sets none, and
/// neither does systemd without `/etc/locale.conf`, as in most containers), so
/// its sessions run in the C locale. The bytes still arrive intact, but the
/// programs in the session read them as ASCII:
/// - `ls` prints `?` for an accented file name;
/// - bash and zsh count `ç` as two characters when editing a line;
/// - `git` and `less` escape non-ASCII text.
///
/// Only the character type is set, so messages, dates, sorting and number
/// formats keep the C defaults. A locale chosen in the node's environment, its
/// node profile or the request is kept. An rc file can still override this by
/// setting `LC_ALL` or `LC_CTYPE`, but not with `LANG` alone, which ranks below
/// `LC_CTYPE`.
///
/// Like any `LC_*` variable, it is passed on by an `ssh` run in the session
/// whose config has `SendEnv LC_*` (macOS's default). A Mac's own Terminal
/// does the same.
///
/// [processEnvironment] is where to look for a chosen locale: by default
/// [environment] itself. A backend whose child also inherits this process's
/// environment passes that merged view.
Map<String, String> withUtf8Locale(
  Map<String, String> environment, {
  required String? locale,
  Map<String, String>? processEnvironment,
}) {
  if (Platform.isWindows || locale == null) return environment;
  final seen = processEnvironment ?? environment;
  final chosen = _localeVariables.any((name) {
    final value = seen[name];
    return value != null && value.trim().isNotEmpty;
  });
  if (chosen) return environment;
  return {...environment, 'LC_CTYPE': locale};
}

/// The [utf8Locale] probe, resolved once per process: running `locale -a` for
/// every session would cost a process start each time.
Future<String?>? _utf8LocaleResolved;

/// A UTF-8 locale this machine has, or `null` if it has none (and on
/// Windows). Probed once with `locale -a` ([pickUtf8Locale]), asynchronously,
/// so a session start does not block the node's other sessions.
///
/// A locale that is not installed must never be named, because a shell started
/// with one warns (`setlocale: LC_CTYPE: cannot change locale`) at every start.
/// The one exception: when there is no `locale` command at all, as with musl on
/// Alpine, which accepts any name, `C.UTF-8` is used on Linux.
Future<String?> utf8Locale() => _utf8LocaleResolved ??= _probeUtf8Locale();

Future<String?> _probeUtf8Locale() async {
  if (Platform.isWindows) return null;
  try {
    final result = await Process.run('locale', ['-a']);
    if (result.exitCode != 0) return null;
    return pickUtf8Locale('${result.stdout}'.split('\n'));
  } on ProcessException {
    return Platform.isLinux ? 'C.UTF-8' : null;
  }
}

/// The best UTF-8 locale in [available] (`locale -a` lines), or `null` if there
/// is none. Prefers the language-neutral `C.UTF-8`, then `en_US.UTF-8` (macOS
/// has no `C.UTF-8`), then any UTF-8 locale. Used by [utf8Locale].
String? pickUtf8Locale(Iterable<String> available) {
  final names = available.map((l) => l.trim()).where((l) => l.isNotEmpty);
  for (final preferred in const [
    'C.UTF-8',
    'C.utf8',
    'en_US.UTF-8',
    'en_US.utf8',
  ]) {
    if (names.contains(preferred)) return preferred;
  }
  final anyUtf8 = RegExp(r'\.utf-?8$', caseSensitive: false);
  for (final name in names) {
    if (anyUtf8.hasMatch(name)) return name;
  }
  return null;
}
