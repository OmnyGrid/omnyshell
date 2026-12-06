/// The block of `export` lines `:env --os` / `:path --os` keep in a POSIX
/// shell's rc file (`~/.zshrc`, `~/.bashrc`, …), edited as text.
///
/// Every line omnyshell writes lives between two marker comments, so it can
/// update or remove its own lines idempotently and never touches the rest of
/// the file. Pure and browser-safe.
library;

import '../remote_path.dart';

/// The line opening the managed block.
const rcBlockStart = '# >>> omnyshell >>>';

/// The line closing the managed block.
const rcBlockEnd = '# <<< omnyshell <<<';

/// The comment under [rcBlockStart] telling readers who owns the block.
const _rcBlockNote =
    '# Managed by omnyshell (:env / :path --os); edits here may be replaced.';

/// The rc-file line setting [name] to [value].
String rcEnvLine(String name, String value) => 'export $name=${shQuote(value)}';

/// The rc-file line putting [dir] on `PATH`, before the inherited entries when
/// [front], else after them.
String rcPathLine(String dir, {required bool front}) => front
    ? 'export PATH=${shQuote(dir)}:"\$PATH"'
    : 'export PATH="\$PATH":${shQuote(dir)}';

/// [text] with [name] set to [value] in the managed block (replacing an
/// earlier value for it there).
String rcSetEnv(String text, String name, String value) => _edit(text, (lines) {
  final i = lines.indexWhere((l) => _envName(l) == name);
  if (i >= 0) {
    lines[i] = rcEnvLine(name, value);
  } else {
    lines.add(rcEnvLine(name, value));
  }
});

/// [text] without the managed block's line for [name]; unchanged when there
/// is none.
String rcRemoveEnv(String text, String name) =>
    _edit(text, (lines) => lines.removeWhere((l) => _envName(l) == name));

/// [text] with [dir] added to `PATH` in the managed block (once).
String rcAddPath(String text, String dir, {required bool front}) =>
    _edit(text, (lines) {
      lines.removeWhere((l) => _isPathLineFor(l, dir));
      lines.add(rcPathLine(dir, front: front));
    });

/// [text] without the managed block's `PATH` line for [dir].
String rcRemovePath(String text, String dir) =>
    _edit(text, (lines) => lines.removeWhere((l) => _isPathLineFor(l, dir)));

/// Whether [text]'s managed block has a `PATH` line for [dir].
bool rcHasPath(String text, String dir) =>
    _block(text).lines.any((l) => _isPathLineFor(l, dir));

/// Whether [line] is the managed `PATH` line for [dir], in either of the two
/// forms [rcPathLine] writes (prepended or appended). Used by [rcAddPath] to
/// replace an earlier line for the same directory (so switching `--append`
/// moves it rather than duplicating it), and by [rcRemovePath]/[rcHasPath].
bool _isPathLineFor(String line, String dir) =>
    line == rcPathLine(dir, front: true) ||
    line == rcPathLine(dir, front: false);

/// The variable a managed `export NAME='…'` line sets, or `null` for any other
/// line (comments, `PATH` additions).
String? _envName(String line) {
  final m = RegExp(r"^export ([A-Za-z_][A-Za-z0-9_]*)='").firstMatch(line);
  return m?.group(1);
}

/// The managed block of [text]: its content lines, and where it sits (start
/// and end line indexes, `-1` when absent).
({List<String> lines, int start, int end}) _block(String text) {
  final all = text.split('\n');
  final start = all.indexOf(rcBlockStart);
  if (start < 0) return (lines: <String>[], start: -1, end: -1);
  var end = all.indexOf(rcBlockEnd, start + 1);
  if (end < 0) end = all.length; // unterminated: the rest of the file
  final lines = [
    for (final l in all.sublist(start + 1, end))
      if (l != _rcBlockNote && l.trim().isNotEmpty) l,
  ];
  return (lines: lines, start: start, end: end);
}

/// Applies [change] to the managed block's lines and rebuilds [text]: the
/// block is appended when new, rewritten in place when present, and dropped
/// when left empty. Returns [text] itself (identical) when nothing changed.
String _edit(String text, void Function(List<String> lines) change) {
  final b = _block(text);
  final lines = [...b.lines];
  change(lines);
  if (_sameLines(lines, b.lines) && (b.start >= 0 || lines.isEmpty)) {
    return text;
  }
  final block = lines.isEmpty
      ? <String>[]
      : [rcBlockStart, _rcBlockNote, ...lines, rcBlockEnd];
  final all = text.split('\n');
  if (b.start >= 0) {
    final after = b.end < all.length ? all.sublist(b.end + 1) : <String>[];
    return [...all.sublist(0, b.start), ...block, ...after].join('\n');
  }
  final base = text.isEmpty || text.endsWith('\n') ? text : '$text\n';
  final gap = base.isEmpty ? '' : '\n';
  return '$base$gap${block.join('\n')}\n';
}

/// Whether [a] and [b] hold the same lines in order. [_edit] uses it to tell
/// a no-op edit, so it can return the text untouched (and callers skip the
/// write-back).
bool _sameLines(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
