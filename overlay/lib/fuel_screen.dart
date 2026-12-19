import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'care.dart' show milesText;
import 'units.dart';
import 'data.dart';
import 'theme.dart';

const _litresPerGallon = 4.54609; // UK (imperial) gallon.
const _litresPerUsGallon = 3.785411784;
const _metresPerMile = 1609.344;

/// One recorded drive, as logged through the OBD adapter.
class FuelTrip {
  FuelTrip(Map<String, dynamic> m)
      : start = (m['t0'] as num).toInt(),
        litres = (m['litres'] as num?)?.toDouble() ?? 0,
        metres = (m['metres'] as num?)?.toDouble() ?? 0,
        seconds = (m['secs'] as num?)?.toDouble() ?? 0,
        floored = (m['floored'] as num?)?.toDouble() ?? 0,
        hardAccel = (m['hardAccel'] as num?)?.toInt() ?? 0,
        hardBrake = (m['hardBrake'] as num?)?.toInt() ?? 0,
        price = (m['price'] as num?)?.toDouble() ?? 0,
        pedal = m['pedal'] as String? ?? '',
        source = m['src'] as String? ?? '';
  final int start;
  final double litres, metres, seconds, floored, price;
  final int hardAccel, hardBrake;
  final String source, pedal;

  double get miles => metres / _metresPerMile;

  /// 0 to 100. Time with the pedal almost flat and sharp starts and stops lower it.
  int get score {
    if (seconds <= 0 || metres < 200) return 100;
    final flat = floored / seconds * 100;
    final per10km = (hardAccel + hardBrake) / (metres / 10000);
    return (100 - flat * 1.5 - per10km * 4).clamp(0, 100).round();
  }
}

({String label, Color colour}) styleOf(int score) {
  if (score >= 80) return (label: 'Smooth', colour: Palette.green);
  if (score >= 60) return (label: 'Steady', colour: Palette.cyan);
  if (score >= 40) return (label: 'Lively', colour: Palette.amber);
  return (label: 'Heavy footed', colour: Palette.red);
}

class FuelScreen extends StatefulWidget {
  const FuelScreen({super.key, required this.car, required this.persist});
  final Map<String, dynamic> car;
  final Future<void> Function() persist;
  @override
  State<FuelScreen> createState() => _FuelScreenState();
}

class _FuelScreenState extends State<FuelScreen> {
  List<FuelTrip> trips = [];
  int? days = 30; // null means all time.
  bool setup = false;

  Map<String, dynamic> get cfg {
    final e = widget.car['fuelCfg'];
    if (e is Map<String, dynamic>) return e;
    final fresh = e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{};
    widget.car['fuelCfg'] = fresh;
    return fresh;
  }

  bool get enabled => cfg['enabled'] == true;
  double get price => (cfg['price'] as num?)?.toDouble() ?? 0;
  String get symbol => cfg['symbol'] as String? ?? '£';
  /// 'mpg' (UK gallons), 'mpgus' (US gallons) or 'l100'. Until chosen, follows the Units setting.
  String get ecoMode {
    final v = cfg['units'];
    if (v == 'mpg' || v == 'mpgus' || v == 'l100') return v as String;
    return Units.metric ? 'l100' : 'mpg';
  }

