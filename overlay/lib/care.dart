import 'package:flutter/material.dart';
import 'data.dart';
import 'costs_screen.dart';
import 'dart:convert';
import 'dart:math';
import 'drive_stats.dart';
import 'fuel_screen.dart';
import 'obd_screen.dart';
import 'theme.dart';
import 'units.dart';

/// Car upkeep reminders. Everything here stays on this phone, inside the car's entry in your
/// garage; none of it is ever sent to friends.

const fuelTypes = <String, String>{
  'petrol': 'Petrol',
  'diesel': 'Diesel',
  'hybrid': 'Hybrid',
  'electric': 'Electric',
};

class CareTask {
  const CareTask(this.id, this.name, this.icon,
      {this.months, this.miles, this.expiry = false, this.fuels, this.hint});
  final String id, name;
  final IconData icon;

  /// Usual gap between jobs. Either can be left out, and you can change them.
  final int? months, miles;

  /// A yearly renewal where you only need the date it runs out.
  final bool expiry;

  /// Fuel types this applies to. Null means every car.
  final Set<String>? fuels;
  final String? hint;
}

const _combustion = {'petrol', 'diesel', 'hybrid'};

/// The belt note with its distances in kilometres when that is chosen.
String timingText(String note) => Units.metric
    ? note.replaceAll('60,000 to 100,000 miles', '100,000 to 160,000 km')
    : note;

/// Suggested gaps for the timing belt or chain: (label, months, miles, note).
const timingOptions = <String, (String, int, int, String)>{
  'belt': ('Belt', 60, 60000,
      'Rubber belts wear out and the engine can be wrecked if one snaps, so be cautious. Most cars '
      'want one every 5 to 10 years or 60,000 to 100,000 miles. Your handbook has the exact figure.'),
  'chain': ('Chain', 120, 120000,
      'A chain is meant to last far longer, often the life of the engine, but it can stretch. '
      'Have it checked around this point, or sooner if you hear a rattle on a cold start.'),
  'unsure': ('Not sure', 60, 60000,
      'Cautious middle ground until you know. Look up your engine code, or ask a garage, '
      'whether it is a belt or a chain.'),
};

const careCatalog = <CareTask>[
  CareTask('mot', 'MOT', Icons.fact_check_rounded, expiry: true),
  CareTask('tax', 'Road tax', Icons.receipt_long_rounded, expiry: true),
  CareTask('insurance', 'Insurance', Icons.shield_rounded, expiry: true),
  CareTask('breakdown', 'Breakdown cover', Icons.support_agent_rounded, expiry: true),
  CareTask('service', 'Full service', Icons.build_rounded,
      months: 12, miles: 12000, hint: 'Check your handbook; some cars need it more often.'),
  CareTask('oil', 'Engine oil and filter', Icons.oil_barrel_rounded,
      months: 12, miles: 10000, fuels: _combustion,
      hint: 'Short trips and hard driving mean changing it sooner.'),
  CareTask('air', 'Air filter', Icons.air_rounded,
      months: 24, miles: 20000, fuels: _combustion),
  CareTask('pollen', 'Pollen filter', Icons.filter_alt_rounded, months: 12),
  CareTask('plugs', 'Spark plugs', Icons.bolt_rounded,
      months: 48, miles: 40000, fuels: {'petrol', 'hybrid'},
      hint: 'Some cars use long-life plugs that last far longer.'),
  CareTask('glow', 'Glow plugs', Icons.whatshot_rounded,
      miles: 60000, fuels: {'diesel'},
      hint: 'Check them if the car is hard to start on cold mornings.'),
  CareTask('dieselfilter', 'Diesel fuel filter', Icons.local_gas_station_rounded,
      months: 24, miles: 20000, fuels: {'diesel'}),
  CareTask('dpf', 'DPF and EGR check', Icons.blur_on_rounded,
      months: 12, fuels: {'diesel'},
      hint: 'Regular longer runs at speed help the DPF clear itself.'),
  CareTask('adblue', 'AdBlue top-up', Icons.water_drop_rounded,
      miles: 6000, fuels: {'diesel'}),
  CareTask('timing', 'Timing belt or chain', Icons.settings_rounded,
      months: 60, miles: 60000, fuels: _combustion,
      hint: 'Say whether yours has a belt or a chain, because the usual gap is very different.'),
  CareTask('gearbox', 'Gearbox oil', Icons.settings_suggest_rounded,
      months: 60, miles: 60000, fuels: _combustion),
  CareTask('brakefluid', 'Brake fluid', Icons.opacity_rounded, months: 24),
  CareTask('brakes', 'Brake pads and discs', Icons.stop_circle_rounded,
      months: 12, miles: 12000),
  CareTask('coolant', 'Coolant', Icons.ac_unit_rounded, months: 60, miles: 60000),
  CareTask('battery12', '12V battery check', Icons.battery_charging_full_rounded, months: 36),
  CareTask('evbattery', 'High-voltage battery check', Icons.battery_full_rounded,
      months: 12, fuels: {'electric', 'hybrid'}),
  CareTask('tyres', 'Tyre check and rotation', Icons.tire_repair_rounded,
      months: 6, miles: 6000),
  CareTask('alignment', 'Wheel alignment', Icons.straighten_rounded, months: 24),
  CareTask('aircon', 'Air con regas', Icons.thermostat_rounded, months: 24),
  CareTask('wipers', 'Wiper blades', Icons.cleaning_services_rounded, months: 12),
];

