/// lib/utils/input_validation.dart
/// Utilities for validating user input to prevent security issues

import 'dart:io';

class InputValidation {
  // Private networks to prevent SSRF attacks (RFC 1918, RFC 6598, RFC 2544, RFC 5737, etc.)
  // Using CIDR ranges for proper IP range validation
  static final List<_IpRange> _privateNetworks = [
    _IpRange('10.0.0.0', 8),           // RFC 1918 Class A
    _IpRange('172.16.0.0', 12),         // RFC 1918 Class B
    _IpRange('192.168.0.0', 16),        // RFC 1918 Class C
    _IpRange('127.0.0.0', 8),           // Loopback
    _IpRange('169.254.0.0', 16),        // Link-local
    _IpRange('100.64.0.0', 10),         // RFC 6598 CGNAT
    _IpRange('198.18.0.0', 15),         // RFC 2544 Benchmark testing
    _IpRange('198.19.0.0', 16),         // RFC 2544
    _IpRange('203.0.113.0', 24),        // RFC 5737 TEST-NET-3
    _IpRange('224.0.0.0', 4),           // Multicast (224.0.0.0/4)
    _IpRange('240.0.0.0', 4),           // Reserved (240.0.0.0/4)
    _IpRange('255.255.255.255', 32),    // Broadcast
  ];

  // IPv6 private/special ranges
  static final List<_IpRange> _privateNetworksV6 = [
    _IpRange('::1', 128),               // Loopback
    _IpRange('::', 128),                // Unspecified
    _IpRange('fe80::', 10),             // Link-local
    _IpRange('fc00::', 7),              // Unique local (ULA)
    _IpRange('ff00::', 8),              // Multicast
  ];

  // Special hostnames to block
  static final List<String> _blockedHostnames = [
    'localhost',
    'local',
    'internal',
    'gateway',
    'router',
    'modem',
    'dhcp',
    'broadcasthost',
    'ip6-loopback',
    'ip6-localnet',
    'ip6-mcastprefix',
    'ip6-allnodes',
    'ip6-allrouters',
    'ip6-allhosts',
  ];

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

    var trimmed = hostname.trim();

    // Iteratively URL-decode FIRST, rejecting invalid % escapes
    final decoded = _iterativelyDecode(trimmed);
    if (decoded == null) {
      return 'Hostname contains invalid percent-encoding';
    }

    // Length validation
    if (trimmed.length > 253 || decoded.length > 253) {
      return 'Hostname too long (max 253 characters)';
    }

    // Strip %<zone> only for IPv6 hosts (containing ':')
    if (trimmed.contains(':')) {
      final zoneStart = trimmed.indexOf('%');
      if (zoneStart != -1) {
        if (zoneStart == trimmed.length - 1) {
          return 'Hostname contains empty IPv6 zone ID';
        }
        trimmed = trimmed.substring(0, zoneStart);
      }
    }

    // Check for blocked hostnames (exact match)
    final lowerTrimmed = trimmed.toLowerCase();
    for (final blocked in _blockedHostnames) {
      if (lowerTrimmed == blocked) {
        return 'Local/internal hostnames not allowed';
      }
    }

    // Check if it's an IP address (IPv4 or IPv6) in various notations,
    // on both the raw and the decoded form
    final ipValidation = _validateIpAddress(trimmed) ?? _validateIpAddress(decoded);
    if (ipValidation != null) {
      return ipValidation;
    }

    // Inspect parsed InternetAddress.rawAddress bytes for IPv6
    // loopback/ULA/link-local and IPv4-mapped private ranges
    final rawValidation =
        _validateRawAddressBytes(trimmed) ?? _validateRawAddressBytes(decoded);
    if (rawValidation != null) {
      return rawValidation;
    }

    // Check for hostname with embedded IP in various notations (e.g., 127-0-0-1.example.com, 0x7f000001.example.com)
    if (_containsObfuscatedIp(trimmed) || _containsObfuscatedIp(decoded)) {
      return 'Obfuscated IP addresses not allowed';
    }

    // Basic hostname format validation (RFC 1123)
    if (!RegExp(r'^[a-zA-Z0-9]([a-zA-Z0-9\-\.]*[a-zA-Z0-9])?$').hasMatch(trimmed)) {
      return 'Invalid hostname format';
    }

    // Prevent URL injection
    if (trimmed.contains('http://') || trimmed.contains('https://') ||
        trimmed.contains('ftp://') || trimmed.contains('sftp://') ||
        trimmed.contains('://')) {
      return 'Protocol prefixes not allowed in hostname';
    }

    // Prevent path injection in hostname
    if (trimmed.contains('/') || trimmed.contains('\\')) {
      return 'Hostname cannot contain paths';
    }

