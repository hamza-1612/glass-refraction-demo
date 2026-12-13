import 'package:flutter/services.dart';

enum ShareState { stopped, starting, running, error }

class HotspotStatus {
  const HotspotStatus({
    this.state = ShareState.stopped,
    this.errorCode,
    this.errorDetail,
    this.ssid,
    this.passphrase,
    this.ip,
    this.port = 0,
    this.devices = const [],
    this.startedAt,
    this.bytesUp = 0,
    this.bytesDown = 0,
    this.activeConnections = 0,
    this.proxyClients = 0,
  });

  factory HotspotStatus.fromMap(Map<Object?, Object?> map) {
    final started = (map['startedAt'] as num?)?.toInt() ?? 0;
    return HotspotStatus(
      state: switch (map['status']) {
        'starting' => ShareState.starting,
        'running' => ShareState.running,
        'error' => ShareState.error,
        _ => ShareState.stopped,
      },
      errorCode: map['errorCode'] as String?,
      errorDetail: map['errorDetail'] as String?,
      ssid: map['ssid'] as String?,
      passphrase: map['passphrase'] as String?,
      ip: map['ip'] as String?,
      port: (map['port'] as num?)?.toInt() ?? 0,
      devices: ((map['devices'] as List?) ?? const [])
          .whereType<String>()
          .toList(),
      startedAt: started > 0
          ? DateTime.fromMillisecondsSinceEpoch(started)
          : null,
      bytesUp: (map['bytesUp'] as num?)?.toInt() ?? 0,
      bytesDown: (map['bytesDown'] as num?)?.toInt() ?? 0,
      activeConnections: (map['activeConnections'] as num?)?.toInt() ?? 0,
      proxyClients: (map['proxyClients'] as num?)?.toInt() ?? 0,
    );
  }

  final ShareState state;
  final String? errorCode;
  final String? errorDetail;
  final String? ssid;
  final String? passphrase;
  final String? ip;
  final int port;
  final List<String> devices;
  final DateTime? startedAt;
  final int bytesUp;
  final int bytesDown;
  final int activeConnections;
  final int proxyClients;

  /// Wi-Fi Direct reports joined devices; the proxy count covers devices
  /// whose names the system hides.
  int get connectedDevices =>
      devices.length > proxyClients ? devices.length : proxyClients;
}

class Requirements {
  const Requirements({
    this.wifiDirect = true,
    this.wifiEnabled = true,
    this.permissionsGranted = true,
    this.locationRequired = false,
    this.locationEnabled = true,
    this.upstream = 'wifi',
    this.customNetwork = true,
  });

  factory Requirements.fromMap(Map<Object?, Object?> map) => Requirements(
    wifiDirect: map['wifiDirect'] as bool? ?? true,
    wifiEnabled: map['wifiEnabled'] as bool? ?? true,
    permissionsGranted: map['permissionsGranted'] as bool? ?? false,
    locationRequired: map['locationRequired'] as bool? ?? false,
    locationEnabled: map['locationEnabled'] as bool? ?? true,
    upstream: map['upstream'] as String? ?? 'none',
    customNetwork: map['customNetwork'] as bool? ?? true,
  );

  final bool wifiDirect;
  final bool wifiEnabled;
  final bool permissionsGranted;
  final bool locationRequired;
  final bool locationEnabled;
  final String upstream;
  final bool customNetwork;
}

class SavedSettings {
  const SavedSettings({
    required this.label,
    required this.code,
    required this.password,
    required this.band,
    required this.port,
  });

  final String label;
  final String code;
  final String password;
  final String band;
  final int port;
}

/// Talks to MainActivity.kt over a method channel.
class HotspotApi {
  const HotspotApi();

  static const channel = MethodChannel('wifi_share/control');

  Future<Requirements> requirements() async {
    final map = await channel.invokeMapMethod<Object?, Object?>('requirements');
    return Requirements.fromMap(map ?? const {});
  }

  Future<bool> requestPermissions() async =>
      await channel.invokeMethod<bool>('requestPermissions') ?? false;

  Future<HotspotStatus> status() async {
    final map = await channel.invokeMapMethod<Object?, Object?>('status');
    return HotspotStatus.fromMap(map ?? const {});
  }

  Future<SavedSettings?> loadSettings() async {
    final map = await channel.invokeMapMethod<Object?, Object?>('loadSettings');
    if (map == null) return null;
    return SavedSettings(
      label: map['label'] as String? ?? '',
      code: map['code'] as String? ?? '',
      password: map['password'] as String? ?? '',
      band: map['band'] as String? ?? 'auto',
      port: (map['port'] as num?)?.toInt() ?? 8282,
    );
  }

  Future<void> start({
    required String networkName,
    required String label,
    required String code,
    required String password,
    required String band,
    required int port,
  }) => channel.invokeMethod<void>('start', {
    'name': networkName,
    'label': label,
    'code': code,
    'password': password,
    'band': band,
    'port': port,
  });

  Future<void> stop() => channel.invokeMethod<void>('stop');

  Future<void> openWifiSettings() =>
      channel.invokeMethod<void>('openWifiSettings');

  Future<void> openLocationSettings() =>
      channel.invokeMethod<void>('openLocationSettings');
}

String errorMessage(String? code) => switch (code) {
  'p2p_unsupported' =>
    'جهازك لا يدعم Wi-Fi Direct، فلا يمكن إنشاء شبكة المشاركة عليه.',
  'p2p_busy' =>
    'Wi-Fi Direct مشغول. أطفئ نقطة الاتصال وأي اتصال Wi-Fi Direct أو مشاركة ملفات، '
        'وشغّل الموقع (GPS) ثم أعد المحاولة.',
  'p2p_error' =>
    'رفض النظام إنشاء الشبكة. أطفئ الواي فاي وشغّله، وشغّل الموقع، ثم أعد المحاولة.',
  'permission' =>
    'الإذن المطلوب مرفوض. اسمح للتطبيق من الإعدادات ثم أعد المحاولة.',
  'invalid_config' => 'اسم الشبكة أو كلمة المرور غير مقبولة لدى النظام.',
  'group_timeout' => 'انتهت المهلة قبل جهوز الشبكة. أعد المحاولة.',
  'group_lost' => 'أوقف النظام شبكة المشاركة (ربما انقطع الواي فاي).',
  'channel_lost' => 'انقطع الاتصال بخدمة Wi-Fi Direct. أعد المحاولة.',
  'proxy_bind' => 'تعذّر تشغيل البروكسي على هذا المنفذ. جرّب منفذاً آخر.',
  'foreground' => 'تعذّر تشغيل خدمة المشاركة في الخلفية.',
  _ => 'حدث خطأ غير متوقع.',
};