enum Level { overdue, soon, ok, unset }

class TaskStatus {
  const TaskStatus(this.level, this.text, this.sort);
  final Level level;
  final String text;

  /// Smaller means more urgent.
  final double sort;
}

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
];

String dateText(DateTime d) => '${d.day} ${_monthNames[d.month - 1]} ${d.year}';

String milesText(int n) {
  final s = n.abs().toString();
  final out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
    out.write(s[i]);
  }
  return out.toString();
}

// Mileages are stored in miles. These change what is shown and typed to kilometres when chosen.
int _toUnit(int miles) => Units.metric ? (miles * 1.609344).round() : miles;
int _fromUnit(int shown) => Units.metric ? (shown / 1.609344).round() : shown;

/// A service gap in the chosen unit, as a round number (12,000 miles shows as 20,000 km).
int _niceUnit(int miles) {
  if (!Units.metric) return miles;
  final km = miles * 1.609344;
  final step = km < 15000 ? 1000 : (km < 60000 ? 5000 : 10000);
  final v = (km / step).round() * step;
  return v == 0 ? km.round() : v;
}

String _du() => Units.metric ? 'km' : 'miles';
String _shown(int miles) => milesText(_toUnit(miles));
String _shownGap(int miles) => milesText(_niceUnit(miles));

int? _int(Object? v) => v is num ? v.toInt() : null;

DateTime _addMonths(DateTime d, int months) {
  final first = DateTime(d.year, d.month + months, 1);
  final lastDay = DateTime(first.year, first.month + 1, 0).day;
  return DateTime(first.year, first.month, d.day > lastDay ? lastDay : d.day);
}

/// When a job is due by date, or null if it only goes by miles or has not been set up.
DateTime? dueDateOf(CareTask t, Map<String, dynamic> saved) {
  final months = _int(saved['months']) ?? t.months;
  final last = _int(saved['last']);
  final dueMs = _int(saved['due']);
  if (t.expiry) return dueMs == null ? null : DateTime.fromMillisecondsSinceEpoch(dueMs);
  if (last != null && months != null) {
    return _addMonths(DateTime.fromMillisecondsSinceEpoch(last), months);
  }
  return null;
}

/// Due dates for every car in the garage, for the daily notification check on the phone.
List<Map<String, dynamic>> careReminders(List<Map<String, dynamic>> garage) {
  final out = <Map<String, dynamic>>[];
  for (var i = 0; i < garage.length; i++) {
    final car = garage[i];
    final care = car['care'];
    if (care is! Map) continue;
    final tasks = care['tasks'] is Map
        ? Map<String, dynamic>.from(care['tasks'] as Map)
        : <String, dynamic>{};
    final fuel = car['fuel'] as String? ?? 'petrol';
    final model = (car['model'] as String? ?? '').trim();
    final name = model.isEmpty ? 'Car ${i + 1}' : model;
    final all = <CareTask>[
      ...careCatalog.where((t) => t.fuels == null || t.fuels!.contains(fuel)),
      for (final e in tasks.entries)
        if (e.key.startsWith('x') && e.value is Map && (e.value as Map)['name'] != null)
          CareTask(e.key, '${(e.value as Map)['name']}', Icons.build_circle_rounded, months: 12),
    ];
    for (final t in all) {
      final saved = tasks[t.id] is Map
          ? Map<String, dynamic>.from(tasks[t.id] as Map)
          : <String, dynamic>{};
      if (saved['hidden'] == true) continue;
      final due = dueDateOf(t, saved);
      if (due == null) continue;
      out.add({'id': '${i}_${t.id}', 'title': '$name: ${t.name}', 'due': due.millisecondsSinceEpoch});
    }
  }
  return out;
}

/// Works out when a job is due and how urgent it is.
TaskStatus statusOf(CareTask t, Map<String, dynamic> saved, DateTime now, int? currentMiles) {
  final months = _int(saved['months']) ?? t.months;
  final miles = _int(saved['miles']) ?? t.miles;
  final last = _int(saved['last']);
  final lastMiles = _int(saved['lastMiles']);
  final dueMs = _int(saved['due']);

  DateTime? dueDate;
  if (t.expiry) {
    if (dueMs != null) dueDate = DateTime.fromMillisecondsSinceEpoch(dueMs);
  } else if (last != null && months != null) {
    dueDate = _addMonths(DateTime.fromMillisecondsSinceEpoch(last), months);
  }
  final int? dueMiles = (!t.expiry && lastMiles != null && miles != null) ? lastMiles + miles : null;

  if (dueDate == null && dueMiles == null) {
    return const TaskStatus(Level.unset, 'Tap to say when it was last done', 1e12);
  }

  final days = dueDate?.difference(DateTime(now.year, now.month, now.day)).inDays;
  final left = (dueMiles != null && currentMiles != null) ? dueMiles - currentMiles : null;

  final overdueByDate = days != null && days < 0;
  final overdueByMiles = left != null && left <= 0;
  if (overdueByDate || overdueByMiles) {
    final text = overdueByDate
        ? 'Overdue by ${-days!} ${days == -1 ? 'day' : 'days'}'
        : 'Overdue by ${_shown(-left!)} ${_du()}';
    return TaskStatus(Level.overdue, text, overdueByDate ? days!.toDouble() : left!.toDouble() / 30);
  }

  final soonByDate = days != null && days <= 30;
  final soonByMiles = left != null && left <= 500;
  final parts = <String>[];
  if (dueDate != null) {
    parts.add(days! <= 30 ? 'Due in $days ${days == 1 ? 'day' : 'days'}' : 'Due ${dateText(dueDate)}');
  }
  if (dueMiles != null) {
    parts.add(left != null && left <= 500
        ? 'in ${_shown(left)} ${_du()}'
        : 'at ${_shown(dueMiles)} ${_du()}');
  }
  final text = parts.length == 2 ? '${parts[0]}, or ${parts[1]}' : parts.first;
  final sort = [if (days != null) days.toDouble(), if (left != null) left / 30].reduce((a, b) => a < b ? a : b);
  return TaskStatus(soonByDate || soonByMiles ? Level.soon : Level.ok, text, sort + 1000);
}