  bool get metric => ecoMode == 'l100';
  String get ecoName => switch (ecoMode) {
        'l100' => 'litres per 100 km',
        'mpgus' => 'miles per US gallon',
        _ => 'miles per UK gallon',
      };
  double get engine => (cfg['engine'] as num?)?.toDouble() ?? 0;
  bool get shareEco => cfg['shareEco'] == true;
  double get tank => (cfg['tank'] as num?)?.toDouble() ?? 0;
  int? fuelPct; // Last tank level the car reported.
  int fuelAt = 0;
  double get adjust => (cfg['adjust'] as num?)?.toDouble() ?? 0; // Percent correction.
  String get fuel => widget.car['fuel'] as String? ?? 'petrol';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final info = await channel.invokeMapMethod<String, dynamic>('obd');
      fuelPct = (info?['fuelPct'] as num?)?.toInt();
      fuelAt = (info?['fuelAt'] as num?)?.toInt() ?? 0;
    } catch (_) {}
    try {
      final raw = await channel.invokeMethod<String>('fuelTrips') ?? '[]';
      final list = (jsonDecode(raw) as List)
          .map((e) => FuelTrip(Map<String, dynamic>.from(e as Map)))
          .toList()
        ..sort((a, b) => b.start.compareTo(a.start));
      if (mounted) setState(() => trips = list);
    } catch (_) {}
  }

  Future<void> save() async {
    try {
      await widget.persist();
      await channel.invokeMethod('fuelConfig',
          {'enabled': enabled, 'price': price, 'fuel': fuel, 'engine': engine, 'shareEco': shareEco});
    } catch (e) {
      if (mounted) say(context, 'Could not save: $e');
    }
    if (mounted) setState(() {});
  }

  double litresOf(FuelTrip t) => t.litres * (1 + adjust / 100);
  // Cost uses the price you had set when the drive happened.
  double costOf(FuelTrip t) => litresOf(t) * (t.price > 0 ? t.price : price);

  String money(double v) => '$symbol${v.toStringAsFixed(2)}';

  /// Miles per gallon (UK) or litres per 100 km, as chosen.
  String economy(double litres, double miles) {
    if (litres <= 0 || miles <= 0) return '–';
    if (metric) return '${(litres / (miles * 1.609344) * 100).toStringAsFixed(1)} L/100km';
    final gallon = ecoMode == 'mpgus' ? _litresPerUsGallon : _litresPerGallon;
    return '${(miles / (litres / gallon)).toStringAsFixed(1)} mpg${ecoMode == 'mpgus' ? ' (US)' : ''}';
  }

  List<FuelTrip> get inRange {
    final d = days;
    if (d == null) return trips;
    final from = DateTime.now().subtract(Duration(days: d)).millisecondsSinceEpoch;
    return trips.where((t) => t.start >= from).toList();
  }

  Future<String?> ask(String title, String initial, {String? suffix, bool number = true, int max = 12}) async {
    final controller = TextEditingController(text: initial);
    final out = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: max,
            keyboardType: number
                ? const TextInputType.numberWithOptions(decimal: true, signed: true)
                : TextInputType.text,
            decoration: InputDecoration(suffixText: suffix, counterText: '')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    return out;
  }

  Future<void> editPrice() async {
    final v = await ask('Fuel price per litre', price == 0 ? '' : price.toString(), suffix: symbol);
    final n = double.tryParse((v ?? '').replaceAll(',', '.'));
    if (n == null || n < 0 || n > 100) return;
    cfg['price'] = n;
    await save();
  }

  Future<void> editSymbol() async {
    final v = await ask('Currency symbol', symbol, number: false, max: 4);
    if (v == null || v.isEmpty) return;
    cfg['symbol'] = v;
    await save();
  }

  Future<void> editEngine() async {
    final v = await ask('Engine size', engine == 0 ? '' : engine.toString(), suffix: 'litres');
    final n = double.tryParse((v ?? '').replaceAll(',', '.'));
    if (n == null || n < 0 || n > 12) return;
    cfg['engine'] = n;
    await save();
  }

  Future<void> editAdjust() async {
    final v = await ask('Correct the estimate', adjust == 0 ? '' : adjust.toString(), suffix: '%');
    final n = double.tryParse((v ?? '').replaceAll(',', '.'));
    if (n == null || n < -50 || n > 100) return;
    cfg['adjust'] = n;
    await save();
  }

  Future<void> editTank() async {
    final v = await ask('Fuel tank size', tank == 0 ? '' : tank.toString(), suffix: 'litres');
    final n = double.tryParse((v ?? '').replaceAll(',', '.'));
    if (n == null || n < 0 || n > 300) return;
    cfg['tank'] = n;
    await save();
  }

  /// How far the fuel left should go at your average economy.
  Widget rangePanel() {
    final pct = fuelPct;
    if (pct == null) return const SizedBox.shrink();
    final litres = trips.fold<double>(0, (a, t) => a + litresOf(t));
    final miles = trips.fold<double>(0, (a, t) => a + t.miles);
    final left = tank > 0 ? tank * pct / 100 : null;
    final range = (left != null && litres > 0 && miles > 0) ? left * (miles / litres) : null;
    final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(fuelAt));
    final when = age.inHours < 1 ? 'a few minutes ago' : age.inHours < 24 ? '${age.inHours} h ago' : '${age.inDays} days ago';
    final colour = pct <= 12 ? Palette.red : pct <= 25 ? Palette.amber : Palette.green;
    return Panel(
      glow: pct <= 12 ? Palette.red : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('$pct% in the tank', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const Spacer(),
          Text(when, style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
        ]),
        const SizedBox(height: 10),
        ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
                value: pct / 100, minHeight: 10, color: colour, backgroundColor: Palette.raised)),
        const SizedBox(height: 10),
        Text(
            range != null
                ? 'About ${(Units.metric ? range * 1.609344 : range).round()} $distUnit left at your usual economy.'
                : tank == 0
                    ? 'Add your tank size in Accuracy settings to see how far it will go.'
                    : 'Log a few drives and it will show how far it will go.',
            style: const TextStyle(color: Palette.muted, fontSize: 13)),
        if (pct <= 25)
          TextButton.icon(
              onPressed: () async {
                final ok = await channel.invokeMethod<bool>('findFuel') ?? false;
                if (!ok && mounted) say(context, 'No maps app found');
              },
              icon: const Icon(Icons.local_gas_station_rounded),
              label: const Text('Find a petrol station')),
      ]),
    );
  }

  Future<void> customDays() async {
    final v = await ask('Number of days', days?.toString() ?? '', suffix: 'days', max: 4);
    final n = int.tryParse(v ?? '');
    if (n == null || n < 1 || n > 3650) return;
    setState(() => days = n);
  }

  Future<void> details(FuelTrip t) async {
    final d = DateTime.fromMillisecondsSinceEpoch(t.start);
    final s = styleOf(t.score);
    final delete = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${d.day}/${d.month} at ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}'),
        content: Text([
          '${distText(t.metres)} in ${(t.seconds / 60).round()} min',
          '${litresOf(t).toStringAsFixed(2)} litres, ${money(costOf(t))}',
          economy(litresOf(t), t.miles),
          'Driving style: ${s.label} (${t.score}/100)',
          t.pedal == 'none'
              ? 'Pedal not measured (this car gives no usable reading), so only speed changes are judged'
              : 'Pedal nearly flat for ${(t.seconds > 0 ? t.floored / t.seconds * 100 : 0).toStringAsFixed(0)}% of the drive',
          '${t.hardAccel} sharp starts, ${t.hardBrake} hard stops',
          if (t.source.endsWith('-rough')) 'Rough estimate: this car gives little fuel data.',
          if (t.source == 'map') 'Estimated from engine size.',
          if (t.source.startsWith('map-guess')) 'Rough guess: engine size not set. Add it under Accuracy settings.',
          if (t.source == 'none') 'The car gave no fuel data on this drive.',
        ].join('\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
        ],
      ),
    );
    if (delete == true) {
      await channel.invokeMethod('fuelDelete', {'t0': t.start});
      await load();
    }
  }

  Widget stat(String label, String value) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
          Text(label, style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
        ]),
      );

  Widget summary(String title, List<FuelTrip> list, {bool big = true}) {
    final litres = list.fold<double>(0, (s, t) => s + litresOf(t));
    final miles = list.fold<double>(0, (s, t) => s + t.miles);
    final cost = list.fold<double>(0, (s, t) => s + costOf(t));
    final avgScore = list.isEmpty ? 0 : (list.fold<int>(0, (s, t) => s + t.score) / list.length).round();
    final style = styleOf(avgScore);
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(color: Palette.muted, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        if (list.isEmpty)
          const Text('No drives logged yet.', style: TextStyle(color: Palette.muted))
        else ...[
          Row(children: [
            stat('spent', money(cost)),
            stat('used', '${litres.toStringAsFixed(1)} L'),
            stat('driven', '${milesText((Units.metric ? miles * 1.609344 : miles).round())} $distUnitShort'),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            stat('average', economy(litres, miles)),
            stat('per drive', money(cost / list.length)),
            stat(Units.metric ? 'per km' : 'per mile',
                money(miles > 0 ? cost / (Units.metric ? miles * 1.609344 : miles) : 0)),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                    color: style.colour.withAlpha(40), borderRadius: BorderRadius.circular(20)),
                child: Text('${style.label}  $avgScore/100',
                    style: TextStyle(color: style.colour, fontWeight: FontWeight.w700, fontSize: 12.5))),
            const SizedBox(width: 10),
            Text('${list.length} drive${list.length == 1 ? '' : 's'}',
                style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
          ]),
        ],
      ]),
    );
  }

  Widget row(FuelTrip t) {
    final d = DateTime.fromMillisecondsSinceEpoch(t.start);
    final s = styleOf(t.score);
    return InkWell(
      onTap: () => details(t),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(children: [
          Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  color: s.colour.withAlpha(36), borderRadius: BorderRadius.circular(14)),
              child: Text('${t.score}',
                  style: TextStyle(color: s.colour, fontWeight: FontWeight.w800))),
          const SizedBox(width: 14),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${d.day}/${d.month}  ·  ${distText(t.metres)}',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            Text('${litresOf(t).toStringAsFixed(2)} L  ·  ${economy(litresOf(t), t.miles)}',
                style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
          ])),
          Text(money(costOf(t)), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = inRange;
    final label = days == null ? 'All time' : 'Last $days days';
    return Scaffold(
      body: PageFrame(
        title: 'Fuel',
        subtitle: 'Logged through your OBD adapter. Kept on this phone only.',
        children: [
          Panel(
            padding: EdgeInsets.zero,
            child: Column(children: [
              ToggleRow(
                  icon: Icons.local_gas_station_rounded,
                  title: 'Log fuel while driving',
                  subtitle: 'Needs your OBD adapter chosen in Read my car',
                  value: enabled,
                  onChanged: (v) async {
                    cfg['enabled'] = v;
                    await save();
                  }),
              MenuRow(
                  icon: Icons.sell_rounded,
                  title: price == 0 ? 'Set fuel price' : 'Price per litre: ${money(price)}',
                  subtitle: 'New drives use the price you have set at the time',
                  onTap: editPrice),
              MenuRow(
                  icon: Icons.currency_exchange_rounded,
                  title: 'Currency symbol: $symbol',
                  colour: Palette.violet,
                  onTap: editSymbol),
              MenuRow(
                  icon: Icons.tune_rounded,
                  title: 'Show economy as $ecoName',
                  subtitle: 'Tap to choose. UK and US gallons are different sizes.',
                  colour: Palette.violet,
                  onTap: () async {
                    final picked = await showDialog<String>(
                        context: context,
                        builder: (c) => SimpleDialog(title: const Text('Show economy as'), children: [
                              for (final o in const {
                                'mpg': 'Miles per gallon (UK)',
                                'mpgus': 'Miles per gallon (US)',
                                'l100': 'Litres per 100 km',
                              }.entries)
                                SimpleDialogOption(
                                    onPressed: () => Navigator.pop(c, o.key),
                                    child: Text('${o.value}${o.key == ecoMode ? '  ✓' : ''}')),
                            ]));
                    if (picked == null) return;
                    cfg['units'] = picked;
                    await save();
                  }),
              MenuRow(
                  icon: setup ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  title: 'Accuracy settings',
                  colour: Palette.muted,
                  trailing: const SizedBox.shrink(),
                  onTap: () => setState(() => setup = !setup)),
              if (setup) ...[
                MenuRow(
                    icon: Icons.propane_tank_rounded,
                    title: tank == 0 ? 'Fuel tank size' : 'Fuel tank: ${tank}L',
                    subtitle: 'Lets the app work out how far you can go',
                    colour: Palette.amber,
                    onTap: editTank),
                MenuRow(
                    icon: Icons.settings_rounded,
                    title: engine == 0 ? 'Engine size' : 'Engine size: ${engine}L',
                    subtitle: 'Only used if the car has no air flow sensor',
                    colour: Palette.amber,
                    onTap: editEngine),
                MenuRow(
                    icon: Icons.percent_rounded,
                    title: adjust == 0 ? 'Correct the estimate' : 'Estimate corrected by ${adjust.toStringAsFixed(1)}%',
                    subtitle: 'If the pump says more or less than the app, enter the difference',
                    colour: Palette.amber,
                    onTap: editAdjust),
              ],
            ]),
          ),
          Panel(
            padding: EdgeInsets.zero,
            child: ToggleRow(
                icon: Icons.speed_rounded,
                title: 'Share my driving style with friends',
                subtitle: 'Only a smooth-to-spirited score from the last 30 days. Never routes, speeds or fuel.',
                value: shareEco,
                onChanged: (v) async {
                  cfg['shareEco'] = v;
                  await save();
                }),
          ),
          rangePanel(),
          const SizedBox(height: 4),
          SizedBox(
            height: 44,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final d in [7, 30, 60, 90])
                Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                        label: Text('$d days'),
                        selected: days == d,
                        onSelected: (_) => setState(() => days = d))),
              Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                      label: const Text('All time'),
                      selected: days == null,
                      onSelected: (_) => setState(() => days = null))),
              ActionChip(
                  label: Text(days != null && ![7, 30, 60, 90].contains(days) ? '$days days' : 'Other…'),
                  onPressed: customDays),
            ]),
          ),
          const SizedBox(height: 10),
          if (engine <= 0 || price <= 0)
            Panel(
                child: Text(
                    '${engine <= 0 ? 'Engine size is not set, so fuel use is only a rough guess. ' : ''}${price <= 0 ? 'Fuel price is not set, so costs show as zero. ' : ''}Add them under Accuracy settings below.')),
          summary(label, list),
          if (days != null) summary('All time', trips),
          const SectionLabel('Drives'),
          if (list.isEmpty)
            const Panel(
                child: Text(
                    'Nothing here yet. Turn logging on, then drive. Fuel is logged when the app marks you as driving, '
                    'and sharing must be on so the app keeps running.',
                    style: TextStyle(color: Palette.muted)))
          else
            Panel(padding: EdgeInsets.zero, child: Column(children: [for (final t in list.take(60)) row(t)])),
          const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                  'Fuel use is an estimate worked out from the car\'s sensors. Driving style scores time with the '
                  'pedal almost flat and sharp starts and stops, and is only a guide.',
                  style: TextStyle(color: Palette.muted, fontSize: 12))),
        ],
      ),
    );
  }
}
