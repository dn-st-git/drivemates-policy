import 'units.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'data.dart';
import 'care.dart' show milesText;
import 'dtc_info.dart';
import 'theme.dart';

/// Reads the car through a Bluetooth OBD2 adapter. Read only, nothing leaves the phone.
class ObdScreen extends StatefulWidget {
  const ObdScreen({super.key, required this.car, required this.persist});
  final Map<String, dynamic> car;
  final Future<void> Function() persist;
  @override
  State<ObdScreen> createState() => _ObdScreenState();
}

class _ObdScreenState extends State<ObdScreen> {
  String? adapterName;
  String? adapterAddress;
  Map<String, dynamic>? last;
  bool busy = false;
  bool scanning = false;
  String? error;

  @override
  Timer? refresh;

  @override
  void initState() {
    super.initState();
    load();
    // While the car is being logged the values change, so keep the screen up to date.
    refresh = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!busy) load();
    });
  }

  @override
  void dispose() {
    refresh?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final info = await channel.invokeMapMethod<String, dynamic>('obd');
      if (!mounted || info == null) return;
      final raw = info['last'] as String?;
      setState(() {
        adapterName = info['name'] as String?;
        adapterAddress = info['address'] as String?;
        last = raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      });
    } catch (_) {}
  }

  Future<void> chooseAdapter() async {
    setState(() {
      error = null;
      busy = true;
      scanning = true;
    });
    List<Map<dynamic, dynamic>> devices = [];
    try {
      say(context, 'Looking for adapters. This takes about 8 seconds.');
      devices = await channel.invokeListMethod<Map>('obdScan') ?? [];
    } on PlatformException catch (e) {
      if (mounted) setState(() => error = e.message ?? 'Could not look for adapters');
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      scanning = false;
    });
    if (error != null) return;
    final pick = await showModalBottomSheet<Map<dynamic, dynamic>>(
      context: context,
      backgroundColor: Palette.panel,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(18), children: [
            const Text('Pick your OBD adapter',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            const Text(
                'Plug the adapter in and turn the ignition on. Low Energy adapters appear here by themselves. '
                'Classic adapters must be paired first in Android\'s Bluetooth settings (PIN usually 1234 or 0000).',
                style: TextStyle(color: Palette.muted, fontSize: 12.5)),
            const SizedBox(height: 10),
            if (devices.isEmpty)
              const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('Nothing found. Check the adapter is plugged in and the ignition is on, then try again.',
                      style: TextStyle(color: Palette.muted))),
            for (final d in devices)
              ListTile(
                  leading: Icon(
                      d['likely'] == true ? Icons.bluetooth_connected_rounded : Icons.bluetooth_rounded,
                      color: d['likely'] == true ? Palette.cyan : Palette.muted),
                  title: Text('${d['name'] ?? 'Unnamed'}'),
                  subtitle: Text(
                      '${d['type'] == 'ble' ? 'Bluetooth Low Energy' : 'Bluetooth Classic'}'
                      '${d['paired'] == true ? ', paired' : ''}'
                      '${d['likely'] == true ? ', looks like an OBD adapter' : ''}'),
                  onTap: () => Navigator.pop(context, d)),
          ]),
        ),
      ),
    );
    if (pick == null) return;
    await channel.invokeMethod('obdChoose', {
      'name': pick['name'],
      'address': pick['address'],
      'mode': pick['type'] == 'ble' ? 'ble' : 'classic'
    });
    await load();
  }

  Future<void> forgetAdapter() async {
    final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Remove this adapter?'),
              content: const Text(
                  'DriveMates stops using it, including the background logging, so another OBD '
                  'app can connect. You can choose it again here any time. Your saved history stays.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
              ],
            ));
    if (yes != true) return;
    await channel.invokeMethod('obdForget');
    if (mounted) setState(() => last = null);
    await load();
    if (mounted) say(context, 'Adapter removed.');
  }

  Future<void> read() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final raw = await channel
          .invokeMethod<String>('obdRead')
          .timeout(const Duration(seconds: 100));
      final data = Map<String, dynamic>.from(jsonDecode(raw!) as Map);
      final km = (data['odometerKm'] as num?)?.toDouble();
      if (km != null) {
        final care = (widget.car['care'] is Map)
            ? Map<String, dynamic>.from(widget.car['care'] as Map)
            : <String, dynamic>{};
        care['odo'] = {
          'miles': (km * 0.621371).round(),
          'date': DateTime.now().millisecondsSinceEpoch,
          'fromCar': true
        };
        widget.car['care'] = care;
        await widget.persist();
      }
      if (mounted) setState(() => last = data);
    } on PlatformException catch (e) {
      if (mounted) setState(() => error = e.message ?? 'Could not read the car');
    } on TimeoutException {
      if (mounted) setState(() => error = 'The car did not answer in time. Check the adapter and try again.');
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    if (mounted) setState(() => busy = false);
  }

  List<String> list(String key) =>
      ((last?[key] as List?) ?? const []).map((e) => '$e').toList();

  String ago(int? ms) {
    if (ms == null || ms == 0) return '';
    final days = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms)).inDays;
    return days < 1 ? 'first seen today' : 'first seen $days day${days == 1 ? '' : 's'} ago';
  }

  Widget codeCard(String code, String kind) {
    final info = describeCode(code);
    final seen = ((last?['firstSeen'] as Map?)?[code] as num?)?.toInt();
    return Panel(
      glow: info.urgency.colour,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(code, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(width: 10),
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                  color: info.urgency.colour.withAlpha(40), borderRadius: BorderRadius.circular(20)),
              child: Text(info.urgency.label,
                  style: TextStyle(
                      color: info.urgency.colour, fontSize: 11.5, fontWeight: FontWeight.w700))),
        ]),
        const SizedBox(height: 6),
        Text(info.title, style: const TextStyle(fontWeight: FontWeight.w600)),
        if (info.advice.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(info.advice, style: const TextStyle(color: Palette.muted, fontSize: 13))),
        const SizedBox(height: 6),
        Text([kind, ago(seen)].where((s) => s.isNotEmpty).join('  ·  '),
            style: const TextStyle(color: Palette.muted, fontSize: 12)),
      ]),
    );
  }

  Widget reading(String label, String value) => Panel(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(color: Palette.muted))),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final r = last;
    final stored = list('stored'), pending = list('pending'), permanent = list('permanent');
    final noCodes = r != null && stored.isEmpty && pending.isEmpty && permanent.isEmpty;
    final km = (r?['odometerKm'] as num?)?.toDouble();
    final volts = (r?['carVolts'] ?? r?['adapterVolts']) as num?;
    final when = r == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch((r['at'] as num).toInt());
    return Scaffold(
      body: PageFrame(
        title: 'Read my car',
        subtitle: 'Reads only. It never clears codes or changes anything.',
        children: [
          Panel(
            padding: EdgeInsets.zero,
            child: MenuRow(
                icon: Icons.bluetooth_connected_rounded,
                title: adapterName ?? 'Choose your OBD adapter',
                subtitle: adapterName == null
                    ? 'Tap to find your adapter'
                    : 'Tap to change',
                onTap: chooseAdapter),
          ),
          if (adapterAddress != null)
            Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                    onPressed: busy ? null : forgetAdapter,
                    icon: const Icon(Icons.link_off_rounded, size: 18),
                    label: const Text('Remove this adapter'))),
          FilledButton(
              onPressed: busy || adapterAddress == null ? null : read,
              child: Text(scanning ? 'Looking for adapters…' : busy ? 'Reading… this can take up to a minute' : 'Read my car')),
          const SizedBox(height: 6),
          const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                  'Close any other OBD app first. The adapter only talks to one app at a time. '
                  'Turn the ignition on, the engine can be off.',
                  style: TextStyle(color: Palette.muted, fontSize: 12))),
          if (error != null)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Panel(glow: Palette.red, child: Text(error!))),
          if (r != null) ...[
            SectionLabel(
                '${r['live'] == true ? 'Live from the car, updated' : 'Last read'} ${when!.day}/${when.month} at ${when.hour.toString().padLeft(2, '0')}:${when.minute.toString().padLeft(2, '0')}'),
            if (km != null)
              reading('Odometer',
                  Units.metric ? '${km.round()} km' : '${milesText((km * 0.621371).round())} miles')
            else
              Panel(
                  child: Text(
                      'This car does not report its odometer over OBD, which is common. '
                      'Keep typing it in on the Maintenance page.',
                      style: const TextStyle(color: Palette.muted, fontSize: 13))),
            if (r['mil'] == true)
              reading('Engine warning light', 'On')
            else if (r['mil'] == false)
              reading('Engine warning light', 'Off'),
            if (volts != null) reading('Battery', '${volts.toStringAsFixed(1)} V'),
            if (r['coolant'] != null) reading('Coolant', '${r['coolant']}°C'),
            if (r['oil'] != null) reading('Oil', '${r['oil']}°C'),
            if (r['fuelLevel'] != null) reading('Fuel level', '${r['fuelLevel']}%'),
            if (r['outside'] != null) reading('Outside', '${r['outside']}°C'),
            if (r['notReady'] is List)
              ((r['notReady'] as List).isEmpty)
                  ? const Panel(
                      glow: Palette.green,
                      child: Row(children: [
                        Icon(Icons.check_circle_rounded, color: Palette.green),
                        SizedBox(width: 12),
                        Expanded(child: Text('Emissions self-checks are all complete, which an emissions test wants.')),
                      ]))
                  : Panel(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Emissions self-checks still running',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(
                          '${(r['notReady'] as List).join(', ')}. These finish by themselves after a few days of mixed driving. '
                          'They restart after a battery disconnect or after codes are cleared, so do not rely on an emissions test until they are done.',
                          style: const TextStyle(color: Palette.muted, fontSize: 13)),
                    ])),
            const SectionLabel('Fault codes'),
            if (noCodes)
              const Panel(
                  glow: Palette.green,
                  child: Row(children: [
                    Icon(Icons.check_circle_rounded, color: Palette.green),
                    SizedBox(width: 12),
                    Expanded(child: Text('No fault codes stored.')),
                  ])),
            for (final c in stored) codeCard(c, 'Stored'),
            for (final c in pending) codeCard(c, 'Pending, seen but not confirmed yet'),
            for (final c in permanent) codeCard(c, 'Permanent, only clears after a fix'),
            if (!noCodes)
              const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                      'These are general guides, not a diagnosis. The same code can have several causes, '
                      'so ask a mechanic before replacing parts.',
                      style: TextStyle(color: Palette.muted, fontSize: 12))),
          ],
        ],
      ),
    );
  }
}