/// How far through its interval a job is, for the bar. [fraction] reaches 1 when it is due.
class Progress {
  const Progress(this.fraction, this.label);
  final double fraction;
  final String label;
}

/// Works out the bar for a job: miles used out of the interval, or time used out of it.
/// When a job goes by both, the one that is further along wins. Null when there is nothing to show.
Progress? progressOf(CareTask t, Map<String, dynamic> saved, DateTime now, int? currentMiles) {
  final months = _int(saved['months']) ?? t.months;
  final miles = _int(saved['miles']) ?? t.miles;
  final last = _int(saved['last']);
  final lastMiles = _int(saved['lastMiles']);
  final today = DateTime(now.year, now.month, now.day);

  Progress? byMiles;
  if (!t.expiry && miles != null && miles > 0 && lastMiles != null && currentMiles != null) {
    final used = currentMiles - lastMiles < 0 ? 0 : currentMiles - lastMiles;
    byMiles = Progress(used / miles, '${_shown(used)} of ${_shownGap(miles)} ${_du()}');
  }

  Progress? byDate;
  final due = dueDateOf(t, saved);
  if (due != null) {
    if (t.expiry) {
      // Renewals are yearly, so the bar fills over the last 365 days.
      final left = due.difference(today).inDays;
      byDate = Progress(
          1 - left / 365,
          left >= 0
              ? '$left ${left == 1 ? 'day' : 'days'} left'
              : 'Ran out on ${dateText(due)}');
    } else if (last != null && months != null) {
      final start = DateTime.fromMillisecondsSinceEpoch(last);
      final total = due.difference(start).inDays;
      final elapsed = today.difference(start).inDays;
      if (total > 0) {
        byDate = Progress(
            elapsed / total,
            months >= 3
                ? '${(elapsed / 30.4).floor()} of $months months'
                : '$elapsed of $total days');
      }
    }
  }

  if (byMiles == null) return byDate;
  if (byDate == null) return byMiles;
  return byMiles.fraction >= byDate.fraction ? byMiles : byDate;
}

/// Blue when fresh, green while healthy, amber as it nears, red when due.
Color barColour(double fraction) => fraction >= 1
    ? Palette.red
    : fraction >= 0.75
        ? Palette.amber
        : fraction >= 0.35
            ? Palette.green
            : Palette.cyan;

/// One job in the list: icon, name, a bar showing how far through it is, and when it is due.
class _TaskTile extends StatelessWidget {
  const _TaskTile(
      {required this.task, required this.status, required this.progress, required this.onTap});
  final CareTask task;
  final TaskStatus status;
  final Progress? progress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bar = progress == null
        ? Palette.muted
        : status.level == Level.overdue
            ? Palette.red
            : barColour(progress!.fraction);
    final badge = switch (status.level) {
      Level.overdue => ('Overdue', Palette.red),
      Level.soon => ('Due soon', Palette.amber),
      Level.ok => ('', Palette.muted),
      Level.unset => ('Not set up', Palette.muted),
    };
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                    color: bar.withAlpha(36), borderRadius: BorderRadius.circular(11)),
                child: Icon(task.icon, size: 19, color: bar)),
            const SizedBox(width: 14),
            Expanded(
                child: Text(task.name,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5))),
            if (badge.$1.isNotEmpty)
              Text(badge.$1,
                  style: TextStyle(color: badge.$2, fontWeight: FontWeight.w700, fontSize: 12.5)),
          ]),
          if (progress != null) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                  value: progress!.fraction.clamp(0.0, 1.0).toDouble(),
                  minHeight: 8,
                  backgroundColor: Palette.raised,
                  valueColor: AlwaysStoppedAnimation(bar)),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                  child: Text(progress!.label,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
            ]),
          ],
          Padding(
              padding: EdgeInsets.only(top: progress == null ? 6 : 2, left: progress == null ? 48 : 0),
              child: Text(status.text,
                  style: const TextStyle(color: Palette.muted, fontSize: 12.5, height: 1.3))),
        ]),
      ),
    );
  }
}

/// How many jobs on this car need attention, for showing a summary elsewhere.
int attentionCount(Map<String, dynamic> car, {int? currentMiles}) {
  final care = car['care'];
  if (care is! Map) return 0;
  final tasks = care['tasks'] is Map ? Map<String, dynamic>.from(care['tasks'] as Map) : {};
  final fuel = car['fuel'] as String? ?? 'petrol';
  var count = 0;
  for (final t in careCatalog.where((t) => t.fuels == null || t.fuels!.contains(fuel))) {
    final saved = tasks[t.id] is Map ? Map<String, dynamic>.from(tasks[t.id] as Map) : <String, dynamic>{};
    if (saved['hidden'] == true) continue;
    final level = statusOf(t, saved, DateTime.now(), currentMiles).level;
    if (level == Level.overdue || level == Level.soon) count++;
  }
  return count;
}

