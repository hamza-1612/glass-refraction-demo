import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wifi_share/src/format.dart';

void main() {
  test('network name always starts with DIRECT-xy and fits 32 bytes', () {
    final code = randomCode(Random(1), 2);
    expect(code.length, 2);
    final name = buildNetworkName(code, 'WiFiShare');
    expect(name, matches(RegExp(r'^DIRECT-[A-Za-z0-9]{2}-WiFiShare$')));
    expect(buildNetworkName(code, '  '), 'DIRECT-$code');
    final longest = buildNetworkName(code, 'a' * maxLabelBytes);
    expect(utf8.encode(longest).length, 32);
  });

  test('label validation counts UTF-8 bytes', () {
    expect(validateLabel('a' * maxLabelBytes), isNull);
    expect(validateLabel('a' * (maxLabelBytes + 1)), isNotNull);
    expect(validateLabel('ب' * 11), isNull); // 22 bytes
    expect(validateLabel('ب' * 12), isNotNull);
  });

  test('password validation', () {
    expect(validatePassword('1234567'), isNotNull);
    expect(validatePassword('12345678'), isNull);
    expect(validatePassword('a' * 64), isNotNull);
    expect(validatePassword('كلمةسرطويلة'), isNotNull);
    expect(validatePassword(randomPassword(Random(3))), isNull);
  });

  test('port validation', () {
    expect(validatePort('8282'), isNull);
    expect(validatePort('80'), isNotNull);
    expect(validatePort('70000'), isNotNull);
    expect(validatePort('abc'), isNotNull);
  });

  test('wifi QR payload escapes special characters', () {
    expect(
      wifiQrPayload(r'DIRECT-ab-My;Net', r'pa:ss,w"o\rd'),
      r'WIFI:T:WPA;S:DIRECT-ab-My\;Net;P:pa\:ss\,w\"o\\rd;;',
    );
  });

  test('formatting', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1536), '1.50 KB');
    expect(formatBytes(15 * 1024 * 1024), '15.0 MB');
    expect(formatBytes(300 * 1024 * 1024), '300 MB');
    expect(formatRate(2048), '2.00 KB/s');
    expect(formatRate(double.nan), '0 B/s');
    expect(
      formatDuration(const Duration(hours: 1, minutes: 2, seconds: 3)),
      '01:02:03',
    );
  });
}
