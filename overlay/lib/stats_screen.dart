import 'package:flutter/material.dart';
import 'data.dart';
import 'achievements.dart';
import 'drive_stats.dart';
import 'review.dart';
import 'speed.dart';
import 'units.dart';
import 'explore.dart';
import 'theme.dart';

/// How driving time divides between the speed colours.
class SpeedBar extends StatelessWidget {
  const SpeedBar({super.key, required this.bands, this.legend = true, this.height = 12});
  final List<int> bands;
  final bool legend;
  final double height;

  @override
  Widget build(BuildContext context) {
    final total = bands.fold(0, (a, b) => a + b);
    String share(int ms) {
      if (total == 0 || ms == 0) return '0%';
      final percent = ms * 100 / total;
      return percent < 1 ? '<1%' : '${percent.round()}%';
    }

    return Column(children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(height),
        child: SizedBox(
          height: height,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (total == 0) const Expanded(child: ColoredBox(color: Palette.raised)),
            for (var i = 0; i < bands.length; i++)
              if (bands[i] > 0)
                // At least a sliver, so a short time over 70 can still be seen.
                Expanded(
                    flex: (bands[i] * 1000 / total).round().clamp(8, 1000),
                    child: ColoredBox(color: Color(speedBands[i].colour))),
          ]),
        ),
      ),
      if (legend) const SizedBox(height: 12),
      if (legend)
        Row(children: [
          for (var i = 0; i < speedBands.length; i++)
            Expanded(
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.circle, size: 8, color: Color(speedBands[i].colour)),
                  const SizedBox(width: 3),
                  Flexible(
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(bandLabel(i),
                              style: const TextStyle(color: Palette.muted, fontSize: 11)))),
                ]),
                Text(share(bands[i]), style: const TextStyle(fontWeight: FontWeight.w800)),
              ]),
            ),
        ]),
    ]);
  }
}

/// One drive in a list. Tapping it opens the route.
class DriveCard extends StatelessWidget {
  const DriveCard({super.key, required this.drive, required this.onChanged});
  final Drive drive;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => Panel(
        onTap: () async {
          await Navigator.push(
              context, MaterialPageRoute(builder: (_) => ReviewScreen(drive: drive)));
          onChanged();
        },
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
                child: Text(formatDate(drive.date),
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
            if (drive.hasRoute)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                    color: (drive.oversShown > 0 ? Palette.red : Palette.green).withAlpha(36),
                    borderRadius: BorderRadius.circular(20)),
                child: Text(drive.oversShown > 0 ? 'Over $limitText × ${drive.oversShown}' : 'Under $limitText',
                    style: TextStyle(
                        color: drive.oversShown > 0 ? Palette.red : Palette.green,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800)),
              ),
          ]),
          const SizedBox(height: 4),
          Text(
              '${formatMiles(drive.metres)} $distUnitShort  ·  ${formatDuration(drive.durationMs)}'
              '${drive.hasRoute ? '' : '  ·  no route saved'}',
              style: const TextStyle(color: Palette.muted)),
          if (drive.hasRoute) const SizedBox(height: 12),
          if (drive.hasRoute) SpeedBar(bands: drive.bandsShown!, legend: false, height: 7),
        ]),
      );
}

class _WeekChart extends StatelessWidget {
  const _WeekChart(this.weeks);
  final List<double> weeks;

  @override
  Widget build(BuildContext context) {
    final most = weeks.fold(1.0, (a, b) => b > a ? b : a);
    return SizedBox(
      height: 140,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < weeks.length; i++)
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(weeks[i] == 0 ? '' : '${weeks[i].round()}',
                      style: const TextStyle(fontSize: 11, color: Palette.muted))),
              const SizedBox(height: 4),
              Container(
                  height: 4 + 90 * weeks[i] / most,
                  margin: const EdgeInsets.symmetric(horizontal: 5),
                  decoration: BoxDecoration(
                      color: i == weeks.length - 1 ? Palette.cyan : Palette.raised,
                      borderRadius: BorderRadius.circular(8))),
              const SizedBox(height: 6),
              Text(i == weeks.length - 1 ? 'Now' : '-${weeks.length - 1 - i}w',
                  style: const TextStyle(fontSize: 10, color: Palette.muted)),
            ]),
          ),
      ]),
    );
  }
}

