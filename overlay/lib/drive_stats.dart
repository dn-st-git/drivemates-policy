// Drive records and the totals worked out from them. Pure Dart.

import 'units.dart';

const metresPerMile = 1609.344;

class Drive {
  Drive(
      {required this.start,
      required this.end,
      required this.metres,
      required this.durationMs,
      this.movingMs = 0,
      this.topMph = 0,
      this.overs = 0,
      this.bands,
      this.bandsKm,
      this.oversKm});
  final int start, end, durationMs, movingMs;
  final int? oversKm;
  final int overs;
  final double metres, topMph;

  /// Time in each speed band. Null for trips saved before routes were recorded.
  final List<int>? bands;
  final List<int>? bandsKm;

  /// Whether to count in km/h bands (50, 80, 100, 110) or mph ones, as chosen in Settings.
  List<int>? get bandsShown => Units.metric ? (bandsKm ?? bands) : bands;
  int get oversShown => Units.metric ? (oversKm ?? overs) : overs;

  bool get hasRoute => bands != null;
  DateTime get date => DateTime.fromMillisecondsSinceEpoch(start);
  double get miles => metres / metresPerMile;
  double get averageMph => movingMs > 0 ? miles / (movingMs / 3600000) : 0;

  static Drive fromMap(Map m) {
    final start = (m['start'] as num).toInt(), end = (m['end'] as num).toInt();
    return Drive(
        start: start,
        end: end,
        metres: (m['metres'] as num).toDouble(),
        durationMs: (m['durationMs'] as num?)?.toInt() ?? end - start,
        movingMs: (m['movingMs'] as num?)?.toInt() ?? 0,
        topMph: (m['topMph'] as num?)?.toDouble() ?? 0,
        overs: (m['overs'] as num?)?.toInt() ?? 0,
        bands: (m['bands'] as List?)?.map((b) => (b as num).toInt()).toList(),
        bandsKm: (m['bandsKm'] as List?)?.map((b) => (b as num).toInt()).toList(),
        oversKm: (m['oversKm'] as num?)?.toInt());
  }
}

const weekdayNames = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'
];

/// Monday of the week, counted in calendar days so clock changes do not matter.
DateTime weekStart(DateTime d) => DateTime(d.year, d.month, d.day - (d.weekday - 1));

class Totals {
  int count = 0, durationMs = 0, longestMs = 0;
  int recorded = 0, clean = 0, streak = 0, night = 0, days = 0;
  double metres = 0, longestMetres = 0, topMph = 0, averageMph = 0;
  double weekMetres = 0, monthMetres = 0;
  List<int> bands = List.filled(5, 0);

  /// Miles in each of the last eight weeks, oldest first.
  List<double> weeks = List.filled(8, 0);
  String? busiestDay;

  double get averageMiles => count == 0 ? 0 : metres / metresPerMile / count;

  /// [drives] may be in any order.
  static Totals of(Iterable<Drive> drives, DateTime now) {
    final t = Totals();
    final list = drives.toList()..sort((a, b) => b.start.compareTo(a.start));
    final thisWeek = weekStart(now);
    final dates = <String>{};
    final weekdays = List.filled(7, 0.0); // Distance driven on each day of the week.
    var movingMs = 0;
    var movingMetres = 0.0;
    var streakAlive = true;
    for (final d in list) {
      final date = d.date;
      t.count++;
      t.metres += d.metres;
      t.durationMs += d.durationMs;
      if (d.metres > t.longestMetres) t.longestMetres = d.metres;
      if (d.durationMs > t.longestMs) t.longestMs = d.durationMs;
      dates.add('${date.year}-${date.month}-${date.day}');
      weekdays[date.weekday - 1] += d.metres;
      if (date.hour >= 21 || date.hour < 5) t.night++;
      if (date.year == now.year && date.month == now.month) t.monthMetres += d.metres;
      // Rounded, because a week containing a clock change is an hour short or long.
      final ago = (thisWeek.difference(weekStart(date)).inHours / 168).round();
      if (ago == 0) t.weekMetres += d.metres;
      if (ago >= 0 && ago < 8) t.weeks[7 - ago] += d.metres / metresPerMile;
      if (d.hasRoute) {
        t.recorded++;
        movingMs += d.movingMs;
        movingMetres += d.metres;
        if (d.topMph > t.topMph) t.topMph = d.topMph;
        for (var i = 0; i < 5; i++) {
          t.bands[i] += d.bandsShown![i];
        }
        if (d.oversShown == 0) {
          t.clean++;
          if (streakAlive) t.streak++;
        } else {
          streakAlive = false;
        }
      }
    }
    t.days = dates.length;
    if (movingMs > 0) t.averageMph = movingMetres / metresPerMile / (movingMs / 3600000);
    if (list.isNotEmpty) {
      var best = 0;
      for (var i = 1; i < 7; i++) {
        if (weekdays[i] > weekdays[best]) best = i;
      }
      t.busiestDay = weekdayNames[best];
    }
    return t;
  }
}

/// Distance number in the chosen unit (miles or km). The name is kept from before units existed.
String formatMiles(double metres) => distNumber(metres);

String formatDuration(int ms) {
  final minutes = (ms / 60000).round();
  if (ms > 0 && ms < 60000) return '${(ms / 1000).round()}s';
  return minutes < 60 ? '${minutes}m' : '${minutes ~/ 60}h ${minutes % 60}m';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String formatDate(DateTime d) =>
    '${weekdayNames[d.weekday - 1].substring(0, 3)} ${d.day} ${_months[d.month - 1]}, '
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
