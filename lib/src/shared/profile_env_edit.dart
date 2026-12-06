/// Reading and editing the `env:` map of a node profile
/// (`~/.omnyshell/profile.yaml`) as **text**, with no file access.
///
/// Pure Dart (no `dart:io`), so one implementation serves both the node, which
/// edits its own profile file (`NodeProfile`, `omnyshell node profile env`),
/// and the client, which edits a remote node's profile by reading it over an
/// exec, changing it here and writing it back (`:env --permanent`,
/// `:path --permanent`). Edits go through `yaml_edit`, so comments and the
/// other entries survive.
library;

import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

/// The unexpanded `env` entries of a profile's [text]; [source] names the
/// profile in errors.
///
/// Empty text, or no `env` key, means no entries. Throws [FormatException]
/// when the text is not YAML, its root is not a mapping, or `env` is not one.
Map<String, String> readProfileEnv(String text, {String source = 'profile'}) {
  if (text.trim().isEmpty) return const {};

  final Object? doc;
  try {
    doc = loadYaml(text);
  } on YamlException catch (e) {
    throw FormatException('Invalid YAML in $source: ${e.message}');
  }
  if (doc == null) return const {};
  if (doc is! Map) {
    throw FormatException('Profile $source must be a YAML mapping');
  }

  final rawEnv = doc['env'];
  if (rawEnv == null) return const {};
  if (rawEnv is! Map) {
    throw FormatException('"env" in $source must be a mapping');
  }
  return {
    for (final entry in rawEnv.entries)
      '${entry.key}': entry.value == null ? '' : '${entry.value}',
  };
}

/// [text] with `env.<name>` set to [value], keeping every other entry and
/// comment. Empty text, or a root that is not a mapping, is replaced by a
/// fresh [profileTemplate] holding just this entry.
String setProfileEnv(String text, String name, String value) {
  if (text.trim().isEmpty) return profileTemplate(name, value);
  final Object? doc;
  try {
    doc = loadYaml(text);
  } on YamlException catch (e) {
    throw FormatException('Invalid YAML in profile: ${e.message}');
  }
  if (doc is Map && doc['env'] is Map) {
    return (YamlEditor(text)..update(['env', name], value)).toString();
  }
  if (doc is Map) {
    return (YamlEditor(text)..update(['env'], {name: value})).toString();
  }
  // Root is not a mapping (unexpected); start over from the template.
  return profileTemplate(name, value);
}

/// [text] without `env.<name>`; unchanged when there is no such entry.
String removeProfileEnv(String text, String name) {
  if (!readProfileEnv(text).containsKey(name)) return text;
  return (YamlEditor(text)..remove(['env', name])).toString();
}

/// A new profile holding the single entry [name] = [value].
String profileTemplate(String name, String value) =>
    '# ~/.omnyshell/profile.yaml — managed by `omnyshell node`\n'
    '# Environment applied to every shell/exec session on this node.\n'
    '# Add your own variables under `env:`; they are preserved on PATH sync.\n'
    'env:\n'
    '  $name: ${_yamlScalar(value)}\n';

/// Double-quotes [s] as a YAML scalar, escaping `\` and `"`.
String _yamlScalar(String s) =>
    '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