class CareScreen extends StatefulWidget {
  const CareScreen({super.key, required this.car, required this.persist});

  /// The car's entry in the garage. Changes are made on it directly, then [persist] saves it.
  final Map<String, dynamic> car;
  final Future<void> Function() persist;
  @override
  State<CareScreen> createState() => _CareScreenState();
}

class _CareScreenState extends State<CareScreen> {
  List<Drive> drives = [];
  List<Map<String, dynamic>> battery = [];
  List<Map<String, dynamic>> trims = []; // Per drive: average fuel trim (needs the OBD adapter).
  List<Map<String, dynamic>> warm = []; // Per drive: how hot the engine got (needs the OBD adapter).

  Map<String, dynamic> get care {
    final existing = widget.car['care'];
    if (existing is Map<String, dynamic>) return existing;
    final fresh = existing is Map ? Map<String, dynamic>.from(existing) : <String, dynamic>{};
    widget.car['care'] = fresh;
    return fresh;
  }

  Map<String, dynamic> get tasks {
    final existing = care['tasks'];
    if (existing is Map<String, dynamic>) return existing;
    final fresh = existing is Map ? Map<String, dynamic>.from(existing) : <String, dynamic>{};
    care['tasks'] = fresh;
    return fresh;
  }

  Map<String, dynamic> saved(String id) {
    final v = tasks[id];
    return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  String get fuel => widget.car['fuel'] as String? ?? 'petrol';
  bool get auto => care['auto'] == true;

  @override
  void initState() {
    super.initState();
    syncOdometer();
    loadDrives().then((d) {
      if (mounted) setState(() => drives = d);
    }).catchError((_) {});
  }

  /// Takes the car's own odometer reading when the OBD adapter has seen a newer one.
  Future<void> syncOdometer() async {
    try {
      final info = await channel.invokeMapMethod<String, dynamic>('obd');
      final raw = info?['battery'] as String?;
      if (raw != null && mounted) {
        setState(() => battery =
            (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList());
      }
      final rawWarm = info?['warm'] as String?;
      if (rawWarm != null && mounted) {
        setState(() => warm =
            (jsonDecode(rawWarm) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList());
      }
      final rawTrim = info?['trim'] as String?;
      if (rawTrim != null && mounted) {
        setState(() => trims =
            (jsonDecode(rawTrim) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList());
      }
      final km = (info?['odoKm'] as num?)?.toDouble();
      final at = (info?['odoAt'] as num?)?.toInt() ?? 0;
      if (km == null || at == 0) return;
      final odo = care['odo'];
      final known = odo is Map ? (_int(odo['date']) ?? 0) : 0;
      if (at <= known) return;
      care['odo'] = {'miles': (km * 0.621371).round(), 'date': at, 'fromCar': true};
      await widget.persist();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  /// The last mileage you typed in, plus drives this app recorded since, if you chose that.
  int? get miles {
    final odo = care['odo'];
    if (odo is! Map) return null;
    final base = _int(odo['miles']);
    final at = _int(odo['date']);
    if (base == null) return null;
    if (!auto || at == null) return base;
    final extra = drives.where((d) => d.start > at).fold<double>(0, (sum, d) => sum + d.miles);
    return base + extra.round();
  }

  /// Battery voltage checked at the end of each drive.
  Widget batteryCard() {
    if (battery.isEmpty) return const SizedBox.shrink();
    final last = battery.last;
    final rest = (last['rest'] as num?)?.toDouble();
    final run = (last['run'] as num?)?.toDouble();
    var colour = Palette.green;
    var verdict = 'Battery and charging look healthy.';
    if (run != null && run > 15.0) {
      colour = Palette.red;
      verdict = 'Charging too high. Have the alternator checked.';
    } else if (run != null && run < 13.0) {
      colour = Palette.red;
      verdict = 'Charging weakly while driving. The alternator or a connection may be failing.';
    } else if (rest != null && rest < 12.0) {
      colour = Palette.red;
      verdict = 'Battery is very low at rest. It may not start the car soon.';
    } else if (rest != null && rest < 12.4) {
      colour = Palette.amber;
      verdict = 'Battery is a little low. Short trips or age could be the cause.';
    }
    final rests = [for (final b in battery) if (b['rest'] is num) (b['rest'] as num).toDouble()];
    var trend = '';
    if (rests.length >= 8) {
      final recent = rests.sublist(rests.length - 4).reduce((a, b) => a + b) / 4;
      final before = rests.sublist(rests.length - 8, rests.length - 4).reduce((a, b) => a + b) / 4;
      if (before - recent > 0.15) trend = ' It has been slowly falling, so keep an eye on it.';
    }
    return Panel(
      glow: colour == Palette.green ? null : colour,
      child: Row(children: [
        Icon(Icons.battery_charging_full_rounded, color: colour),
        const SizedBox(width: 14),
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              [
                if (run != null) '${run.toStringAsFixed(1)} V driving',
                if (rest != null) '${rest.toStringAsFixed(1)} V resting',
              ].join('  ·  '),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          Text('$verdict$trend', style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
        ])),
      ]),
    );
  }

  /// Many short drives stop the engine ever getting properly hot, which is hard on it. How strict this
  /// is, and what it suggests, depends on the engine: a diesel particulate filter needs a long steady
  /// run to clean itself, a petrol engine needs to get its oil hot, and a hybrid's engine runs
  /// least of all. With the OBD adapter the advice uses how hot your engine actually got.
  Widget shortTripsCard() {
    if (fuel == 'electric') return const SizedBox.shrink();
    final diesel = fuel == 'diesel', hybrid = fuel == 'hybrid';
    final now = DateTime.now();
    final from = now.subtract(const Duration(days: 14)).millisecondsSinceEpoch;
    final recent = drives.where((d) => d.start >= from).toList();

    // How strict: a diesel is warned sooner than a petrol, and a hybrid later.
    final minTrips = diesel ? 5 : hybrid ? 8 : 6;
    final share = diesel ? 0.5 : hybrid ? 0.7 : 0.65;
    bool isShort(Drive d) => d.miles < 3 || d.durationMs < 10 * 60000;
    if (recent.length < minTrips) return const SizedBox.shrink();
    final short = recent.where(isShort).length;
    if (short < recent.length * share) return const SizedBox.shrink();

    // The run that would put it right, in minutes.
    var minutes = diesel ? 25 : 20;
    final usable = warm.where((w) => w['start'] is num && (w['start'] as num) < 70).toList();
    final lastEight = (usable.length > 8 ? usable.sublist(usable.length - 8) : usable);
    final reached = lastEight.where((w) => w['warmUpMs'] is num).toList();
    String? obdLine;
    if (lastEight.length >= 3) {
      if (reached.isEmpty) {
        obdLine = 'Extra detail from your adapter: from cold in ${lastEight.length} recent drives, '
            'the engine never reached working temperature (80°C).';
        minutes += 10;
      } else {
        final avgWarm = reached.fold<double>(0, (t, w) => t + (w['warmUpMs'] as num).toDouble()) /
            reached.length /
            60000;
        obdLine = 'Extra detail from your adapter: it reached working temperature (80°C) in ${reached.length} of '
            '${lastEight.length} recent cold starts, taking about ${avgWarm.ceil()} min each time.';
        // Time to warm up, then a good run with the oil and exhaust fully hot.
        minutes = max(minutes, avgWarm.ceil() + (diesel ? 20 : 12));
      }
    }
    final mph = diesel ? 50 : 40;
    final miles = (distValue(minutes * mph / 60 * metresPerMile) / 5).round() * 5;

    // A proper run already, recently enough, means there is nothing to say.
    final window = Duration(days: diesel ? 7 : 14);
    final proper = drives
        .where((d) =>
            d.durationMs >= minutes * 60000 * 0.8 && d.averageMph >= (diesel ? 40 : 20))
        .toList()
      ..sort((a, b) => b.start.compareTo(a.start));
    if (proper.isNotEmpty && now.difference(proper.first.date) < window) return const SizedBox.shrink();
    final lastRun = proper.isEmpty
        ? 'There is no run like that in your recorded drives.'
        : 'Your last one was ${now.difference(proper.first.date).inDays} days ago.';

    final avgMiles = recent.fold<double>(0, (t, d) => t + d.miles) / recent.length;
    final avgMins = recent.fold<int>(0, (t, d) => t + d.durationMs) / recent.length / 60000;
    final stats = '$short of ${recent.length} trips in two weeks were short. Your average trip is '
        '${(Units.metric ? avgMiles * 1.609344 : avgMiles).toStringAsFixed(1)} ${_du()} and ${avgMins.round()} minutes.';
    final advice = diesel
        ? 'The particulate filter only burns itself clean on a sustained, hot run. A good drive to aim for is '
            'about $miles ${_du()} (around $minutes minutes) at ${speedText(50)} or more, such as a dual carriageway. $lastRun'
        : hybrid
            ? 'The petrol engine hardly runs on short trips, so it rarely gets hot. A good drive to aim for is '
                'about $miles ${_du()} (around $minutes minutes) at a steady speed, so the engine runs long enough '
                'to heat the oil and exhaust. $lastRun'
            : 'Oil and exhaust need around $minutes minutes to get fully hot, which burns off the moisture and '
                'fuel that short trips leave in the oil. A good drive to aim for is about $miles ${_du()} at a steady speed. $lastRun';
    return Panel(
      glow: Palette.amber,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.timer_outlined, color: Palette.amber),
        const SizedBox(width: 14),
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('A longer drive could help',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          const SizedBox(height: 2),
          Text(stats, style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
          const SizedBox(height: 4),
          Text(advice, style: const TextStyle(fontSize: 12.5)),
          if (obdLine != null) ...[
            const SizedBox(height: 4),
            Text(obdLine, style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
          ],
          const SizedBox(height: 4),
          const Text('Only a suggestion, so there is no need to change how you drive.',
              style: TextStyle(color: Palette.muted, fontSize: 12)),
        ])),
      ]),
    );
  }

  /// Needs the OBD adapter. A fuel trim far from zero, drive after drive, means the engine is working
  /// to correct its mixture, which usually points to an air leak, a dirty sensor or a fuelling fault.
  Widget fuelTrimCard() {
    final recent = trims.length > 6 ? trims.sublist(trims.length - 6) : trims;
    if (recent.length < 4) return const SizedBox.shrink();
    final avg = recent.fold<double>(0, (t, e) => t + ((e['long'] as num?)?.toDouble() ?? 0)) / recent.length;
    if (avg.abs() < 10) return const SizedBox.shrink();
    final high = avg > 0;
    return Panel(
      glow: Palette.amber,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.tune_rounded, color: Palette.amber),
        const SizedBox(width: 14),
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Fuel mixture trim ${high ? '+' : ''}${avg.toStringAsFixed(0)}%',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          Text(
              high
                  ? 'Over your last ${recent.length} drives the engine has been adding extra fuel to keep the mixture right. '
                      'That can mean an air leak, a dirty air-flow sensor or a weak fuel supply. Worth mentioning at your next service.'
                  : 'Over your last ${recent.length} drives the engine has been taking fuel away to keep the mixture right. '
                      'That can mean a leaking injector or a faulty sensor. Worth mentioning at your next service.',
              style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
        ])),
      ]),
    );
  }

  Future<void> save() async {
    try {
      await widget.persist();
    } catch (e) {
      if (mounted) say(context, 'Could not save: $e');
    }
    if (mounted) setState(() {});
  }

  List<CareTask> get tasksForCar =>
      careCatalog.where((t) => t.fuels == null || t.fuels!.contains(fuel)).toList();

  /// Jobs you added yourself.
  List<MapEntry<String, Map<String, dynamic>>> get custom => [
        for (final e in tasks.entries)
          if (e.key.startsWith('x') && e.value is Map && (e.value as Map)['name'] != null)
            MapEntry(e.key, Map<String, dynamic>.from(e.value as Map)),
      ];

  Future<void> editMileage() async {
    final controller = TextEditingController(text: miles == null ? '' : _toUnit(miles!).toString());
    final value = await showDialog<int>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Mileage on the clock'),
        content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(suffixText: _du())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(d, int.tryParse(controller.text.replaceAll(',', '').trim())),
              child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value < 0) return;
    care['odo'] = {'miles': _fromUnit(value), 'date': DateTime.now().millisecondsSinceEpoch};
    await save();
  }

  Future<void> addOwn() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Add your own'),
        content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 30,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'What needs doing?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, controller.text.trim()), child: const Text('Add')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    final id = 'x${DateTime.now().millisecondsSinceEpoch}';
    tasks[id] = <String, dynamic>{'name': name, 'months': 12};
    await save();
    if (mounted) openTask(CareTask(id, name, Icons.build_circle_rounded, months: 12));
  }

  Future<void> openTask(CareTask t) async {
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Palette.panel,
      builder: (s) => _TaskSheet(task: t, saved: saved(t.id), miles: miles),
    );
    if (result == null) return;
    final keep = saved(t.id);
    if (result['remove'] == true) {
      if (t.id.startsWith('x')) {
        tasks.remove(t.id);
      } else {
        keep['hidden'] = true;
        tasks[t.id] = keep;
      }
    } else {
      keep
        ..addAll(result)
        ..remove('remove');
      tasks[t.id] = keep;
      // Doing a job at a mileage is also a fresh reading of the clock.
      final at = _int(result['lastMiles']);
      final odo = care['odo'];
      if (at != null && (odo is! Map || at > (_int(odo['miles']) ?? 0))) {
        care['odo'] = {'miles': at, 'date': DateTime.now().millisecondsSinceEpoch};
      }
    }
    await save();
  }

  /// Lets you choose which hidden jobs to bring back, instead of all of them at once.
  Future<void> restoreHidden() async {
    final hiddenIds = [
      for (final e in tasks.entries)
        if (e.value is Map && (e.value as Map)['hidden'] == true) e.key
    ];
    if (hiddenIds.isEmpty) return;
    String nameOf(String id) {
      for (final t in careCatalog) {
        if (t.id == id) return t.name;
      }
      final v = tasks[id];
      return v is Map && v['name'] != null ? '${v['name']}' : id;
    }

    final chosen = <String>{};
    final picked = await showModalBottomSheet<Set<String>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: Palette.panel,
      builder: (sheet) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text('Show hidden jobs',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
              const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text('Tick the ones you want back.', style: TextStyle(color: Palette.muted))),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final id in hiddenIds)
                    CheckboxListTile(
                        value: chosen.contains(id),
                        title: Text(nameOf(id)),
                        controlAffinity: ListTileControlAffinity.leading,
                        onChanged: (v) => setSheet(() => v == true ? chosen.add(id) : chosen.remove(id))),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Row(children: [
                  Expanded(
                      child: OutlinedButton(
                          onPressed: () => Navigator.pop(sheet, hiddenIds.toSet()),
                          child: const Text('Show all'))),
                  const SizedBox(width: 10),
                  Expanded(
                      child: FilledButton(
                          onPressed: chosen.isEmpty ? null : () => Navigator.pop(sheet, {...chosen}),
                          child: Text(chosen.isEmpty ? 'Show' : 'Show ${chosen.length}'))),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
    if (picked == null || picked.isEmpty) return;
    for (final id in picked) {
      final e = tasks[id];
      if (e is Map) {
        tasks[id] = Map<String, dynamic>.from(e)..remove('hidden');
      }
    }
    await save();
  }

  Future<void> setFuel(String value) async {
    widget.car['fuel'] = value;
    await save();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final current = miles;
    final rows = <(CareTask, TaskStatus)>[];
    var hidden = 0;
    for (final t in [
      ...tasksForCar,
      for (final c in custom) CareTask(c.key, c.value['name'] as String, Icons.build_circle_rounded, months: 12),
    ]) {
      final s = saved(t.id);
      if (s['hidden'] == true) {
        hidden++;
        continue;
      }
      rows.add((t, statusOf(t, s, now, current)));
    }
    rows.sort((a, b) => a.$2.sort.compareTo(b.$2.sort));
    final attention = rows.where((r) => r.$2.level == Level.overdue || r.$2.level == Level.soon).toList();
    final upcoming = rows.where((r) => r.$2.level == Level.ok).toList();
    final unset = rows.where((r) => r.$2.level == Level.unset).toList();

    Widget row((CareTask, TaskStatus) r) => _TaskTile(
        task: r.$1,
        status: r.$2,
        progress: progressOf(r.$1, saved(r.$1.id), now, current),
        onTap: () => openTask(r.$1));

    Widget group(String title, List<(CareTask, TaskStatus)> list) => list.isEmpty
        ? const SizedBox.shrink()
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SectionLabel(title),
            Panel(
                padding: EdgeInsets.zero,
                child: Column(children: [
                  for (var i = 0; i < list.length; i++) ...[
                    if (i > 0) const Divider(height: 1, thickness: 0.5, indent: 16, endIndent: 16, color: Palette.line),
                    row(list[i]),
                  ]
                ])),
          ]);

    final model = (widget.car['model'] as String? ?? '').trim();
    return Scaffold(
      body: PageFrame(
        title: 'Maintenance',
        subtitle: '${model.isEmpty ? 'Your car' : model}. Kept on this phone only.',
        children: [
          Panel(
            onTap: editMileage,
            child: Row(children: [
              const Icon(Icons.speed_rounded, color: Palette.cyan),
              const SizedBox(width: 14),
              Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(current == null ? 'Add your mileage' : '${_shown(current)} ${_du()}',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                Text(
                    current == null
                        ? 'Needed for reminders that go by ${Units.metric ? 'distance' : 'miles'}'
                        : auto
                            ? 'Your last reading plus drives recorded here. Tap to update.'
                            : 'Tap to update from your dashboard',
                    style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
              ])),
              const Icon(Icons.chevron_right_rounded, color: Palette.muted),
            ]),
          ),
          SizedBox(
            height: 44,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final f in fuelTypes.entries)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                      label: Text(f.value), selected: fuel == f.key, onSelected: (_) => setFuel(f.key)),
                ),
            ]),
          ),
          const SizedBox(height: 4),
          Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
              child: Text(
                  'The list follows the fuel type: petrol cars get spark plugs, diesels get glow plugs, '
                  'DPF and AdBlue, and electric cars skip oil.',
                  style: const TextStyle(color: Palette.muted, fontSize: 12))),
          batteryCard(),
          shortTripsCard(),
          fuelTrimCard(),
          group('Needs attention', attention),
          group('Coming up', upcoming),
          group('Not set up yet', unset),
          const SizedBox(height: 4),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(children: [
              ToggleRow(
                  icon: Icons.route_rounded,
                  title: 'Count drives from this app',
                  subtitle: 'Adds the distance it records to your last reading. Turn on only for the car you drive.',
                  value: auto,
                  onChanged: (v) async {
                    care['auto'] = v;
                    await save();
                  }),
              MenuRow(
                  icon: Icons.account_balance_wallet_rounded,
                  title: 'Running costs',
                  subtitle: 'Fuel, repairs, damage, mods and more by month',
                  colour: Palette.violet,
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => CostsScreen(car: widget.car, persist: widget.persist)))),
              MenuRow(
                  icon: Icons.local_gas_station_rounded,
                  title: 'Fuel',
                  subtitle: 'What you use and spend, and how smoothly you drive',
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => FuelScreen(car: widget.car, persist: widget.persist)))),
              MenuRow(
                  icon: Icons.bluetooth_searching_rounded,
                  title: 'Read my car',
                  subtitle: 'Mileage and fault codes from your OBD adapter',
                  onTap: () async {
                    await Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => ObdScreen(car: widget.car, persist: widget.persist)));
                    if (mounted) setState(() {});
                  }),
              MenuRow(
                  icon: Icons.add_rounded,
                  title: 'Add your own',
                  subtitle: 'A job that is not on the list',
                  onTap: addOwn),
              if (hidden > 0)
                MenuRow(
                    icon: Icons.visibility_rounded,
                    title: 'Hidden jobs ($hidden)',
                    subtitle: 'Choose which to show again',
                    colour: Palette.muted,
                    onTap: restoreHidden),
            ]),
          ),
        ],
      ),
    );
  }
}

