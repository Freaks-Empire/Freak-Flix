/// lib/utils/input_validation.dart
/// Utilities for validating user input to prevent security issues
library;

import 'dart:io';

class InputValidation {
  // Private/reserved IPv4 networks to prevent SSRF attacks
  // (RFC 1918, RFC 6598, RFC 2544, RFC 5737, RFC 6890, etc.)
  static final List<_IpRange> _privateNetworks = [
    _IpRange('0.0.0.0', 8),             // Current network / unspecified
    _IpRange('10.0.0.0', 8),            // RFC 1918 Class A
    _IpRange('100.64.0.0', 10),         // RFC 6598 CGNAT (incl. Alibaba metadata 100.100.100.200)
    _IpRange('127.0.0.0', 8),           // Loopback
    _IpRange('169.254.0.0', 16),        // Link-local (incl. AWS/GCP/Azure metadata 169.254.169.254)
    _IpRange('172.16.0.0', 12),         // RFC 1918 Class B
    _IpRange('192.0.0.0', 24),          // IETF Protocol Assignments (incl. Oracle metadata 192.0.0.192)
    _IpRange('192.0.2.0', 24),          // RFC 5737 TEST-NET-1
    _IpRange('192.168.0.0', 16),        // RFC 1918 Class C
    _IpRange('198.18.0.0', 15),         // RFC 2544 Benchmark testing
    _IpRange('198.51.100.0', 24),       // RFC 5737 TEST-NET-2
    _IpRange('203.0.113.0', 24),        // RFC 5737 TEST-NET-3
    _IpRange('224.0.0.0', 4),           // Multicast (224.0.0.0/4)
    _IpRange('240.0.0.0', 4),           // Reserved (240.0.0.0/4)
    _IpRange('255.255.255.255', 32),    // Broadcast
  ];

  // Special internal & cloud metadata hostnames to block (exact match)
  static const Set<String> _blockedHostnames = {
    'localhost',
    'localhost.localdomain',
    'local',
    'internal',
    'intranet',
    'corp',
    'lan',
    'gateway',
    'router',
    'modem',
    'dhcp',
    'broadcasthost',
    'ip6-loopback',
    'ip6-localhost',
    'ip6-localnet',
    'ip6-mcastprefix',
    'ip6-allnodes',
    'ip6-allrouters',
    'ip6-allhosts',
    'metadata',
    'metadata.google.internal',
    'metadata.goog',
    'metadata.azure.com',
    'metadata.azure.internal',
    'metadata.aws.internal',
    'metadata.packet.net',
    'metadata.platformequinix.com',
    'instance-data',
    'instance-data.ec2.internal',
    'host.docker.internal',
    'gateway.docker.internal',
    'kubernetes.default',
    'kubernetes.default.svc',
  };

  // Internal/local TLD and DNS-rebinding suffixes to block
  static const List<String> _blockedSuffixes = [
    '.localhost',
    '.localdomain',
    '.local',
    '.internal',
    '.intranet',
    '.corp',
    '.lan',
    '.home',
    '.home.arpa',
    '.private',
    '.arpa',
    '.svc',
    '.cluster.local',
    '.docker.internal',
    '.invalid',
    '.test',
    '.goog',
    '.nip.io',
    '.xip.io',
    '.sslip.io',
    '.localtest.me',
    '.lvh.me',
    '.vcap.me',
    '.localho.st',
    '.rbndr.us',
    '.rebind.network',
    '.1u.ms',
    '.ceye.io',
    '.burpcollaborator.net',
    '.oastify.com',
    '.interact.sh',
    '.dnslog.cn',
  ];

  // Exact rebinding service root domains to block
  static const Set<String> _rebindingRootDomains = {
    'nip.io',
    'xip.io',
    'sslip.io',
    'localtest.me',
    'lvh.me',
    'vcap.me',
    'localho.st',
    'rbndr.us',
    'rebind.network',
    '1u.ms',
    'ceye.io',
    'burpcollaborator.net',
    'oastify.com',
    'interact.sh',
    'dnslog.cn',
  };

