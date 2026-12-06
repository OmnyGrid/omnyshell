/// `:ips` — the node's local interface addresses and its public address.
library;

import '../local_command.dart';
import '../remote_path.dart';
import 'command_line.dart';
import 'system_support.dart';

/// One address bound to one of the node's interfaces.
class InterfaceAddress {
  /// The interface (`en0`, `eth0`, `Wi-Fi`).
  final String interface;

  /// The address, without prefix length or zone.
  final String address;

  /// Whether it is IPv6.
  final bool v6;

  /// The prefix length, when reported.
  final int? prefix;

  /// Creates an interface address.
  const InterfaceAddress(
    this.interface,
    this.address, {
    required this.v6,
    this.prefix,
  });

  /// `loopback`, `link-local`, `private` or `global`.
  String get scope => classifyAddress(address);

  @override
  String toString() => '$interface $address/${prefix ?? '?'}';
}

/// Classifies an IP [address] as `loopback`, `link-local`, `private` (RFC 1918
/// / unique-local / CGNAT) or `global`.
String classifyAddress(String address) {
  final a = address.toLowerCase();
  if (a.contains(':')) {
    if (a == '::1') return 'loopback';
    if (a.startsWith('fe8') ||
        a.startsWith('fe9') ||
        a.startsWith('fea') ||
        a.startsWith('feb')) {
      return 'link-local';
    }
    if (a.startsWith('fc') || a.startsWith('fd')) return 'private';
    return 'global';
  }
  final o = a.split('.').map(int.tryParse).toList();
  if (o.length != 4 || o.any((x) => x == null)) return 'global';
  final (b0, b1) = (o[0]!, o[1]!);
  if (b0 == 127) return 'loopback';
  if (b0 == 169 && b1 == 254) return 'link-local';
  if (b0 == 10 ||
      (b0 == 172 && b1 >= 16 && b1 <= 31) ||
      (b0 == 192 && b1 == 168) ||
      (b0 == 100 && b1 >= 64 && b1 <= 127)) {
    return 'private';
  }
  return 'global';
}

/// The POSIX script listing addresses: `@@ip` then `ip -o addr show` on Linux
/// when `ip` exists, else `@@ifconfig` then `ifconfig -a`.
String posixLocalIpsScript(NodeOs os) => os == NodeOs.linux
    ? 'if command -v ip >/dev/null 2>&1; then echo @@ip; ip -o addr show; '
          'else echo @@ifconfig; ifconfig -a; fi'
    : 'echo @@ifconfig; ifconfig -a';

/// The PowerShell script listing addresses as tab-separated
/// `alias family ip prefix` lines, after an `@@tsv` header.
const windowsLocalIpsScript =
    // Quoted: a bare `@@` is splatting syntax to PowerShell (a parse error).
    r"'@@tsv';Get-NetIPAddress | ForEach-Object{"
    r'[Console]::Out.WriteLine($_.InterfaceAlias+[char]9+$_.AddressFamily+'
    r'[char]9+$_.IPAddress+[char]9+$_.PrefixLength)}';

/// Parses the output of [posixLocalIpsScript] or [windowsLocalIpsScript].
List<InterfaceAddress> parseLocalIps(String stdout) {
  final lines = stdout.replaceAll('\r', '').split('\n');
  final format = lines.isEmpty ? '' : lines.first.trim();
  final body = lines.skip(1);
  return switch (format) {
    '@@ip' => _parseIpAddr(body),
    '@@tsv' => _parseTsv(body),
    _ => _parseIfconfig(body),
  };
}

/// `ip -o addr show`: `2: eth0    inet 10.0.0.5/24 brd … scope global eth0`.
List<InterfaceAddress> _parseIpAddr(Iterable<String> lines) {
  final out = <InterfaceAddress>[];
  for (final line in lines) {
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.length < 4 || (f[2] != 'inet' && f[2] != 'inet6')) continue;
    final (address, prefix) = _splitPrefix(f[3]);
    out.add(
      InterfaceAddress(
        f[1].replaceFirst(RegExp(r'@.*$'), ''),
        address,
        v6: f[2] == 'inet6',
        prefix: prefix,
      ),
    );
  }
  return out;
}

