import 'dart:io';

/// The locale variables that decide how a POSIX program decodes characters, by
/// precedence: any one of them set means the session already has a locale.
const _localeVariables = ['LC_ALL', 'LC_CTYPE', 'LANG'];

/// Returns [environment] with `LC_CTYPE` set to a UTF-8 locale when nothing in
/// it chose a locale. Elsewhere, and on Windows, returns it unchanged.
///
/// Why: a node run as a service is handed no `LANG` (launchd sets none, and
/// neither does systemd without `/etc/locale.conf`, as in most containers), so
/// its sessions run in the C locale. The bytes still arrive intact, but the
/// programs in the session read them as ASCII:
/// - `ls` prints `?` for an accented file name;
/// - bash and zsh count `ç` as two characters when editing a line;
/// - `git` and `less` escape non-ASCII text.
///
/// Only the character type is set, so messages, dates and number formats keep
/// the C defaults, and a locale the user did choose (in the node's environment,
/// its profile or the request) always wins.
///
/// [processEnvironment] is where to look for a chosen locale: by default
/// [environment] itself. A backend whose child also inherits this process's
/// environment passes that merged view. [locale] replaces the probe of this
/// machine's locales ([utf8Locale]), for tests.
Map<String, String> withUtf8Locale(
  Map<String, String> environment, {
  Map<String, String>? processEnvironment,
  String? locale,
}) {
  if (Platform.isWindows) return environment;
  final seen = processEnvironment ?? environment;
  final chosen = _localeVariables.any((name) {
    final value = seen[name];
    return value != null && value.trim().isNotEmpty;
  });
  if (chosen) return environment;
  final utf8 = locale ?? utf8Locale();
  if (utf8 == null) return environment;
  return {...environment, 'LC_CTYPE': utf8};
}

/// The [utf8Locale] probe result, resolved once per process: running
/// `locale -a` for every session would cost a process start each time. It is a
/// record, so a probe that found nothing (`null`) is cached too.
(String?,)? _utf8LocaleResolved;

/// A UTF-8 locale this machine has, or `null` if it has none. Probed once
/// with `locale -a` ([pickUtf8Locale]).
///
/// A locale that is not installed must never be named, because a shell started
/// with one warns (`setlocale: LC_CTYPE: cannot change locale`) at every start.
/// When `locale` cannot be run (musl, as on Alpine, has no `locale -a` and
/// accepts any name), `C.UTF-8` is used on Linux and nothing elsewhere.
String? utf8Locale() => (_utf8LocaleResolved ??= (_probeUtf8Locale(),)).$1;

String? _probeUtf8Locale() {
  try {
    final result = Process.runSync('locale', ['-a']);
    if (result.exitCode == 0) {
      return pickUtf8Locale('${result.stdout}'.split('\n'));
    }
  } on ProcessException {
    // No `locale` command: handled below.
  }
  return Platform.isLinux ? 'C.UTF-8' : null;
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