  // Subdomain labels indicative of localhost/DNS-rebinding attacks
  static const Set<String> _blockedLabels = {
    'localhost',
    'loopback',
    'localdomain',
    'ip6-loopback',
    'ip6-localhost',
    'broadcasthost',
    'rebind',
    'rebinding',
  };

  // File path patterns to prevent directory traversal
  static final List<RegExp> _dangerousPatterns = [
    RegExp(r'\.\./', caseSensitive: false), // Directory traversal
    RegExp(r'\.\\', caseSensitive: false), // Windows traversal
    RegExp(r'^/', caseSensitive: false), // Absolute path
    RegExp(r'^\\', caseSensitive: false), // Windows UNC path
    RegExp(r'[<>:"|?*]'), // Invalid filename characters
    RegExp(r'[\x00-\x1F]'), // Control characters
  ];

  /// Validates hostname for SSRF protection
  static String? validateHostname(String? hostname) {
    if (hostname == null || hostname.trim().isEmpty) {
      return 'Host is required';
    }

    final rawTrimmed = hostname.trim();

    // Iteratively URL-decode FIRST, rejecting invalid % escapes
    final decoded = _iterativelyDecode(rawTrimmed);
    if (decoded == null) {
      return 'Hostname contains invalid percent-encoding';
    }

    // Reject control characters or whitespace inside hostname
    if (RegExp(r'[\x00-\x1F\x7F\s]').hasMatch(rawTrimmed) ||
        RegExp(r'[\x00-\x1F\x7F\s]').hasMatch(decoded)) {
      return 'Hostname contains invalid whitespace or control characters';
    }

    // Length validation
    if (rawTrimmed.length > 253 || decoded.length > 253) {
      return 'Hostname too long (max 253 characters)';
    }

    // Prevent URL/protocol injection
    for (final form in [rawTrimmed, decoded]) {
      final lower = form.toLowerCase();
      if (lower.contains('http://') ||
          lower.contains('https://') ||
          lower.contains('ftp://') ||
          lower.contains('sftp://') ||
          lower.contains('://')) {
        return 'Protocol prefixes not allowed in hostname';
      }
      if (form.contains('/') || form.contains('\\') || form.contains('@')) {
        return 'Hostname cannot contain paths or credentials';
      }
    }

    // Handle IPv6 addresses (including bracketed [::1] and %zone IDs)
    // without ever passing IPv6 strings to the IPv4 _IpRange parser
    if (rawTrimmed.contains(':') || decoded.contains(':')) {
      final ipv6Error =
          _validateIpv6(rawTrimmed) ?? _validateIpv6(decoded);
      if (ipv6Error != null) {
        return ipv6Error;
      }
      // Valid public IPv6 — disallow raw colons if non-canonical, or accept
      return null;
    }

    // Check IPv4 and alternate IP notations (decimal, hex, octal, shorthand)
    // on both raw and decoded forms
    final ipValidation =
        _validateIpv4OrAlternateNotation(rawTrimmed) ??
        _validateIpv4OrAlternateNotation(decoded);
    if (ipValidation != null) {
      return ipValidation;
    }

    // Inspect parsed InternetAddress.rawAddress bytes (no DNS lookup)
    final rawValidation =
        _validateRawAddressBytes(rawTrimmed) ??
        _validateRawAddressBytes(decoded);
    if (rawValidation != null) {
      return rawValidation;
    }

    // Check internal hostnames, cloud metadata endpoints, and DNS rebinding
    final hostPolicyError =
        _validateHostnamePolicy(rawTrimmed) ??
        _validateHostnamePolicy(decoded);
    if (hostPolicyError != null) {
      return hostPolicyError;
    }

    // Check for hostname with embedded/obfuscated IP
    if (_containsObfuscatedIp(rawTrimmed) || _containsObfuscatedIp(decoded)) {
      return 'Obfuscated IP addresses not allowed';
    }

    // Basic hostname format validation (RFC 1123)
    if (!RegExp(r'^[a-zA-Z0-9]([a-zA-Z0-9\-\.]*[a-zA-Z0-9])?$')
        .hasMatch(rawTrimmed)) {
      return 'Invalid hostname format';
    }

    return null;
  }

