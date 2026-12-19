import 'traffic.dart';
import 'units.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'car_art.dart';
import 'data.dart';
import 'disclosure.dart';
import 'drive_stats.dart';
import 'friends.dart';
import 'map.dart';
import 'profile.dart';
import 'stats_screen.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Units.load();
  await EtaMode.load();
  SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle.light.copyWith(
      statusBarColor: Colors.transparent, systemNavigationBarColor: Palette.background));
  runApp(MaterialApp(
      title: 'DriveMates',
      debugShowCheckedModeBanner: false,
      theme: appTheme(),
      home: const Shell()));
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int tab = 0;

  @override
  void initState() {
    super.initState();
    channel.invokeMethod('navStop'); // Clears a journey left over from a closed app.
    WidgetsBinding.instance.addPostFrameCallback((_) => setUp());
    start();
  }

  /// Starts drive detection. The explanation comes first, once the screen is up. If it is
  /// declined, the app does not ask again at launch (the Permissions row and the Drive screen
  /// still offer it).
  Future<void> setUp() async {
    var ask = true;
    if (await getSecret('launchAsk') != '0') {
      if (!mounted) return;
      ask = await ensureDetectionDisclosure(context);
      if (!ask) await putSecret('launchAsk', '0');
    } else {
      final status = await channel.invokeMapMethod<String, dynamic>('permissionStatus');
      ask = status?['detection'] == true;
    }
    await channel.invokeMethod('setup', {'ask': ask});
  }

  Future<void> start() async {
    try {
      await loadIdentity();
      await syncProfiles(); // Any problem is shown on the Friends screen.
    } catch (_) {
      // Tried again when the Friends screen opens.
    }
  }

  @override
  Widget build(BuildContext context) {
    const pages = [HomeTab(), MapScreen(), FriendsScreen(), StatsScreen()];
    return Scaffold(
      body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: KeyedSubtree(key: ValueKey(tab), child: pages[tab])),
      bottomNavigationBar: ValueListenableBuilder<bool>(
        valueListenable: navHidden,
        builder: (context, hidden, _) => AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          alignment: Alignment.bottomCenter,
          child: hidden && tab == 1
              ? const SizedBox(width: double.infinity)
              : PillNav(selected: tab, onSelected: (i) => setState(() => tab = i)),
        ),
      ),
    );
  }
}

class HomeTab extends StatefulWidget {
  const HomeTab({super.key});
  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  Map<String, dynamic> data = {}, profile = {};
  List<Drive> drives = [];
  String name = '';
  Timer? timer;
  int ticks = 0;

  @override
  void initState() {
    super.initState();
    refresh();
    loadMine();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      refresh();
      if (++ticks % 10 == 0) loadMine();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    final d = await channel.invokeMapMethod<String, dynamic>('state');
    if (mounted && d != null) setState(() => data = d);
  }

  Future<void> loadMine() async {
    final p = await loadMyProfile();
    final list = await loadDrives();
    final n = await getSecret('name') ?? '';
    if (mounted) {
      setState(() {
        profile = p;
        drives = list;
        name = n;
      });
    }
  }

