import 'units.dart';
import 'drive_stats.dart';

class Badge {
  const Badge(this.title, this.detail, this.progress, this.goal);
  final String title, detail;
  final double progress, goal;
  bool get earned => progress >= goal;
  double get fraction => goal <= 0 ? 0 : (progress / goal).clamp(0, 1).toDouble();
}

/// Milestones worked out on this phone from your own totals. Speed never earns a badge.
List<Badge> achievementsFor(Totals t) {
  final miles = distValue(t.metres);
  final u = distUnit;
  return [
    Badge('First drive', 'Finish one drive', t.count.toDouble(), 1),
    Badge('Regular', '25 drives', t.count.toDouble(), 25),
    Badge('Road warrior', '100 drives', t.count.toDouble(), 100),
    Badge('100 $u', 'Drive 100 $u in total', miles, 100),
    Badge('1,000 $u', 'Drive 1,000 $u in total', miles, 1000),
    Badge('10,000 $u', 'Drive 10,000 $u in total', miles, 10000),
    Badge('Long haul', 'One drive of 100 $u', distValue(t.longestMetres), 100),
    Badge('Smooth operator', '10 recorded drives in a row at $limitText or under', t.streak.toDouble(), 10),
    Badge('Night owl', '10 drives between 9pm and 5am', t.night.toDouble(), 10),
    Badge('Every day', 'Drive on 30 different days', t.days.toDouble(), 30),
  ];
}

class Ranked {
  const Ranked(this.name, this.metres, this.drives, {this.me = false});
  final String name;
  final double metres;
  final int drives;
  final bool me;
}

/// Most miles first. Only distance and drive count, never speed.
List<Ranked> leaderboard(List<Ranked> entries) =>
    [...entries]..sort((a, b) => b.metres.compareTo(a.metres));
