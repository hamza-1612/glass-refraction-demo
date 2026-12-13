import 'dart:convert';
import 'dart:math';

const _codeChars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';

/// Android requires Wi-Fi Direct network names to start with "DIRECT-xy".
const networkPrefix = 'DIRECT-';

/// SSIDs are limited to 32 bytes; "DIRECT-xy-" uses 10 of them.
const maxLabelBytes = 32 - 10;

String randomCode(Random random, int length) => List.generate(
  length,
  (_) => _codeChars[random.nextInt(_codeChars.length)],
).join();

String randomPassword(Random random) => randomCode(random, 10);

String buildNetworkName(String code, String label) {
  final l = label.trim();
  return l.isEmpty ? '$networkPrefix$code' : '$networkPrefix$code-$l';
}

String? validateLabel(String label) {
  final l = label.trim();
  if (utf8.encode(l).length > maxLabelBytes) {
    return 'الاسم طويل: الحد $maxLabelBytes حرفاً إنجليزياً (العربي يأخذ ضعف المساحة)';
  }
  if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(l)) {
    return 'الاسم يحتوي رموزاً غير مسموحة';
  }
  return null;
}

String? validatePassword(String password) {
  if (password.length < 8) return 'كلمة المرور 8 أحرف على الأقل';
  if (password.length > 63) return 'كلمة المرور 63 حرفاً كحد أقصى';
  if (!RegExp(r'^[\x20-\x7E]+$').hasMatch(password)) {
    return 'استخدم أحرفاً وأرقاماً ورموزاً إنجليزية فقط';
  }
  return null;
}

String? validatePort(String value) {
  final n = int.tryParse(value.trim());
  if (n == null || n < 1024 || n > 65535) return 'المنفذ رقم بين 1024 و 65535';
  return null;
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  final digits = value >= 100 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[i]}';
}

String formatRate(double bytesPerSecond) =>
    '${formatBytes(bytesPerSecond.isFinite ? max(0, bytesPerSecond.round()) : 0)}/s';

String formatDuration(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  return '${two(h)}:${two(m)}:${two(s)}';
}

String _escapeWifi(String value) =>
    value.replaceAllMapped(RegExp(r'([\\;,:"])'), (m) => '\\${m[1]}');

/// Standard Wi-Fi QR payload; phone cameras join the network when scanned.
String wifiQrPayload(String ssid, String password) =>
    'WIFI:T:WPA;S:${_escapeWifi(ssid)};P:${_escapeWifi(password)};;';