class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});
  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  List<Drive>? drives;
  Map<String, dynamic> profile = {};
  bool showDrives = false;
  int shown = 20;

  @override
  void initState() {
    super.initState();
    load();
  }

  List<Map<String, dynamic>> friendList = [];
  Map<String, Map> friendProfiles = {};

  Future<void> load() async {
    final list = await loadDrives();
    final p = await loadMyProfile();
    List<Map<String, dynamic>> fl = [];
    Map<String, Map> fp = {};
    try {
      fl = await loadFriends();
      fp = await loadFriendProfiles();
    } catch (_) {}
    if (mounted) {
      setState(() {
        drives = list;
        profile = p;
        friendList = fl;
        friendProfiles = fp;
      });
    }
  }

  Future<void> shareStats(bool on) async {
    await channel.invokeMethod('setProfile', {
      'carType': profile['carType'],
      'carModel': profile['carModel'],
      'carColour': profile['carColour'],
      'shareStats': on,
    });
    await load();
    final problem = await syncProfiles();
    if (mounted) {
      say(context, problem ?? (on ? 'Friends can now see your totals.' : 'Your totals are private.'));
    }
  }

  Widget tab(String text, bool value) => Expanded(
        child: GestureDetector(
          onTap: () => setState(() => showDrives = value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
                color: showDrives == value ? Palette.raised : Colors.transparent,
                borderRadius: BorderRadius.circular(30)),
            child: Text(text,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: showDrives == value ? Palette.text : Palette.muted)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final list = drives;
    return PageFrame(title: 'Stats', subtitle: 'Your driving, kept on this phone', children: [
      Container(
          padding: const EdgeInsets.all(4),
          margin: const EdgeInsets.only(bottom: 14),
          decoration: BoxDecoration(
              color: Palette.panel, borderRadius: BorderRadius.circular(34)),
          child: Row(children: [tab('Overview', false), tab('Drives', true)])),
      if (list == null)
        const Center(child: CircularProgressIndicator())
      else if (showDrives)
        ...driveList(list)
      else
        ...overview(list),
    ]);
  }

  List<Widget> driveList(List<Drive> list) => [
        if (list.isEmpty)
          Panel(
              child: Text('No drives yet. Drives of at least ${Units.metric ? '0.3 km' : '0.2 miles'} appear here when they end.')),
        for (final d in list.take(shown))
          DriveCard(key: ValueKey(d.start), drive: d, onChanged: load),
        if (list.length > shown)
          TextButton(
              onPressed: () => setState(() => shown += 20), child: const Text('Show more')),
      ];

  List<Widget> board(Totals t, bool sharing) {
    final entries = <Ranked>[
      if (sharing) Ranked('You', t.metres, t.count, me: true),
      for (final f in friendList)
        if (friendProfiles[f['publicKey']]?['metres'] is num)
          Ranked('${f['name']}', (friendProfiles[f['publicKey']]!['metres'] as num).toDouble(),
              (friendProfiles[f['publicKey']]!['drives'] as num?)?.toInt() ?? 0),
    ];
    final ranked = leaderboard(entries);
    return [
      const SectionLabel('Friends leaderboard'),
      Panel(
        child: ranked.length < 2
            ? const Text(
                'Turn on "Share my totals" below and ask friends to do the same. '
                'Ranked by distance only, never by speed.',
                style: TextStyle(color: Palette.muted))
            : Column(children: [
                for (var i = 0; i < ranked.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(children: [
                      SizedBox(
                          width: 28,
                          child: Text('${i + 1}',
                              style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16,
                                  color: i == 0 ? Palette.amber : Palette.muted))),
                      Expanded(
                          child: Text(ranked[i].name,
                              style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  color: ranked[i].me ? Palette.cyan : Palette.text))),
                      Text('${formatMiles(ranked[i].metres)} $distUnitShort · ${ranked[i].drives} drives',
                          style: const TextStyle(color: Palette.muted, fontSize: 13)),
                    ]),
                  ),
              ]),
      ),
    ];
  }

  List<Widget> overview(List<Drive> list) {
    final t = Totals.of(list, DateTime.now());
    final sharing = profile['shareStats'] == true;
    return [
      Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Total distance', style: TextStyle(color: Palette.muted)),
          Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
            Text(formatMiles(t.metres),
                style: const TextStyle(fontSize: 54, fontWeight: FontWeight.w800, letterSpacing: -2)),
            const SizedBox(width: 8),
            Text(distUnit, style: const TextStyle(fontSize: 18, color: Palette.muted)),
          ]),
          const SizedBox(height: 12),
          _WeekChart(Units.metric ? t.weeks.map((w) => w * 1.609344).toList() : t.weeks),
          Text('${Units.metric ? 'Km' : 'Miles'} per week', style: TextStyle(color: Palette.muted, fontSize: 12)),
        ]),
      ),
      Panel(
        onTap: () => Navigator.push(
            context, MaterialPageRoute(builder: (_) => const ExploreScreen())),
        child: Row(children: [
          const Icon(Icons.map_rounded, color: Palette.cyan, size: 34),
          const SizedBox(width: 14),
          const Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Roads driven', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            Text('Your routes on one glowing map', style: TextStyle(color: Palette.muted)),
          ])),
          const Icon(Icons.chevron_right_rounded, color: Palette.muted),
        ]),
      ),
      TileGrid(tiles: [
        StatTile(icon: Icons.directions_car_rounded, label: 'Drives', value: '${t.count}'),
        StatTile(
            icon: Icons.schedule_rounded,
            colour: Palette.amber,
            label: 'Time driving',
            value: formatDuration(t.durationMs)),
        StatTile(
            icon: Icons.emoji_events_rounded,
            colour: Palette.amber,
            label: 'Longest drive ($distUnit)',
            value: formatMiles(t.longestMetres)),
        StatTile(
            icon: Icons.hourglass_bottom_rounded,
            colour: Palette.violet,
            label: 'Longest time',
            value: formatDuration(t.longestMs)),
        StatTile(
            icon: Icons.speed_rounded,
            colour: Palette.green,
            label: 'Average moving speed',
            value: speedText(t.averageMph)),
        StatTile(
            icon: Icons.bolt_rounded,
            colour: Palette.red,
            label: 'Top speed (private)',
            value: speedText(t.topMph)),
        StatTile(
            icon: Icons.calendar_month_rounded,
            label: '${Units.metric ? 'Km' : 'Miles'} this month',
            value: formatMiles(t.monthMetres)),
        StatTile(
            icon: Icons.straighten_rounded,
            colour: Palette.violet,
            label: 'Average drive ($distUnit)',
            value: (Units.metric ? t.averageMiles * 1.609344 : t.averageMiles).toStringAsFixed(1)),
        StatTile(
            icon: Icons.nightlight_round,
            colour: Palette.violet,
            label: 'Night drives (9pm–5am)',
            value: '${t.night}'),
        StatTile(
            icon: Icons.event_available_rounded,
            colour: Palette.green,
            label: 'Days driven',
            value: '${t.days}'),
        StatTile(
            icon: Icons.today_rounded,
            label: 'Busiest day',
            value: t.busiestDay ?? '–'),
        StatTile(
            icon: Icons.date_range_rounded,
            label: '${Units.metric ? 'Km' : 'Miles'} this week',
            value: formatMiles(t.weekMetres)),
      ]),
      const SectionLabel('Speed'),
      Panel(child: SpeedBar(bands: t.bands)),
      Panel(
        glow: t.recorded > 0 && t.streak > 0 ? Palette.green : null,
        child: Row(children: [
          const Icon(Icons.verified_user_rounded, color: Palette.green, size: 34),
          const SizedBox(width: 14),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${t.clean} of ${t.recorded} drives stayed at $limitText or under',
                style: const TextStyle(fontWeight: FontWeight.w800)),
            Text('Current run: ${t.streak}', style: const TextStyle(color: Palette.muted)),
          ])),
        ]),
      ),
      const Padding(
          padding: EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Text(
              'Speeds come from GPS and are approximate. They are not checked against each '
              "road's limit, so 40 in a 30 zone still shows green.",
              style: TextStyle(color: Palette.muted, fontSize: 12))),
      const SectionLabel('Achievements'),
      Panel(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Column(children: [
          for (final b in achievementsFor(t))
            ListTile(
              dense: true,
              leading: Icon(b.earned ? Icons.emoji_events_rounded : Icons.lock_outline_rounded,
                  color: b.earned ? Palette.amber : Palette.muted),
              title: Text(b.title, style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(b.detail, style: const TextStyle(color: Palette.muted, fontSize: 12)),
                  if (!b.earned) ...[
                    const SizedBox(height: 6),
                    ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                            value: b.fraction,
                            minHeight: 5,
                            color: Palette.cyan,
                            backgroundColor: Palette.raised)),
                  ],
                ]),
              ),
            ),
        ]),
      ),
      ...board(t, sharing),
      const SectionLabel('Sharing'),
      Panel(
        padding: EdgeInsets.zero,
        child: ToggleRow(
            icon: Icons.ios_share_rounded,
            title: 'Share my totals with friends',
            subtitle: 'Only drive count, total distance and longest drive. Never speeds or routes.',
            value: sharing,
            onChanged: shareStats),
      ),
    ];
  }
}