/// Fields for one job. Pops with the new values, or {'remove': true}.
class _TaskSheet extends StatefulWidget {
  const _TaskSheet({required this.task, required this.saved, required this.miles});
  final CareTask task;
  final Map<String, dynamic> saved;
  final int? miles;
  @override
  State<_TaskSheet> createState() => _TaskSheetState();
}

class _TaskSheetState extends State<_TaskSheet> {
  late final TextEditingController milesNow, everyMonths, everyMiles;
  DateTime? date; // Expiry date, or the day it was last done.
  String? variant; // For the timing belt or chain: 'belt', 'chain' or 'unsure'.
  bool milesGuessed = false; // The mileage box was filled from the odometer, not typed.

  CareTask get t => widget.task;

  @override
  void initState() {
    super.initState();
    final s = widget.saved;
    final stamp = t.expiry ? _int(s['due']) : _int(s['last']);
    date = stamp == null ? null : DateTime.fromMillisecondsSinceEpoch(stamp);
    variant = s['variant'] as String?;
    milesGuessed = !t.expiry && _int(s['lastMiles']) == null && widget.miles != null;
    final lastAt = _int(s['lastMiles']) ?? widget.miles;
    milesNow = TextEditingController(text: lastAt == null ? '' : _toUnit(lastAt).toString());
    everyMonths = TextEditingController(text: (_int(s['months']) ?? t.months)?.toString() ?? '');
    final gap = _int(s['miles']) ?? t.miles;
    everyMiles = TextEditingController(text: gap == null ? '' : _niceUnit(gap).toString());
  }

