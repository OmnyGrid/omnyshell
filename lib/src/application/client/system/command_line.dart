/// Browser-safe argument handling shared by the system `:` commands (`:find`,
/// `:env`, `:ps`, …): a quote-aware splitter and a small option parser.
library;

/// Splits a command line into arguments, honoring quotes:
///
/// - whitespace separates arguments;
/// - `'…'` is taken literally;
/// - `"…"` is taken literally except `\"` and `\\`, which escape;
/// - quoted and unquoted parts that touch join into one argument
///   (`--name="a b"` → `--name=a b`), and `""` yields an empty argument;
/// - outside quotes a backslash is an ordinary character, so Windows paths
///   (`C:\Users\me`) arrive unchanged.
///
/// An unterminated quote runs to the end of the line.
List<String> splitCommandLine(String text) {
  final args = <String>[];
  final current = StringBuffer();
  // Whether an argument has started: distinguishes `""` (an empty argument)
  // from no argument at all.
  var started = false;
  var i = 0;
  while (i < text.length) {
    final ch = text[i];
    if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
      if (started) {
        args.add(current.toString());
        current.clear();
        started = false;
      }
      i++;
    } else if (ch == "'") {
      started = true;
      final end = text.indexOf("'", i + 1);
      final stop = end < 0 ? text.length : end;
      current.write(text.substring(i + 1, stop));
      i = stop + 1;
    } else if (ch == '"') {
      started = true;
      i++;
      while (i < text.length && text[i] != '"') {
        final c = text[i];
        if (c == r'\' &&
            i + 1 < text.length &&
            (text[i + 1] == '"' || text[i + 1] == r'\')) {
          current.write(text[i + 1]);
          i += 2;
        } else {
          current.write(c);
          i++;
        }
      }
      i++; // the closing quote (or past the end)
    } else {
      started = true;
      current.write(ch);
      i++;
    }
  }
  if (started) args.add(current.toString());
  return args;
}

/// A usage error in a system command's arguments; its [message] is shown to
/// the user followed by the command's usage line.
class CommandUsageException implements Exception {
  /// What was wrong with the arguments.
  final String message;

  /// Creates a usage error.
  const CommandUsageException(this.message);

  @override
  String toString() => message;
}

/// Arguments parsed by [parseCommandOptions].
class CommandOptions {
  /// The non-option arguments, in order.
  final List<String> positionals;

  /// The boolean flags given, by canonical name.
  final Set<String> flags;

  /// The valued options given, by canonical name (the last one wins).
  final Map<String, String> values;

  /// Creates parsed options.
  const CommandOptions(this.positionals, this.flags, this.values);

  /// Whether the flag named [name] was given.
  bool flag(String name) => flags.contains(name);

  /// The value of option [name], or `null` when it was not given.
  String? value(String name) => values[name];

  /// The value of option [name] as a non-negative integer, [fallback] when it
  /// was not given. Throws [CommandUsageException] for anything else.
  int intValue(String name, int fallback) {
    final raw = values[name];
    if (raw == null) return fallback;
    final n = int.tryParse(raw);
    if (n == null || n < 0) {
      throw CommandUsageException('--$name must be a non-negative integer');
    }
    return n;
  }
}

/// Parses [args] against the known [flags] and valued [options], each a map
/// from every accepted spelling (`-y`, `--yes`) to its canonical name.
///
/// Options take their value from the next argument or after `=`
/// (`--depth 2`, `--depth=2`). `--` ends option parsing; a lone `-` is a
/// positional. Throws [CommandUsageException] for an unknown option or a
/// missing value.
CommandOptions parseCommandOptions(
  List<String> args, {
  Map<String, String> flags = const {},
  Map<String, String> options = const {},
}) {
  final positionals = <String>[];
  final givenFlags = <String>{};
  final values = <String, String>{};
  var onlyPositionals = false;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (onlyPositionals || a == '-' || !a.startsWith('-')) {
      positionals.add(a);
      continue;
    }
    if (a == '--') {
      onlyPositionals = true;
      continue;
    }
    final eq = a.indexOf('=');
    final key = eq > 0 ? a.substring(0, eq) : a;
    final flag = flags[key];
    if (flag != null && eq < 0) {
      givenFlags.add(flag);
      continue;
    }
    final option = options[key];
    if (option == null) {
      throw CommandUsageException('unknown option $key');
    }
    if (eq > 0) {
      values[option] = a.substring(eq + 1);
    } else if (i + 1 < args.length) {
      values[option] = args[++i];
    } else {
      throw CommandUsageException('$key needs a value');
    }
  }
  return CommandOptions(positionals, givenFlags, values);
}