  /// Validates IPv6 addresses using InternetAddress.rawAddress bytes
  static String? _validateIpv6(String input) {
    var candidate = input.trim();

    // Strip surrounding IPv6 URL brackets: [::1] -> ::1
    if (candidate.startsWith('[') && candidate.endsWith(']')) {
      candidate = candidate.substring(1, candidate.length - 1);
    } else if (candidate.contains('[') || candidate.contains(']')) {
      return 'Malformed bracketed IPv6 address';
    }

    // Strip zone ID (e.g., fe80::1%eth0 -> fe80::1)
    final zoneIndex = candidate.indexOf('%');
    if (zoneIndex != -1) {
      if (zoneIndex == candidate.length - 1) {
        return 'Hostname contains empty IPv6 zone ID';
      }
      candidate = candidate.substring(0, zoneIndex);
    }

    final addr = InternetAddress.tryParse(candidate);
    if (addr == null || addr.type != InternetAddressType.IPv6) {
      return 'Invalid IPv6 address or host:port format not allowed';
    }

    return _validateRawAddressBytes(candidate);
  }

  /// Validates IPv4 addresses and rejects non-canonical numeric/octal/hex/shorthand forms
  static String? _validateIpv4OrAlternateNotation(String input) {
    final trimmed = input.trim();

    // Reject pure decimal/octal integer IP notations (e.g., 2130706433, 3221225472, 025400000001)
    if (RegExp(r'^\d+$').hasMatch(trimmed)) {
      return 'Decimal/octal IP notation not allowed';
    }

    // Reject pure hexadecimal integer IP notations (e.g., 0x7F000001)
    if (RegExp(r'^0x[0-9a-fA-F]+$', caseSensitive: false).hasMatch(trimmed)) {
      return 'Hexadecimal IP notation not allowed';
    }

    // Any dotted string where every segment is numeric or hex (e.g. 127.1, 0177.0.0.1, 0x7f.0.0.1)
    if (RegExp(r'^(?:0x[0-9a-fA-F]+|\d+)(?:\.(?:0x[0-9a-fA-F]+|\d+))+$',
            caseSensitive: false)
        .hasMatch(trimmed)) {
      final parts = trimmed.split('.');

      // Must be canonical 4-octet dotted decimal
      if (parts.length != 4) {
        return 'Shorthand IP notation not allowed';
      }

      // Reject hex segments
      if (parts.any((p) => p.toLowerCase().startsWith('0x'))) {
        return 'Hexadecimal IP octets not allowed';
      }

      // Flag octal-encoded octets (leading zero with more than one digit);
      // a plain '0' octet (e.g. in 1.0.0.1) stays valid
      if (parts.any((o) => o.length > 1 && o.startsWith('0'))) {
        return 'Octal-encoded IP octets not allowed';
      }

      final ip = _parseIpv4Decimal(trimmed);
      if (ip == null) {
        return 'Invalid IPv4 address';
      }
      if (_isPrivateIpv4(ip)) {
        return 'Private IP addresses not allowed';
      }
      return null;
    }

    return null;
  }