  @override
  void dispose() {
    milesNow.dispose();
    everyMonths.dispose();
    everyMiles.dispose();
    super.dispose();
  }

  int? number(TextEditingController c) => int.tryParse(c.text.replaceAll(',', '').trim());

  Future<void> pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: date ?? now,
      firstDate: DateTime(now.year - 15),
      lastDate: DateTime(now.year + 15),
    );
    if (picked == null) return;
    setState(() {
      date = picked;
      // The odometer now is not the mileage it was at on an earlier day, so do not pretend it is.
      final now = DateTime.now();
      final isToday = picked.year == now.year && picked.month == now.month && picked.day == now.day;
      if (milesGuessed && !isToday) {
        milesNow.clear();
        milesGuessed = false;
      }
    });
  }

  /// A plain-words "next due" line, worked out from the day it was done plus the gap.
  String? get nextDueText {
    final d = date;
    if (t.expiry || d == null) return null;
    final months = number(everyMonths);
    final miles = number(everyMiles);
    final parts = <String>[];
    if (months != null && months > 0) parts.add(dateText(_addMonths(d, months)));
    final at = number(milesNow);
    if (miles != null && miles > 0 && at != null) parts.add('${milesText(at + miles)} ${_du()}');
    return parts.isEmpty ? null : 'Next due: ${parts.join(' or ')}';
  }

  void done({bool today = false}) {
    final when = today ? DateTime.now() : date;
    if (when == null) {
      say(context, t.expiry ? 'Choose the date it runs out.' : 'Choose the day it was done.');
      return;
    }
    final out = <String, dynamic>{};
    if (t.expiry) {
      out['due'] = when.millisecondsSinceEpoch;
    } else {
      out['last'] = when.millisecondsSinceEpoch;
      out['lastMiles'] = number(milesNow) == null ? null : _fromUnit(number(milesNow)!);
      out['months'] = number(everyMonths);
      out['miles'] = number(everyMiles) == null ? null : _fromUnit(number(everyMiles)!);
      if (t.id == 'timing') out['variant'] = variant;
    }
    Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) {
    final field = Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(children: [
        Expanded(
            child: TextField(
                controller: everyMonths,
                onChanged: (_) => setState(() {}),
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Every', suffixText: 'months'))),
        const SizedBox(width: 12),
        Expanded(
            child: TextField(
                controller: everyMiles,
                onChanged: (_) => setState(() {}),
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: 'Or every', suffixText: _du()))),
      ]),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(t.icon, color: Palette.cyan),
            const SizedBox(width: 12),
            Expanded(
                child: Text(t.name,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
          ]),
          if (t.hint != null)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(t.hint!, style: const TextStyle(color: Palette.muted, fontSize: 13))),
          if (t.id == 'timing') ...[
            const SizedBox(height: 12),
            const Text('What does your car have?', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final e in timingOptions.entries)
                ChoiceChip(
                    label: Text(e.value.$1),
                    selected: variant == e.key,
                    onSelected: (_) => setState(() {
                          variant = e.key;
                          everyMonths.text = '${e.value.$2}';
                          everyMiles.text = '${_niceUnit(e.value.$3)}';
                        })),
            ]),
            if (variant != null)
              Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(timingText(timingOptions[variant]!.$4),
                      style: const TextStyle(color: Palette.muted, fontSize: 13))),
          ],
          const SizedBox(height: 14),
          Panel(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            onTap: pickDate,
            child: Row(children: [
              Expanded(child: Text(t.expiry ? 'Runs out on' : 'Last done')),
              Text(date == null ? 'Choose a date' : dateText(date!),
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: date == null ? Palette.muted : Palette.text)),
            ]),
          ),
          if (!t.expiry) ...[
            TextField(
                controller: milesNow,
                onChanged: (_) => setState(() => milesGuessed = false),
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                    labelText: 'Mileage when it was done (optional)', suffixText: _du())),
            field,
            if (nextDueText != null)
              Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(nextDueText!,
                      style: const TextStyle(color: Palette.cyan, fontWeight: FontWeight.w700))),
          ],
          const SizedBox(height: 16),
          if (!t.expiry)
            FilledButton(onPressed: () => done(today: true), child: const Text('Done today')),
          if (!t.expiry) const SizedBox(height: 8),
          if (t.expiry)
            FilledButton(onPressed: done, child: const Text('Save'))
          else
            OutlinedButton(onPressed: done, child: const Text('Save the date I chose')),
          TextButton(
              onPressed: () => Navigator.pop(context, <String, dynamic>{'remove': true}),
              child: Text(t.id.startsWith('x') ? 'Delete' : 'Hide this one',
                  style: const TextStyle(color: Palette.muted))),
        ]),
      ),
    );
  }
}
