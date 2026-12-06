/// `:env` — list, read, set and remove environment variables on the node, for
/// the live session or permanently.
library;

import '../../../shared/profile_env_edit.dart';
import '../local_command.dart';
import 'command_line.dart';
import 'env_scope.dart';
import 'rc_block.dart';
import 'system_support.dart';

/// Whether a variable called [name] likely holds a secret, so `:env list`
/// masks its value unless `--show`.
bool isSecretEnvName(String name) => RegExp(
  r'TOKEN|SECRET|PASSW|PASSPHRASE|CREDENTIAL|PRIVATE_?KEY|ACCESS_?KEY|'
  r'API_?KEY|(^|_)KEY($|_)',
  caseSensitive: false,
).hasMatch(name);

/// [value] masked for display: its length only.
String maskEnvValue(String value) =>
    value.isEmpty ? '' : '•••••• (${value.length} chars)';

/// `:env [list [filter] | get NAME | set NAME VALUE | unset NAME]` — see
/// [usage].
class EnvCommand extends SystemCommand {
  @override
  String get name => 'env';

  @override
  String get description => 'List, set or remove environment variables';

  @override
  String get usageLine =>
      ':env [list [filter] | get NAME | set NAME VALUE | unset NAME] '
      '[--permanent] [--os] [--show]';

  @override
  String? get usage =>
      '$usageLine\n'
      '    Changes apply to this session by default.\n'
      '    --permanent  also save to the node profile, for every new session\n'
      '    --os         also save for shells outside omnyshell (rc file or\n'
      '                 Windows user environment); implies --permanent\n'
      '    --show       reveal values that look secret (tokens, keys…)';

  @override
  Future<void> execute(LocalCommandContext c, List<String> args) async {
    final o = parseCommandOptions(
      args,
      flags: {...EnvScope.flags, '--show': 'show'},
    );
    final pos = o.positionals;
    final sub = pos.isEmpty ? 'list' : pos.first;
    final rest = pos.isEmpty ? const <String>[] : pos.sublist(1);
    final scope = EnvScope.of(o);
    final store = EnvStore(this, c);
    switch (sub) {
      case 'list' || 'ls':
        if (rest.length > 1) {
          throw const CommandUsageException('one filter at most');
        }
        await _list(c, store, rest.isEmpty ? null : rest.first, o.flag('show'));
      case 'get':
        if (rest.length != 1) throw const CommandUsageException('get NAME');
        await _get(c, store, rest.single, scope);
      case 'set':
        final (name, value) = _nameValue(rest);
        await _set(c, store, name, value, scope);
      case 'unset' || 'remove' || 'rm':
        if (rest.length != 1) throw const CommandUsageException('unset NAME');
        await _set(c, store, _checkName(rest.single), null, scope);
      default:
        // `:env NAME=value` is `set`; any other word filters the listing.
        if (pos.length == 1 && sub.contains('=')) {
          final (name, value) = _nameValue([sub]);
          await _set(c, store, name, value, scope);
        } else if (pos.length == 1) {
          await _list(c, store, sub, o.flag('show'));
        } else {
          throw CommandUsageException('unknown subcommand $sub');
        }
    }
  }

  /// `NAME VALUE` or `NAME=VALUE`.
  (String, String) _nameValue(List<String> rest) {
    if (rest.length == 1 && rest.single.contains('=')) {
      final i = rest.single.indexOf('=');
      return (
        _checkName(rest.single.substring(0, i)),
        rest.single.substring(i + 1),
      );
    }
    if (rest.length != 2) {
      throw const CommandUsageException(
        'set NAME VALUE (quote a value with spaces)',
      );
    }
    return (_checkName(rest[0]), rest[1]);
  }

  String _checkName(String name) {
    if (!isValidEnvName(name)) {
      throw CommandUsageException('not a variable name: $name');
    }
    return name;
  }

  Future<void> _list(
    LocalCommandContext c,
    EnvStore store,
    String? filter,
    bool show,
  ) async {
    final read = await store.readEnv();
    final needle = filter?.toLowerCase();
    final names =
        read.env.keys
            .where(
              (k) =>
                  needle == null ||
                  k.toLowerCase().contains(needle) ||
                  read.env[k]!.toLowerCase().contains(needle),
            )
            .toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (names.isEmpty) {
      c.writeLine('No matching variables.');
      return;
    }
    if (!read.fromSession) {
      c.writeLine('(no live session: showing what new sessions get)');
    }
    var masked = 0;
    for (final k in names) {
      final v = read.env[k]!;
      final hide = !show && isSecretEnvName(k);
      if (hide) masked++;
      c.writeLine('$k=${hide ? maskEnvValue(v) : v}');
    }
    if (masked > 0) {
      c.writeLine('($masked value${masked == 1 ? '' : 's'} hidden; --show)');
    }
  }

  Future<void> _get(
    LocalCommandContext c,
    EnvStore store,
    String name,
    EnvScope scope,
  ) async {
    if (scope.profile) {
      final entries = await store.readProfileEntries();
      final v = entries[name];
      c.writeLine(v ?? '$name is not in the node profile');
      return;
    }
    final read = await store.readEnv();
    final v = envLookup(read.env, name, store.os);
    c.writeLine(v ?? '$name is not set');
  }

  /// Sets [name] to [value], or removes it when [value] is `null`, in every
  /// location [scope] selects.
  Future<void> _set(
    LocalCommandContext c,
    EnvStore store,
    String name,
    String? value,
    EnvScope scope,
  ) async {
    final verb = value == null ? 'Removed' : 'Set';
    if (!scope.profile) {
      await store.applyToSession(name, value);
      c.writeLine('$verb $name for this session.');
      if (name == 'PATH') {
        c.writeLine('tip: `:path add/remove` edits PATH by entry');
      }
      return;
    }

    final profile = await store.editProfile(
      (t) => value == null
          ? removeProfileEnv(t, name)
          : setProfileEnv(t, name, value),
    );
    if (value == null && !profile.changed) {
      c.writeLine('$name was not in ${profile.path}');
    } else {
      c.writeLine('$verb $name in ${profile.path} (new sessions)');
    }

    if (scope.os) {
      if (store.os.isWindows) {
        await store.writeWindowsUserEnv(name, value);
        c.writeLine('$verb $name in the Windows user environment');
      } else {
        final rc = await store.editRcFile(
          (t) =>
              value == null ? rcRemoveEnv(t, name) : rcSetEnv(t, name, value),
        );
        c.writeLine(
          rc.changed
              ? '$verb $name in ${rc.path}'
              : '$name was not set by omnyshell in ${rc.path}',
        );
      }
    }

    // Saved for new sessions: bring this one in line too when it can be.
    if (store.hasSession) {
      try {
        await store.applyToSession(name, value);
        c.writeLine('…and in this session.');
      } on SystemCommandException catch (e) {
        c.writeLine('(this session unchanged: ${e.message})');
      }
    }
  }
}