  /// Blocks internal hostnames, cloud metadata hosts, single-label hosts, and DNS rebinding domains
  static String? _validateHostnamePolicy(String host) {
    var lower = host.toLowerCase().trim();
    // Normalize trailing FQDN dot (e.g. "localhost." -> "localhost")
    while (lower.endsWith('.')) {
      lower = lower.substring(0, lower.length - 1);
    }
    if (lower.isEmpty) {
      return 'Invalid hostname';
    }

    // Exact blocked internal & cloud metadata hostnames
    if (_blockedHostnames.contains(lower) || _rebindingRootDomains.contains(lower)) {
      return 'Local/internal or metadata hostnames not allowed';
    }

    // Block single-label (non-FQDN) hostnames (e.g., intranet, db, server, metadata)
    if (!lower.contains('.')) {
      return 'Single-label internal hostnames not allowed';
    }

    // Block cloud metadata subdomains (e.g., metadata.aws.com, metadata.google.internal)
    if (lower.startsWith('metadata.')) {
      return 'Cloud metadata endpoints not allowed';
    }

    // Block internal TLDs and DNS rebinding domain suffixes
    for (final suffix in _blockedSuffixes) {
      if (lower.endsWith(suffix)) {
        return 'Internal or DNS-rebinding domains not allowed';
      }
    }

    // Block localhost / rebinding labels anywhere in the domain (e.g., localhost.example.com)
    final labels = lower.split('.');
    for (final label in labels) {
      if (_blockedLabels.contains(label)) {
        return 'DNS rebinding or localhost subdomains not allowed';
      }
    }

    return null;
  }

  /// Iteratively URL-decodes until stable (max 5 passes).
  /// Returns null when decoding fails (invalid % escape / malformed UTF-8).
  static String? _iterativelyDecode(String input) {
    var current = input;
    for (var i = 0; i < 5; i++) {
      String next;
      try {
        next = Uri.decodeComponent(current);
      } on FormatException {
        return null;
      } on ArgumentError {
        return null;
      }
      if (next == current) break;
      current = next;
    }
    return current;
  }

  /// Inspects InternetAddress.rawAddress bytes (no DNS lookup) for
  /// IPv4 private/reserved ranges and IPv6 loopback, unspecified,
  /// ULA, link-local, site-local, multicast, documentation, and IPv4-embedded private ranges.
  static String? _validateRawAddressBytes(String host) {
    final addr = InternetAddress.tryParse(host);
    if (addr == null) return null;

    final raw = addr.rawAddress;

    if (addr.type == InternetAddressType.IPv4) {
      return _isPrivateOrReservedIpv4Bytes(raw)
          ? 'Private/reserved IP addresses not allowed'
          : null;
    }

    // IPv6: 16 raw address bytes
    final isLoopback = raw[15] == 1 && raw.sublist(0, 15).every((b) => b == 0);
    final isUnspecified = raw.every((b) => b == 0);
    final isUla = (raw[0] & 0xFE) == 0xFC; // fc00::/7 (includes fd00:ec2::254)
    final isLinkLocal = raw[0] == 0xFE && (raw[1] & 0xC0) == 0x80; // fe80::/10
    final isSiteLocal = raw[0] == 0xFE && (raw[1] & 0xC0) == 0xC0; // fec0::/10
    final isMulticast = raw[0] == 0xFF; // ff00::/8
    final isDocumentation = raw[0] == 0x20 &&
        raw[1] == 0x01 &&
        raw[2] == 0x0D &&
        raw[3] == 0xB8; // 2001:db8::/32

    if (isLoopback ||
        isUnspecified ||
        isUla ||
        isLinkLocal ||
        isSiteLocal ||
        isMulticast ||
        isDocumentation) {
      return 'Private/reserved IPv6 addresses not allowed';
    }

    // IPv4-mapped (::ffff:a.b.c.d / ::ffff:7f00:1)
    if (raw[10] == 0xFF &&
        raw[11] == 0xFF &&
        raw.sublist(0, 10).every((b) => b == 0)) {
      if (_isPrivateOrReservedIpv4Bytes(raw.sublist(12))) {
        return 'IPv4-mapped private IP addresses not allowed';
      }
    }

    // IPv4-compatible (::a.b.c.d)
    if (raw.sublist(0, 12).every((b) => b == 0)) {
      if (_isPrivateOrReservedIpv4Bytes(raw.sublist(12))) {
        return 'IPv4-compatible private IP addresses not allowed';
      }
    }

    // IPv4-translated (::ffff:0:a.b.c.d)
    if (raw[8] == 0xFF &&
        raw[9] == 0xFF &&
        raw[10] == 0 &&
        raw[11] == 0 &&
        raw.sublist(0, 8).every((b) => b == 0)) {
      if (_isPrivateOrReservedIpv4Bytes(raw.sublist(12))) {
        return 'IPv4-translated private IP addresses not allowed';
      }
    }

    // NAT64 (64:ff9b::/96)
    if (raw[0] == 0x00 &&
        raw[1] == 0x64 &&
        raw[2] == 0xFF &&
        raw[3] == 0x9B &&
        raw.sublist(4, 12).every((b) => b == 0)) {
      if (_isPrivateOrReservedIpv4Bytes(raw.sublist(12))) {
        return 'NAT64 embedded private IP addresses not allowed';
      }
    }

    // 6to4 (2002::/16)
    if (raw[0] == 0x20 && raw[1] == 0x02) {
      if (_isPrivateOrReservedIpv4Bytes(raw.sublist(2, 6))) {
        return '6to4 embedded private IP addresses not allowed';
      }
    }

    return null;
  }