/// `ifconfig -a`, in its BSD/macOS and both Linux (net-tools old and new)
/// shapes. An unindented line starts an interface; indented `inet`/`inet6`
/// lines carry its addresses.
List<InterfaceAddress> _parseIfconfig(Iterable<String> lines) {
  final out = <InterfaceAddress>[];
  String? iface;
  for (final line in lines) {
    if (line.isEmpty) continue;
    if (!line.startsWith(' ') && !line.startsWith('\t')) {
      iface = line.split(RegExp(r'[:\s]')).first;
      continue;
    }
    if (iface == null) continue;
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.length < 2 || (f[0] != 'inet' && f[0] != 'inet6')) continue;
    final v6 = f[0] == 'inet6';
    // Old net-tools: `inet addr:10.0.0.5` / `inet6 addr: fe80::1/64 Scope:Link`.
    var token = f[1];
    if (token == 'addr:' && f.length > 2) {
      token = f[2];
    } else if (token.startsWith('addr:')) {
      token = token.substring(5);
    }
    var (address, prefix) = _splitPrefix(token);
    address = address.replaceFirst(RegExp(r'%.*$'), ''); // fe80::1%lo0
    if (prefix == null) {
      final p = f.indexOf('prefixlen');
      if (p >= 0 && p + 1 < f.length) prefix = int.tryParse(f[p + 1]);
      final m = f.indexOf('netmask');
      if (m >= 0 && m + 1 < f.length) prefix = _maskBits(f[m + 1]);
      final old = f.firstWhere((s) => s.startsWith('Mask:'), orElse: () => '');
      if (old.isNotEmpty) prefix = _maskBits(old.substring(5));
    }
    out.add(InterfaceAddress(iface, address, v6: v6, prefix: prefix));
  }
  return out;
}

/// [windowsLocalIpsScript]'s TSV lines.
List<InterfaceAddress> _parseTsv(Iterable<String> lines) => [
  for (final line in lines)
    if (line.split('\t') case [final alias, final fam, final ip, final pre])
      InterfaceAddress(
        alias,
        ip.replaceFirst(RegExp(r'%.*$'), ''),
        v6: fam.toLowerCase().contains('6'),
        prefix: int.tryParse(pre.trim()),
      ),
];

/// Splits `10.0.0.5/24` into address and prefix length.
(String, int?) _splitPrefix(String s) {
  final i = s.indexOf('/');
  return i < 0
      ? (s, null)
      : (s.substring(0, i), int.tryParse(s.substring(i + 1)));
}

/// The prefix length of a netmask written dotted (`255.255.255.0`) or in hex
/// (`0xffffff00`, as macOS prints it).
int? _maskBits(String mask) {
  int? value;
  if (mask.startsWith('0x')) {
    value = int.tryParse(mask.substring(2), radix: 16);
  } else {
    final o = mask.split('.').map(int.tryParse).toList();
    if (o.length == 4 && o.every((x) => x != null)) {
      value = (o[0]! << 24) | (o[1]! << 16) | (o[2]! << 8) | o[3]!;
    }
  }
  if (value == null) return null;
  var bits = 0;
  for (var i = 31; i >= 0 && (value >> i) & 1 == 1; i--) {
    bits++;
  }
  return bits;
}

/// The services asked for the node's public address, in order: the address
/// as plain text, over HTTPS. IPv6 lookups use ipify's v6-only host.
const publicIpServices = (
  v4: ['https://api.ipify.org', 'https://ifconfig.me/ip'],
  v6: ['https://api6.ipify.org', 'https://ifconfig.me/ip'],
);

