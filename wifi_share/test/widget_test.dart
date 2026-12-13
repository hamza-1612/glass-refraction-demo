import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wifi_share/main.dart';
import 'package:wifi_share/src/hotspot_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, Object?> status;
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    status = {'status': 'stopped'};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(HotspotApi.channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'requirements':
              return {
                'wifiDirect': true,
                'wifiEnabled': true,
                'permissionsGranted': true,
                'locationRequired': false,
                'locationEnabled': true,
                'upstream': 'wifi',
                'customNetwork': true,
              };
            case 'requestPermissions':
              return true;
            case 'status':
              return status;
            case 'loadSettings':
              return null;
            case 'start':
              status = {
                'status': 'running',
                'ssid': (call.arguments as Map)['name'],
                'passphrase': (call.arguments as Map)['password'],
                'ip': '192.168.49.1',
                'port': (call.arguments as Map)['port'],
                'devices': ['Galaxy A54'],
                'startedAt': DateTime.now().millisecondsSinceEpoch,
                'bytesUp': 1024,
                'bytesDown': 4096,
                'activeConnections': 3,
                'proxyClients': 1,
              };
              return null;
            case 'stop':
              status = {'status': 'stopped'};
              return null;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(HotspotApi.channel, null);
  });

  testWidgets('starts sharing and shows network and proxy details', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const WifiShareApp());
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('المشاركة متوقفة'), findsOneWidget);
    expect(find.text('إعدادات الشبكة'), findsOneWidget);

    await tester.tap(find.byKey(const Key('power')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    final start = calls.firstWhere((c) => c.method == 'start');
    final args = start.arguments as Map;
    expect(args['name'] as String, startsWith('DIRECT-'));
    expect(args['name'] as String, endsWith('-WiFiShare'));
    expect((args['password'] as String).length, 10);
    expect(args['port'], 8282);

    expect(find.text('المشاركة شغّالة'), findsOneWidget);
    expect(find.text('192.168.49.1'), findsOneWidget);
    expect(find.text('Galaxy A54'), findsOneWidget);
    expect(find.text('إعدادات الشبكة'), findsNothing);

    await tester.tap(find.byKey(const Key('power')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls.any((c) => c.method == 'stop'), isTrue);
    expect(find.text('المشاركة متوقفة'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shows a clear error when Wi-Fi Direct is busy', (tester) async {
    status = {'status': 'error', 'errorCode': 'p2p_busy'};
    await tester.pumpWidget(const WifiShareApp());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('توقفت المشاركة'), findsOneWidget);
    expect(find.textContaining('Wi-Fi Direct مشغول'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
