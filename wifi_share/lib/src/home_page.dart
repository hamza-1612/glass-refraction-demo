import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'format.dart';
import 'hotspot_api.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.api = const HotspotApi()});

  final HotspotApi api;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _formKey = GlobalKey<FormState>();
  final _label = TextEditingController(text: 'WiFiShare');
  final _password = TextEditingController();
  final _port = TextEditingController(text: '8282');
  final _random = Random.secure();

  String _code = '';
  String _band = 'auto';
  bool _busy = false;
  bool _showPassword = false;
  Requirements? _req;
  HotspotStatus _status = const HotspotStatus();
  Timer? _timer;
  int _ticks = 0;

  int? _lastUp;
  int? _lastDown;
  DateTime? _lastSample;
  double _upRate = 0;
  double _downRate = 0;

  HotspotApi get api => widget.api;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _code = randomCode(_random, 2);
    _password.text = randomPassword(_random);
    _init();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _label.dispose();
    _password.dispose();
    _port.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshRequirements();
  }

  Future<void> _init() async {
    try {
      final saved = await api.loadSettings();
      if (saved != null && mounted) {
        setState(() {
          _label.text = saved.label;
          if (saved.code.length == 2) _code = saved.code;
          if (saved.password.isNotEmpty) _password.text = saved.password;
          _band = saved.band;
          _port.text = '${saved.port}';
        });
      }
    } on PlatformException {
      // Keep defaults.
    } on MissingPluginException {
      // Not running on Android.
    }
    await _refreshRequirements();
    await _refreshStatus();
  }

  Future<void> _tick() async {
    _ticks++;
    await _refreshStatus();
    if (_ticks % 3 == 0) await _refreshRequirements();
  }

  Future<void> _refreshRequirements() async {
    try {
      final r = await api.requirements();
      if (mounted) setState(() => _req = r);
    } on PlatformException {
      // ignore
    } on MissingPluginException {
      // ignore
    }
  }

  Future<void> _refreshStatus() async {
    try {
      final s = await api.status();
      if (!mounted) return;
      final now = DateTime.now();
      if (s.state == ShareState.running &&
          _lastSample != null &&
          _lastUp != null) {
        final secs = now.difference(_lastSample!).inMilliseconds / 1000;
        if (secs > 0) {
          _upRate = max(0, s.bytesUp - _lastUp!) / secs;
          _downRate = max(0, s.bytesDown - _lastDown!) / secs;
        }
      } else if (s.state != ShareState.running) {
        _upRate = 0;
        _downRate = 0;
      }
      _lastUp = s.bytesUp;
      _lastDown = s.bytesDown;
      _lastSample = now;
      setState(() => _status = s);
    } on PlatformException {
      // ignore
    } on MissingPluginException {
      // ignore
    }
  }

  void _snack(String text, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  Future<void> _toggle() async {
    if (_busy) return;
    final state = _status.state;
    if (state == ShareState.running || state == ShareState.starting) {
      setState(() => _busy = true);
      try {
        await api.stop();
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      await _refreshStatus();
      return;
    }
    await _start();
  }

  Future<void> _start() async {
    if (!(_formKey.currentState?.validate() ?? false)) {
      _snack('صحّح الإعدادات أولاً');
      return;
    }
    setState(() => _busy = true);
    try {
      final allowed = await api.requestPermissions();
      if (!allowed) {
        _snack(
          _req?.locationRequired ?? false
              ? 'يجب السماح بإذن الموقع؛ أندرويد يطلبه لإنشاء شبكة Wi-Fi Direct'
              : 'يجب السماح بإذن الأجهزة القريبة لإنشاء الشبكة',
        );
        return;
      }
      final req = await api.requirements();
      if (mounted) setState(() => _req = req);
      if (!req.wifiDirect) {
        _snack(errorMessage('p2p_unsupported'));
        return;
      }
      if (!req.wifiEnabled) {
        _snack(
          'شغّل الواي فاي واتصل بالشبكة التي تريد مشاركتها',
          action: SnackBarAction(
            label: 'الإعدادات',
            onPressed: api.openWifiSettings,
          ),
        );
        return;
      }
      final label = _label.text.trim();
      await api.start(
        networkName: buildNetworkName(_code, label),
        label: label,
        code: _code,
        password: _password.text,
        band: _band,
        port: int.parse(_port.text.trim()),
      );
      await _refreshStatus();
    } on PlatformException catch (e) {
      _snack('تعذّر التشغيل: ${e.message ?? e.code}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _copy(String label, String value) {
    Clipboard.setData(ClipboardData(text: value));
    _snack('تم نسخ $label');
  }

  @override
  Widget build(BuildContext context) {
    final running = _status.state == ShareState.running;
    final starting = _status.state == ShareState.starting;
    return Scaffold(
      appBar: AppBar(title: const Text('مشاركة الواي فاي'), centerTitle: true),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            ..._requirementCards(),
            _PowerCard(
              state: _status.state,
              busy: _busy,
              uptime: _status.startedAt == null
                  ? null
                  : DateTime.now().difference(_status.startedAt!),
              onPressed: _toggle,
            ),
            if (_status.state == ShareState.error)
              _MessageCard(
                icon: Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
                text: errorMessage(_status.errorCode),
              ),
            if (running) ...[
              _NetworkCard(status: _status, onCopy: _copy),
              _ProxyCard(status: _status, onCopy: _copy),
              _StatsCard(status: _status, upRate: _upRate, downRate: _downRate),
            ],
            if (!running && !starting) _settingsCard(),
            const _HelpCard(),
          ],
        ),
      ),
    );
  }

  List<Widget> _requirementCards() {
    final r = _req;
    if (r == null) return const [];
    final scheme = Theme.of(context).colorScheme;
    return [
      if (!r.wifiDirect)
        _MessageCard(
          icon: Icons.block,
          color: scheme.error,
          text: errorMessage('p2p_unsupported'),
        ),
      if (!r.wifiEnabled)
        _MessageCard(
          icon: Icons.wifi_off,
          color: scheme.error,
          text: 'الواي فاي مطفأ. شغّله واتصل بالشبكة التي تريد مشاركتها.',
          actionLabel: 'فتح الإعدادات',
          onAction: api.openWifiSettings,
        )
      else if (r.upstream == 'none')
        _MessageCard(
          icon: Icons.signal_wifi_statusbar_connected_no_internet_4,
          color: scheme.tertiary,
          text: 'جوالك غير متصل بالإنترنت الآن، فلن يحصل المتصلون على إنترنت.',
          actionLabel: 'فتح الإعدادات',
          onAction: api.openWifiSettings,
        ),
      if (r.locationRequired && !r.locationEnabled)
        _MessageCard(
          icon: Icons.location_off,
          color: scheme.tertiary,
          text:
              'على نسخ أندرويد هذه يجب تشغيل الموقع (GPS) لإنشاء شبكة Wi-Fi Direct.',
          actionLabel: 'تشغيل الموقع',
          onAction: api.openLocationSettings,
        ),
    ];
  }

  Widget _settingsCard() {
    final custom = _req?.customNetwork ?? true;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'إعدادات الشبكة',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              if (!custom)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'على أندرويد 9 وأقدم يختار النظام اسم الشبكة وكلمة المرور بنفسه، '
                    'وستظهر لك بعد التشغيل.',
                  ),
                ),
              TextFormField(
                controller: _label,
                enabled: custom,
                decoration: InputDecoration(
                  labelText: 'اسم الشبكة',
                  prefixText: '$networkPrefix$_code-',
                  prefixStyle: const TextStyle(color: Colors.grey),
                  helperText: 'أندرويد يفرض أن يبدأ الاسم بـ DIRECT-',
                  border: const OutlineInputBorder(),
                ),
                textDirection: TextDirection.ltr,
                validator: (v) => custom ? validateLabel(v ?? '') : null,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _password,
                enabled: custom,
                obscureText: !_showPassword,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: 'كلمة المرور',
                  border: const OutlineInputBorder(),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: _showPassword ? 'إخفاء' : 'إظهار',
                        icon: Icon(
                          _showPassword
                              ? Icons.visibility_off
                              : Icons.visibility,
                        ),
                        onPressed: () =>
                            setState(() => _showPassword = !_showPassword),
                      ),
                      IconButton(
                        tooltip: 'توليد كلمة مرور',
                        icon: const Icon(Icons.casino_outlined),
                        onPressed: custom
                            ? () => setState(() {
                                _password.text = randomPassword(_random);
                                _showPassword = true;
                              })
                            : null,
                      ),
                    ],
                  ),
                ),
                validator: (v) => custom ? validatePassword(v ?? '') : null,
              ),
              const SizedBox(height: 16),
              Text('النطاق', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'auto', label: Text('تلقائي')),
                  ButtonSegment(value: '2g', label: Text('2.4 GHz')),
                  ButtonSegment(value: '5g', label: Text('5 GHz')),
                ],
                selected: {_band},
                onSelectionChanged: custom
                    ? (v) => setState(() => _band = v.first)
                    : null,
              ),
              const SizedBox(height: 6),
              Text(
                'اترك "تلقائي" في الغالب؛ كثير من الأجهزة لا تستطيع استخدام نطاق مختلف '
                'عن نطاق الواي فاي المتصل به.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _port,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'منفذ البروكسي',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => validatePort(v ?? ''),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PowerCard extends StatelessWidget {
  const _PowerCard({
    required this.state,
    required this.busy,
    required this.uptime,
    required this.onPressed,
  });

  final ShareState state;
  final bool busy;
  final Duration? uptime;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = state == ShareState.running;
    final starting = state == ShareState.starting || busy;
    final color = on ? scheme.primary : scheme.surfaceContainerHighest;
    final fg = on ? scheme.onPrimary : scheme.onSurfaceVariant;
    final title = switch (state) {
      ShareState.running => 'المشاركة شغّالة',
      ShareState.starting => 'جاري إنشاء الشبكة…',
      ShareState.error => 'توقفت المشاركة',
      ShareState.stopped => 'المشاركة متوقفة',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        child: Column(
          children: [
            Semantics(
              button: true,
              label: on || state == ShareState.starting
                  ? 'إيقاف المشاركة'
                  : 'تشغيل المشاركة',
              child: SizedBox(
                width: 150,
                height: 150,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (starting)
                      CircularProgressIndicator(
                        strokeWidth: 5,
                        color: scheme.primary,
                      ),
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Material(
                        color: color,
                        shape: const CircleBorder(),
                        elevation: on ? 6 : 1,
                        child: InkWell(
                          key: const Key('power'),
                          customBorder: const CircleBorder(),
                          onTap: busy ? null : onPressed,
                          child: Icon(
                            Icons.power_settings_new,
                            size: 64,
                            color: fg,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            if (on && uptime != null) ...[
              const SizedBox(height: 4),
              Text(
                formatDuration(uptime!),
                textDirection: TextDirection.ltr,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
            if (!on && state != ShareState.starting) ...[
              const SizedBox(height: 4),
              Text(
                'اضغط الزر لمشاركة الواي فاي المتصل به جوالك',
                style: Theme.of(context).textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({
    required this.icon,
    required this.color,
    required this.text,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final Color color;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: color.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(icon, color: color),
            const SizedBox(width: 12),
            Expanded(child: Text(text)),
            if (actionLabel != null)
              TextButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value, this.onCopy});

  final String label;
  final String value;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(
            child: SelectableText(
              value,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.end,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
            ),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: 'نسخ',
              icon: const Icon(Icons.copy, size: 20),
              onPressed: onCopy,
            ),
        ],
      ),
    );
  }
}

class _NetworkCard extends StatelessWidget {
  const _NetworkCard({required this.status, required this.onCopy});

  final HotspotStatus status;
  final void Function(String label, String value) onCopy;

  @override
  Widget build(BuildContext context) {
    final ssid = status.ssid ?? '';
    final pass = status.passphrase ?? '';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '1) اتصل بهذه الشبكة',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            _InfoRow(
              label: 'الاسم',
              value: ssid,
              onCopy: () => onCopy('اسم الشبكة', ssid),
            ),
            _InfoRow(
              label: 'كلمة المرور',
              value: pass,
              onCopy: () => onCopy('كلمة المرور', pass),
            ),
            if (ssid.isNotEmpty && pass.isNotEmpty) ...[
              const SizedBox(height: 12),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: QrImageView(
                    data: wifiQrPayload(ssid, pass),
                    size: 190,
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'امسح الرمز بكاميرا الجهاز الآخر للاتصال مباشرة',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ProxyCard extends StatelessWidget {
  const _ProxyCard({required this.status, required this.onCopy});

  final HotspotStatus status;
  final void Function(String label, String value) onCopy;

  @override
  Widget build(BuildContext context) {
    final ip = status.ip ?? '';
    final port = '${status.port}';
    final pac = 'http://$ip:$port/proxy.pac';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '2) ضع البروكسي في الجهاز المتصل',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'بدون هذه الخطوة يتصل الجهاز بالشبكة لكن بدون إنترنت.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            _InfoRow(
              label: 'الخادم Host',
              value: ip,
              onCopy: () => onCopy('عنوان الخادم', ip),
            ),
            _InfoRow(
              label: 'المنفذ Port',
              value: port,
              onCopy: () => onCopy('المنفذ', port),
            ),
            _InfoRow(
              label: 'تلقائي PAC',
              value: pac,
              onCopy: () => onCopy('رابط PAC', pac),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatsCard extends StatelessWidget {
  const _StatsCard({
    required this.status,
    required this.upRate,
    required this.downRate,
  });

  final HotspotStatus status;
  final double upRate;
  final double downRate;

  @override
  Widget build(BuildContext context) {
    Widget tile(IconData icon, String label, String value, [String? sub]) =>
        Expanded(
          child: Column(
            children: [
              Icon(icon, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 4),
              Text(
                value,
                textDirection: TextDirection.ltr,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (sub != null)
                Text(
                  sub,
                  textDirection: TextDirection.ltr,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              Text(label, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                tile(Icons.devices, 'أجهزة', '${status.connectedDevices}'),
                tile(Icons.swap_vert, 'اتصالات', '${status.activeConnections}'),
                tile(
                  Icons.download,
                  'تنزيل',
                  formatRate(downRate),
                  formatBytes(status.bytesDown),
                ),
                tile(
                  Icons.upload,
                  'رفع',
                  formatRate(upRate),
                  formatBytes(status.bytesUp),
                ),
              ],
            ),
            if (status.devices.isNotEmpty) ...[
              const Divider(height: 28),
              for (final d in status.devices)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.smartphone),
                  title: Text(d),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HelpCard extends StatelessWidget {
  const _HelpCard();

  @override
  Widget build(BuildContext context) {
    const steps = <(String, String)>[
      (
        'أندرويد',
        'الإعدادات ← واي فاي ← اضغط على شبكة DIRECT-… واتصل. ثم اضغط مطولاً عليها '
            '(أو أيقونة الترس) ← تعديل ← خيارات متقدمة ← البروكسي: يدوي، '
            'واكتب الخادم والمنفذ الظاهرين هنا.',
      ),
      (
        'آيفون',
        'الإعدادات ← Wi-Fi ← اتصل بشبكة DIRECT-… ثم اضغط (i) بجانبها ← '
            'Configure Proxy ← Manual، واكتب الخادم والمنفذ.',
      ),
      (
        'ويندوز / لابتوب',
        'اتصل بالشبكة، ثم الإعدادات ← الشبكة والإنترنت ← الوكيل (Proxy) ← '
            'إعداد الوكيل يدوياً، واكتب الخادم والمنفذ. أو استخدم رابط PAC '
            'في "استخدام برنامج نصي للإعداد".',
      ),
      (
        'ملاحظات',
        '• الإنترنت يمر عبر بروكسي، فالمتصفح ومعظم التطبيقات تعمل، لكن بعض الألعاب '
            'ومكالمات الصوت/الفيديو (UDP) قد لا تعمل.\n'
            '• لا يحتاج روت.\n'
            '• أبقِ جوالك قريباً وموصولاً بالشاحن للمشاركة الطويلة.\n'
            '• إذا فشل التشغيل: أطفئ نقطة الاتصال العادية، شغّل الموقع، وأعد تشغيل الواي فاي.',
      ),
    ];
    return Card(
      child: ExpansionTile(
        leading: const Icon(Icons.help_outline),
        title: const Text('كيف أوصل جهاز آخر؟'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (title, body) in steps) ...[
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(body),
            const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}