/// The script printing the node's public address: `curl` (or `wget`) on
/// POSIX, `Invoke-RestMethod` on Windows, trying each service in turn with a
/// 5-second limit.
String publicIpScript(NodeOs os, {required bool v6}) {
  final urls = v6 ? publicIpServices.v6 : publicIpServices.v4;
  if (os.isWindows) {
    final list = urls.map(psQuote).join(',');
    return 'foreach(\$u in @($list)){try{\$a=(Invoke-RestMethod -Uri \$u '
        r'-TimeoutSec 5).ToString().Trim();if($a){$a;exit 0}}catch{}};'
        r"[Console]::Error.WriteLine('no public-IP service answered');exit 1";
  }
  final family = v6 ? '-6' : '-4';
  final tries = urls
      .map(
        (u) => 'curl $family -fsS --max-time 5 ${shQuote(u)} 2>/dev/null || ',
      )
      .join();
  final wgetTries = urls
      .map((u) => 'wget $family -qO- -T 5 ${shQuote(u)} 2>/dev/null || ')
      .join();
  return 'if command -v curl >/dev/null 2>&1; then ${tries}exit 1; '
      'elif command -v wget >/dev/null 2>&1; then ${wgetTries}exit 1; '
      "else echo 'neither curl nor wget is installed' >&2; exit 127; fi";
}

/// `:ips [--local | --public] [-4 | -6] [--all]` — see [usage].
class IpsCommand extends SystemCommand {
  @override
  String get name => 'ips';

  @override
  List<String> get aliases => const ['ip'];

  @override
  String get description => "Show the node's local and public IP addresses";

  @override
  String get usageLine => ':ips [--local | --public] [-4 | -6] [--all]';

  @override
  String? get usage =>
      '$usageLine\n'
      '    Addresses are the node\'s. The public address is asked of\n'
      '    api.ipify.org (then ifconfig.me) from the node.\n'
      '    --local / --public  only that part   -4 / -6  only that family\n'
      '    --all               include loopback and link-local addresses';

  @override
  Future<void> execute(LocalCommandContext c, List<String> args) async {
    final o = parseCommandOptions(
      args,
      flags: const {
        '--local': 'local',
        '-l': 'local',
        '--public': 'public',
        '-p': 'public',
        '-4': 'v4',
        '-6': 'v6',
        '--all': 'all',
        '-a': 'all',
      },
    );
    if (o.positionals.isNotEmpty) {
      throw const CommandUsageException('takes no arguments');
    }
    if (o.flag('v4') && o.flag('v6')) {
      throw const CommandUsageException('-4 and -6 conflict');
    }
    final showLocal = o.flag('local') || !o.flag('public');
    final showPublic = o.flag('public') || !o.flag('local');
    final os = nodeOs(c);
    final v6 = o.flag('v6');

    // Both lookups run together; the public one can take seconds.
    final localFuture = showLocal
        ? runScript(
            c,
            os.isWindows ? windowsLocalIpsScript : posixLocalIpsScript(os),
          )
        : null;
    final publicFuture = showPublic
        ? runScript(c, publicIpScript(os, v6: v6))
        : null;

    if (localFuture != null) {
      final r = await localFuture;
      var addrs = parseLocalIps(r.stdout);
      if (!o.flag('all')) {
        addrs = addrs
            .where((a) => a.scope != 'loopback' && a.scope != 'link-local')
            .toList();
      }
      if (o.flag('v4')) addrs = addrs.where((a) => !a.v6).toList();
      if (v6) addrs = addrs.where((a) => a.v6).toList();
      c.writeLine('Local addresses:');
      if (addrs.isEmpty) {
        c.writeLine(
          r.exitCode != 0 ? '  (lookup failed: ${r.failure})' : '  (none)',
        );
      }
      final w = addrs
          .map((a) => a.interface.length)
          .fold<int>(0, (m, l) => l > m ? l : m);
      for (final a in addrs) {
        final cidr = a.prefix == null ? a.address : '${a.address}/${a.prefix}';
        c.writeLine(
          '  ${a.interface.padRight(w)}  ${a.v6 ? 'IPv6' : 'IPv4'}  '
          '${cidr.padRight(v6 || addrs.any((x) => x.v6) ? 43 : 18)} '
          '${a.scope}',
        );
      }
    }
    if (publicFuture != null) {
      final r = await publicFuture;
      final ip = r.stdout.trim();
      final valid = RegExp(r'^[0-9a-fA-F:.]+$').hasMatch(ip) && ip.isNotEmpty;
      c.writeLine(
        'Public address (${v6 ? 'IPv6' : 'IPv4'}): '
        '${r.exitCode == 0 && valid ? ip : 'unavailable (${r.exitCode == 0 ? 'unexpected reply' : r.failure})'}',
      );
    }
  }
}