  static bool _isPrivateOrReservedIpv4Bytes(List<int> raw) {
    final o1 = raw[0], o2 = raw[1], o3 = raw[2];
    return o1 == 0 ||
        o1 == 10 ||
        o1 == 127 ||
        (o1 == 100 && o2 >= 64 && o2 <= 127) ||
        (o1 == 169 && o2 == 254) ||
        (o1 == 172 && o2 >= 16 && o2 <= 31) ||
        (o1 == 192 && o2 == 0 && o3 == 0) ||
        (o1 == 192 && o2 == 0 && o3 == 2) ||
        (o1 == 192 && o2 == 168) ||
        (o1 == 198 && (o2 == 18 || o2 == 19)) ||
        (o1 == 198 && o2 == 51 && o3 == 100) ||
        (o1 == 203 && o2 == 0 && o3 == 113) ||
        o1 >= 224;
  }

  /// Checks for obfuscated IP in hostname (e.g., 127-0-0-1.example.com, 0x7f000001.example.com)
  static bool _containsObfuscatedIp(String hostname) {
    // Pattern: 127-0-0-1 or 127_0_0_1 or 127.0.0.1 embedded in hostname
    final sepNotation =
        RegExp(r'(?:^|[.\-_])(\d{1,3})[.\-_](\d{1,3})[.\-_](\d{1,3})[.\-_](\d{1,3})(?:$|[.\-_])');
    for (final match in sepNotation.allMatches(hostname)) {
      final octets = [
        int.parse(match.group(1)!),
        int.parse(match.group(2)!),
        int.parse(match.group(3)!),
        int.parse(match.group(4)!),
      ];
      if (octets.every((o) => o >= 0 && o <= 255)) {
        final ip = _ipv4ToInt(octets[0], octets[1], octets[2], octets[3]);
        if (_isPrivateIpv4(ip)) return true;
      }
    }

    // Hex embedded: 0x7f000001.example.com
    final hexEmbedded =
        RegExp(r'\b(0x[0-9a-fA-F]{1,8})\b', caseSensitive: false);
    for (final hexMatch in hexEmbedded.allMatches(hostname)) {
      final num = int.tryParse(hexMatch.group(1)!.substring(2), radix: 16);
      if (num != null && num >= 0 && num <= 0xFFFFFFFF && _isPrivateIpv4(num)) {
        return true;
      }
    }

    // Bare 8-char hex label (e.g. 7f000001.example.com)
    for (final label in hostname.toLowerCase().split('.')) {
      if (RegExp(r'^[0-9a-f]{8}$').hasMatch(label)) {
        final num = int.tryParse(label, radix: 16);
        if (num != null && _isPrivateIpv4(num)) return true;
      }
      // Decimal/octal integer IP embedded as a subdomain label (e.g. 2130706433.example.com)
      if (RegExp(r'^\d{8,12}$').hasMatch(label)) {
        final dec = int.tryParse(label);
        if (dec != null && dec >= 0 && dec <= 0xFFFFFFFF && _isPrivateIpv4(dec)) {
          return true;
        }
        if (RegExp(r'^0[0-7]{7,}$').hasMatch(label)) {
          final oct = int.tryParse(label, radix: 8);
          if (oct != null && oct >= 0 && oct <= 0xFFFFFFFF) {
            return true;
          }
        }
      }
    }

    // Zero-padded: 00000000.example.com
    final zeroPadded = RegExp(r'\b(0{8,})\b');
    final zeroMatch = zeroPadded.firstMatch(hostname);
    if (zeroMatch != null) {
      final num = int.tryParse(zeroMatch.group(1)!);
      if (num != null && num == 0) return true;
    }

    return false;
  }