  Future<void> openProfile() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const ProfileScreen()));
    await loadMine();
  }

  Future<void> share(bool on) async {
    try {
      if (on) {
        if (!await ensureLocationDisclosure(context)) return;
        final text = await channel.invokeMethod<String>('shareOn');
        if (mounted) say(context, text);
      } else {
        await channel.invokeMethod('ghost');
        if (mounted) say(context, 'Ghost mode on. Your location was removed from the server.');
      }
    } on PlatformException catch (e) {
      if (mounted) {
        say(
            context,
            on
                ? e.message
                : 'Sharing stopped, but removal failed (${e.message}). It expires within 24 hours.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = data['status'] as String? ?? 'IDLE';
    final (label, colour) = switch (status) {
      'DRIVING' => ('Driving', Palette.green),
      'ASKED' => ('Are you driving?', Palette.amber),
      'NOT_DRIVING' => ('Riding along', Palette.violet),
      _ => ('Parked', Palette.cyan),
    };
    final detecting = data['detecting'] == true;
    final sharing = data['sharing'] == true;
    final needsLocation = data['recordDrives'] == true && data['canRecord'] == false;
    final model = carName(validCarType(profile['carType']));
    final week = Totals.of(drives, DateTime.now());
    return PageFrame(
      title: name.isEmpty ? 'DriveMates' : 'Hi, $name',
      action: GestureDetector(
          onTap: openProfile,
          child: Semantics(
              button: true,
              label: 'Your profile',
              child: Avatar(
                  photo: profile['photo'] as Uint8List?,
                  name: name,
                  size: 50,
                  ring: Palette.cyan))),
      children: [
        Panel(
          glow: status == 'IDLE' ? null : colour,
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(children: [
            Row(children: [
              Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                      color: colour.withAlpha(36), borderRadius: BorderRadius.circular(30)),
                  child: Row(children: [
                    Icon(Icons.circle, size: 9, color: colour),
                    const SizedBox(width: 7),
                    Text(label,
                        style: TextStyle(color: colour, fontWeight: FontWeight.w800, fontSize: 13)),
                  ])),
              const Spacer(),
              Text(detecting ? 'Detection on' : 'Detection off',
                  style: const TextStyle(color: Palette.muted, fontSize: 12)),
            ]),
            const SizedBox(height: 18),
            Container(
              decoration: BoxDecoration(
                  gradient: RadialGradient(
                      colors: [colour.withAlpha(60), Colors.transparent], radius: 0.65)),
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: CarArt(
                  type: profile['carType'] as String?,
                  colour: profile['carColour'] as int?,
                  width: 250),
            ),
            const SizedBox(height: 6),
            GestureDetector(
              onTap: openProfile,
              child: Text(model,
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            ),
            if (status == 'ASKED')
              const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('Answer from the notification, only when it is safe.',
                      textAlign: TextAlign.center, style: TextStyle(color: Palette.muted))),
          ]),
        ),
        if (!detecting || needsLocation)
          Panel(
              glow: Palette.amber,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(!detecting
                    ? 'Permissions are needed to detect your drives.'
                    : 'Allow location all the time to record your routes.'),
                const SizedBox(height: 12),
                FilledButton(
                    onPressed: () async {
                      if (!detecting) {
                        if (await ensureDetectionDisclosure(context)) {
                          await putSecret('launchAsk', '1');
                          await channel.invokeMethod('setup', {'ask': true});
                        }
                      } else if (await ensureLocationDisclosure(context)) {
                        final text = await channel.invokeMethod<String>('allowRecording');
                        if (context.mounted) say(context, text);
                      }
                    },
                    child: const Text('Allow')),
              ])),
        Panel(
          padding: EdgeInsets.zero,
          glow: sharing ? Palette.cyan : null,
          child: ToggleRow(
              icon: sharing ? Icons.location_on_rounded : Icons.visibility_off_rounded,
              title: sharing ? 'Sharing location' : 'Ghost mode',
              subtitle: sharing
                  ? 'Live while driving, occasional when parked · '
                      'last upload ${data['shareStatus'] ?? 'waiting'}'
                  : 'Friends cannot see where you are',
              value: sharing,
              onChanged: share),
        ),
        const SectionLabel('This week'),
        TileGrid(tiles: [
          StatTile(
              icon: Icons.route_rounded,
              label: '${Units.metric ? 'Km' : 'Miles'} this week',
              value: formatMiles(week.weekMetres)),
          StatTile(
              icon: Icons.verified_rounded,
              colour: Palette.green,
              label: 'Drives under $limitText in a row',
              value: '${week.streak}'),
        ]),
        if (drives.isNotEmpty) DriveCard(drive: drives.first, onChanged: loadMine),
        if (status != 'IDLE')
          OutlinedButton.icon(
              onPressed: () => channel.invokeMethod('end'),
              icon: const Icon(Icons.stop_rounded),
              label: const Text('End trip')),
      ],
    );
  }
}