    return null;
  }

  /// Validates IP address (IPv4 in various notations, IPv6) against private/special ranges
  static String? _validateIpAddress(String input) {
    // IPv4 dotted decimal
    if (RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(input)) {
      // Flag octal-encoded octets (leading zero, more than one digit);
      // a plain '0' octet (e.g. in 1.0.0.1) stays valid
      if (input.split('.').any((o) => o.length > 1 && o.startsWith('0'))) {
        return 'Octal-encoded IP octets not allowed';
      }
      final ip = _parseIpv4Decimal(input);
      if (ip != null && _isPrivateIpv4(ip)) {
        return 'Private IP addresses not allowed';
      }
      return null;
    }

    // IPv4 decimal notation (e.g., 2130706433 = 127.0.0.1)
    if (RegExp(r'^\d+$').hasMatch(input)) {
      final num = int.tryParse(input);
      if (num != null && num >= 0 && num <= 0xFFFFFFFF) {
        final ip = _decimalToIpv4(num);
        if (_isPrivateIpv4(ip)) {
          return 'Private IP addresses not allowed';
        }
      }
      return null;
    }

    // IPv4 hex notation (e.g., 0x7F000001 = 127.0.0.1)
    if (RegExp(r'^0x[0-9a-fA-F]+$', caseSensitive: false).hasMatch(input)) {
      final num = int.tryParse(input.substring(2), radix: 16);
      if (num != null && num >= 0 && num <= 0xFFFFFFFF) {
        final ip = _decimalToIpv4(num);
        if (_isPrivateIpv4(ip)) {
          return 'Private IP addresses not allowed';
        }
      }
      return null;
    }

    // IPv4 octal notation (e.g., 017700000001 = 127.0.0.1)
    if (RegExp(r'^0[0-7]+$').hasMatch(input)) {
      final num = int.tryParse(input, radix: 8);
      if (num != null && num >= 0 && num <= 0xFFFFFFFF) {
        final ip = _decimalToIpv4(num);
        if (_isPrivateIpv4(ip)) {
          return 'Private IP addresses not allowed';
        }
      }
      return null;
    }

    // IPv6
    if (input.contains(':')) {
      final ip = _parseIpv6(input);
      if (ip != null) {
        return 'Private IP addresses not allowed';
      }
      return null;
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
  /// IPv4 RFC1918/loopback/link-local/CGNAT and IPv6 loopback, unspecified,
  /// ULA, link-local, multicast and IPv4-mapped private ranges.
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
    final isUla = raw[0] == 0xFC || raw[0] == 0xFD;
    final isLinkLocal = raw[0] == 0xFE && (raw[1] & 0xC0) == 0x80;
    final isMulticast = raw[0] == 0xFF;

    if (isLoopback || isUnspecified || isUla || isLinkLocal || isMulticast) {
      return 'Private/reserved IPv6 addresses not allowed';
    }

    // IPv4-mapped (::ffff:a.b.c.d): check the embedded IPv4 bytes
    if (raw[10] == 0xFF &&
        raw[11] == 0xFF &&
        raw.sublist(0, 10).every((b) => b == 0)) {
      if (_isPrivateOrReservedIpv4Bytes(raw.sublist(12))) {
        return 'IPv4-mapped private IP addresses not allowed';
      }
    }

    return null;
  }

  static bool _isPrivateOrReservedIpv4Bytes(List<int> raw) {
    final o1 = raw[0], o2 = raw[1];
    return o1 == 0 ||
        o1 == 10 ||
        o1 == 127 ||
        (o1 == 100 && o2 >= 64 && o2 <= 127) ||
        (o1 == 169 && o2 == 254) ||
        (o1 == 172 && o2 >= 16 && o2 <= 31) ||
        (o1 == 192 && o2 == 168) ||
        (o1 == 198 && (o2 == 18 || o2 == 19)) ||
        o1 >= 224;
  }

  /// Checks for obfuscated IP in hostname (e.g., 127-0-0-1.example.com, 0x7f000001.example.com)
  static bool _containsObfuscatedIp(String hostname) {
    // Pattern: 127-0-0-1 or 127_0_0_1 or 127.0.0.1 embedded in hostname
    final dashNotation = RegExp(r'\b(\d{1,3})[.-_](\d{1,3})[.-_](\d{1,3})[.-_](\d{1,3})\b');
    final match = dashNotation.firstMatch(hostname);
    if (match != null) {
      final octets = [int.parse(match.group(1)!), int.parse(match.group(2)!),
                      int.parse(match.group(3)!), int.parse(match.group(4)!)];
      if (octets.every((o) => o >= 0 && o <= 255)) {
        final ip = _ipv4ToInt(octets[0], octets[1], octets[2], octets[3]);
        if (_isPrivateIpv4(ip)) return true;
      }
    }

    // Hex/octal embedded: 0x7f000001.example.com or 017700000001.example.com
    final hexEmbedded = RegExp(r'\b(0x[0-9a-fA-F]{8})\b');
    final hexMatch = hexEmbedded.firstMatch(hostname);
    if (hexMatch != null) {
      final num = int.tryParse(hexMatch.group(1)!.substring(2), radix: 16);
      if (num != null && num >= 0 && num <= 0xFFFFFFFF && _isPrivateIpv4(num)) return true;
    }

    final octalEmbedded = RegExp(r'\b(0[0-7]{11})\b');
    final octalMatch = octalEmbedded.firstMatch(hostname);
    if (octalMatch != null) {
      final num = int.tryParse(octalMatch.group(1)!, radix: 8);
      if (num != null && num >= 0 && num <= 0xFFFFFFFF && _isPrivateIpv4(num)) return true;
    }

    // Zero-padded: 00000000.example.com
    final zeroPadded = RegExp(r'\b(0{8,})\b');
    final zeroMatch = zeroPadded.firstMatch(hostname);
    if (zeroMatch != null) {
      final num = int.tryParse(zeroMatch.group(1)!);
      if (num != null && num == 0) return true; // 0.0.0.0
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

  static int _ipv4ToInt(int a, int b, int c, int d) => (a << 24) | (b << 16) | (c << 8) | d;

  static int _decimalToIpv4(int num) => num;

  static bool _isPrivateIpv4(int ip) {
    for (final range in _privateNetworks) {
      if (range.contains(ip)) return true;
    }
    return false;
  }

  static String? _parseIpv6(String input) {
    // Simplified IPv6 parsing - just check for special ranges
    // Full IPv6 parsing is complex; we check against known private ranges by prefix
    for (final range in _privateNetworksV6) {
      if (_ipv6PrefixMatch(input, range)) return range.network;
    }
    return null;
  }

  static bool _ipv6PrefixMatch(String ip, _IpRange range) {
    // Expand IPv6 to full form and check prefix
    final expanded = _expandIpv6(ip);
    final networkExpanded = _expandIpv6(range.network);
    if (expanded == null || networkExpanded == null) return false;
    return expanded.startsWith(networkExpanded.substring(0, range.prefixLen ~/ 4));
  }

  static String? _expandIpv6(String ip) {
    if (!ip.contains(':')) return null;
    final parts = ip.split(':');
    final expanded = <String>[];
    var compressed = false;
    for (final part in parts) {
      if (part.isEmpty) {
        if (compressed) continue;
        compressed = true;
        // Fill with zeros to make 8 groups
        while (expanded.length + (parts.length - parts.indexOf(part) - 1) < 8) {
          expanded.add('0000');
        }
      } else {
        expanded.add(part.padLeft(4, '0'));
      }
    }
    while (expanded.length < 8) expanded.add('0000');
    return expanded.join();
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

    final trimmed = username.trim();

    // Length validation
    if (trimmed.length < 1) {
      return 'Username cannot be empty';
    }
    if (trimmed.length > 255) {
      return 'Username too long (max 255 characters)';
    }

    // Prevent control character injection (newlines, tabs, etc.)
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(trimmed)) {
      return 'Username contains control characters';
    }

    // Prevent command injection
    if (RegExp(r'[;&|`$()]').hasMatch(trimmed)) {
      return 'Username contains invalid characters';
    }

    // Prevent path traversal
    if (trimmed.contains('/') || trimmed.contains('\\') || trimmed.contains('..')) {
      return 'Username cannot contain paths';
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
    if (RegExp(r'https?://(localhost|127\.0\.0\.1|0\.0\.0\.0|::1)', caseSensitive: false).hasMatch(trimmed)) {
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
    sanitized = sanitized.replaceAll(RegExp(r'password=.+$', caseSensitive: false), 'password=[REDACTED]');
    sanitized = sanitized.replaceAll(RegExp(r'token=.+$', caseSensitive: false), 'token=[REDACTED]');
    sanitized = sanitized.replaceAll(RegExp(r'key=.+$', caseSensitive: false), 'key=[REDACTED]');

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
        _mask = prefixLen == 0 ? 0 : (0xFFFFFFFF << (32 - prefixLen));

  static int _parseNetwork(String ip) {
    final parts = ip.split('.');
    return (int.parse(parts[0]) << 24) | (int.parse(parts[1]) << 16) |
           (int.parse(parts[2]) << 8) | int.parse(parts[3]);
  }

  bool contains(int ip) => (ip & _mask) == _networkInt;
}