  static int? _parseIpv4Decimal(String input) {
    final parts = input.split('.');
    if (parts.length != 4) return null;
    try {
      final octets = parts.map(int.parse).toList();
      if (octets.every((o) => o >= 0 && o <= 255)) {
        return _ipv4ToInt(octets[0], octets[1], octets[2], octets[3]);
      }
    } catch (_) {}
    return null;
  }

  static int _ipv4ToInt(int a, int b, int c, int d) =>
      (a << 24) | (b << 16) | (c << 8) | d;

  static bool _isPrivateIpv4(int ip) {
    for (final range in _privateNetworks) {
      if (range.contains(ip)) return true;
    }
    return false;
  }

  /// Validates port number
  static String? validatePort(String? port) {
    if (port == null || port.trim().isEmpty) {
      return 'Port is required';
    }

    final portNum = int.tryParse(port.trim());
    if (portNum == null) {
      return 'Invalid port number';
    }

    if (portNum < 1 || portNum > 65535) {
      return 'Port must be between 1 and 65535';
    }

    // Block common administrative ports (except for specific protocols)
    final blockedPorts = {22, 23, 25, 53, 135, 139, 445, 993, 995};
    if (blockedPorts.contains(portNum)) {
      return 'Port $portNum is not allowed for security reasons';
    }

    return null;
  }

  /// Validates username
  static String? validateUsername(String? username) {
    if (username == null || username.trim().isEmpty) {
      return 'Username is required';
    }

    // Reject control characters BEFORE trimming (so leading/trailing \n, \r, \t cannot slip past)
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(username)) {
      return 'Username contains control characters';
    }

    final trimmed = username.trim();

    // Reject IIS-style %uXXXX or \uXXXX escapes and any percent-encoded sequences
    if (RegExp(r'%[0-9a-fA-F]{2}|%u[0-9a-fA-F]{4}|\\u[0-9a-fA-F]{4}',
            caseSensitive: false)
        .hasMatch(trimmed)) {
      return 'Username cannot contain encoded characters';
    }

    // Iteratively URL-decode to catch malformed or multi-encoded injection payloads
    final decoded = _iterativelyDecode(trimmed);
    if (decoded == null) {
      return 'Username contains invalid percent-encoding';
    }

    // Length validation
    if (trimmed.length > 255 || decoded.length > 255) {
      return 'Username too long (max 255 characters)';
    }

    for (final form in [trimmed, decoded]) {
      // Prevent control character injection (newlines, tabs, null bytes, etc.)
      if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(form)) {
        return 'Username contains control characters';
      }

      // Prevent command injection
      if (RegExp(r'[;&|`$()<>]').hasMatch(form)) {
        return 'Username contains invalid characters';
      }

      // Prevent path traversal
      if (form.contains('/') || form.contains('\\') || form.contains('..')) {
        return 'Username cannot contain paths';
      }
    }

    return null;
  }

  /// Validates password
  static String? validatePassword(String? password) {
    if (password == null || password.isEmpty) {
      return 'Password is required';
    }

    // Length validation (reasonable minimum)
    if (password.length < 4) {
      return 'Password too short (minimum 4 characters)';
    }
    if (password.length > 1000) {
      return 'Password too long (max 1000 characters)';
    }

    // Prevent control characters
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(password)) {
      return 'Password contains invalid characters';
    }

    return null;
  }

  /// Validates file path for directory traversal
  static String? validateFilePath(String? path) {
    if (path == null || path.trim().isEmpty) {
      return 'Path is required';
    }

    final trimmed = path.trim();

    // Iteratively URL-decode FIRST, rejecting invalid % escapes
    // (also rejects non-standard %u002f-style escapes), then validate
    // both the raw and the fully decoded form
    final decoded = _iterativelyDecode(trimmed);
    if (decoded == null) {
      return 'Path contains invalid percent-encoding';
    }

    // Unicode homoglyph defense: reject non-ASCII characters so
    // fullwidth dots/slashes (．/／) and look-alike codepoints cannot
    // bypass the traversal patterns below
    final formsToCheck = [trimmed, decoded];
    for (final form in formsToCheck) {
      if (form.runes.any((r) => r > 0x7F)) {
        return 'Path contains non-ASCII characters';
      }

      // Check for dangerous patterns
      for (final pattern in _dangerousPatterns) {
        if (pattern.hasMatch(form)) {
          return 'Path contains invalid characters or patterns';
        }
      }
    }

    // Prevent extremely long paths
    if (trimmed.isEmpty || trimmed.length > 4096 || decoded.length > 4096) {
      return 'Path too long';
    }

    return null;
  }

  /// Validates WebDAV URL format
  static String? validateWebDavUrl(String? url) {
    if (url == null || url.trim().isEmpty) {
      return 'URL is required';
    }

    final trimmed = url.trim();

    // Basic URL format validation
    if (!RegExp(r'^https://', caseSensitive: false).hasMatch(trimmed)) {
      return 'WebDAV URL must use HTTPS for security. URL must start with https://';
    }

    // Prevent localhost in URLs
    if (RegExp(r'https?://(localhost|127\.0\.0\.1|0\.0\.0\.0|::1)',
            caseSensitive: false)
        .hasMatch(trimmed)) {
      return 'Local URLs not allowed';
    }

    // Check for private IP in URL
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.host.isNotEmpty) {
      final hostnameValidation = validateHostname(uri.host);
      if (hostnameValidation != null) {
        return 'Invalid URL: $hostnameValidation';
      }
    }

    return null;
  }

  /// Sanitizes input for safe logging
  static String sanitizeForLogging(String input) {
    if (input.isEmpty) return '[empty]';

    // Remove sensitive patterns
    String sanitized = input;
    sanitized = sanitized.replaceAll(
        RegExp(r'password=.+$', caseSensitive: false), 'password=[REDACTED]');
    sanitized = sanitized.replaceAll(
        RegExp(r'token=.+$', caseSensitive: false), 'token=[REDACTED]');
    sanitized = sanitized.replaceAll(
        RegExp(r'key=.+$', caseSensitive: false), 'key=[REDACTED]');

    // Limit length for logging
    if (sanitized.length > 100) {
      sanitized = '${sanitized.substring(0, 100)}...[TRUNCATED]';
    }

    return sanitized;
  }

  /// Validates display name
  static String? validateDisplayName(String? displayName) {
    if (displayName != null && displayName.trim().isNotEmpty) {
      final trimmed = displayName.trim();

      if (trimmed.length > 100) {
        return 'Display name too long (max 100 characters)';
      }

      // Prevent HTML/script injection
      if (RegExp(r'<[^>]*>', caseSensitive: false).hasMatch(trimmed)) {
        return 'Display name contains invalid characters';
      }
    }
    return null;
  }
}

class _IpRange {
  final String network;
  final int prefixLen;
  final int _networkInt;
  final int _mask;

  _IpRange(this.network, this.prefixLen)
      : _networkInt = _parseNetwork(network),
        _mask = prefixLen == 0
            ? 0
            : ((0xFFFFFFFF << (32 - prefixLen)) & 0xFFFFFFFF);

  static int _parseNetwork(String ip) {
    final parts = ip.split('.');
    return (int.parse(parts[0]) << 24) |
        (int.parse(parts[1]) << 16) |
        (int.parse(parts[2]) << 8) |
        int.parse(parts[3]);
  }

  bool contains(int ip) => (ip & _mask) == _networkInt;
}