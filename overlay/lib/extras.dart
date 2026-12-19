import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'backup.dart';
import 'data.dart';
import 'disclosure.dart';
import 'guidance.dart';
import 'spots.dart';
import 'theme.dart';
import 'traffic.dart';
import 'units.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic> data = {};
  int spotMiles = 5;
  String voiceStatus = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final miles = await loadSpotMiles();
    final voice = await channel.invokeMethod<String>('voiceStatus') ?? '';
    if (mounted) setState(() {
      spotMiles = miles;
      voiceStatus = voice;
    });
    final d = await channel.invokeMapMethod<String, dynamic>('extras');
    final s = await channel.invokeMapMethod<String, dynamic>('state');
    if (mounted && d != null) {
      setState(() => data = {...d, 'car': s?['car'], 'log': s?['log']});
    }
  }

  Future<void> toggle(String name, bool value) async {
    if (name == 'recordDrives' && value && !await ensureLocationDisclosure(context)) {
      await load(); // Declined: the switch stays off.
      return;
    }
    await channel.invokeMethod('setOption', {'name': name, 'value': value});
    if (name == 'recordDrives' && value) {
      final text = await channel.invokeMethod<String>('allowRecording');
      if (mounted) say(context, text);
    }
    await load();
  }

  Future<void> chooseSpotMiles() async {
    final picked = await showDialog<int>(
      context: context,
      builder: (c) => SimpleDialog(title: const Text('Surprise spots within'), children: [
        for (final m in spotChoices)
          SimpleDialogOption(
              onPressed: () => Navigator.pop(c, m),
              child: Text('$m miles${m == spotMiles ? '  ✓' : ''}')),
      ]),
    );
    if (picked == null) return;
    await saveSpotMiles(picked);
    await load();
  }

  Future<void> chooseVoice() async {
    final raw = await channel.invokeMethod<List>('voiceList') ?? [];
    if (!mounted) return;
    if (raw.isEmpty) {
      final why = await channel.invokeMethod<String>('voiceDiagnose') ?? '';
      if (!mounted) return;
      return say(context, 'No voices available. $why');
    }
    final current = data['voiceName'] as String? ?? 'drivemates-neural';
    final picked = await showModalBottomSheet<Map>(
      context: context,
      showDragHandle: true,
      builder: (c) => ListView(children: [
        for (final v in raw.cast<Map>())
          ListTile(
            title: Text('${v['label']}'),
            subtitle: Text('${v['quality']}'),
            trailing: v['name'] == current ? const Icon(Icons.check_rounded, color: Palette.cyan) : null,
            onTap: () => Navigator.pop(c, v),
          ),
      ]),
    );
    if (picked == null) return;
    await channel.invokeMethod('voiceSet', {'name': picked['name']});
    await channel.invokeMethod('voiceSpeak',
        {'text': speakable('In 300 yards, turn left onto High Street'), 'force': true});
    await load();
  }

  Future<void> testVoice() async {
    final spoken = await channel.invokeMethod<bool>('voiceSpeak',
            {'text': speakable('In 300 yards, turn left onto the A5'), 'force': true}) ??
        false;
    final probe = await channel.invokeMethod<String>('voiceProbe') ?? '';
    final why = await channel.invokeMethod<String>('voiceDiagnose') ?? '';
    if (!mounted) return;
    say(context, '${spoken ? 'Playing the test line.' : 'Nothing could speak.'} $why $probe');
  }

  /// Shows what is allowed, and lets you ask again or open the phone's own settings for the app.
  /// (Android stops showing its prompt after it has been refused twice, so settings is the only way.)
  Future<void> showPermissions() async {
    final status = await channel.invokeMapMethod<String, dynamic>('permissionStatus');
    if (!mounted) return;
    final detection = status?['detection'] == true, location = status?['location'] == true;
    Widget line(bool ok, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Icon(ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
              color: ok ? Palette.green : Palette.amber, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ]));
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.shield_rounded, color: Palette.cyan),
        title: const Text('Permissions', textAlign: TextAlign.center, style: TextStyle(fontSize: 18)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          line(detection, 'Drive detection (motion, Bluetooth, notifications)'),
          line(location, 'Location, all the time'),
          const SizedBox(height: 8),
          Text(
              detection && location
                  ? 'Everything is allowed. You can change anything in your phone\'s settings.'
                  : 'If no prompt appears when you tap Allow, Android has stopped asking. Open the phone settings, '
                      'then Permissions, and switch them on there.',
              style: const TextStyle(color: Palette.muted, fontSize: 13)),
        ]),
        actions: [
          if (!(detection && location))
            TextButton(onPressed: () => Navigator.pop(c, 'ask'), child: const Text('Allow')),
          TextButton(onPressed: () => Navigator.pop(c, 'settings'), child: const Text('Phone settings')),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
        ],
      ),
    );
    if (choice == 'settings') {
      await channel.invokeMethod('appSettings');
    } else if (choice == 'ask') {
      if (!detection) {
        if (!mounted || !await ensureDetectionDisclosure(context)) return;
        await putSecret('launchAsk', '1');
        await channel.invokeMethod('setup', {'ask': true});
      } else if (mounted && await ensureLocationDisclosure(context)) {
        final text = await channel.invokeMethod<String>('allowRecording');
        if (mounted && text != null) say(context, text);
      }
    }
  }

  Future<void> setHome() async {
    final ok = await channel.invokeMethod<bool>('setHome') ?? false;
    if (!mounted) return;
    say(context, ok ? 'Home saved on this phone only.' : 'No location yet. Open the map first.');
    await load();
  }

  Future<void> testServer() async {
    String? result;
    try {
      result = await channel.invokeMethod<String>('testServer');
      result = await syncProfiles() ?? result;
    } on PlatformException catch (e) {
      result = e.message;
    }
    if (mounted) say(context, result);
  }

  Future<void> chooseCar() async {
    final devices = await channel.invokeListMethod<Map>('devices') ?? [];
    if (!mounted) return;
    final picked = await showDialog<Map>(
      context: context,
      builder: (c) => SimpleDialog(title: const Text('Which one is your car?'), children: [
        if (devices.isEmpty)
          const Padding(
              padding: EdgeInsets.all(24),
              child: Text('No devices. Allow "Nearby devices", turn Bluetooth on and pair your car.')),
        for (final d in devices)
          SimpleDialogOption(onPressed: () => Navigator.pop(c, d), child: Text('${d['name']}')),
        SimpleDialogOption(
            onPressed: () => Navigator.pop(c, <String, String?>{}),
            child: const Text('No car (always ask me)')),
      ]),
    );
    if (picked != null) {
      await channel.invokeMethod('setCar', {'name': picked['name'], 'address': picked['address']});
      await load();
    }
  }

  Future<void> clearHistory() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
          title: const Text('Delete all drives?'),
          content: const Text('Routes and totals cannot be recovered.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete all')),
          ]),
    );
    if (yes != true) return;
    await channel.invokeMethod('clearTrips');
    syncProfiles();
    if (mounted) say(context, 'Drive history deleted.');
  }

  Widget group(List<Widget> rows) =>
      Panel(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(children: rows));

  @override
  Widget build(BuildContext context) {
    final log = (data['log'] as List?) ?? [];
    return Scaffold(
      body: PageFrame(title: 'Settings', children: [
        const SectionLabel('Setup'),
        group([
          MenuRow(
              icon: Icons.bluetooth_rounded,
              title: 'Car Bluetooth',
              subtitle: '${data['car'] ?? 'Not set'}',
              onTap: chooseCar),
          MenuRow(
              icon: Icons.home_rounded,
              title: 'Home',
              subtitle: data['homeSet'] == true
                  ? 'Set. Tap to use your current location'
                  : 'Tap to use your current location',
              onTap: setHome),
          MenuRow(
              icon: Icons.shield_rounded,
              title: 'Permissions',
              subtitle: 'See what is allowed, and change it',
              onTap: showPermissions),
          if (!playBuild)
            MenuRow(
                icon: Icons.cloud_done_rounded,
                title: 'Test server',
                subtitle: 'Check the connection and profiles',
                onTap: testServer),
          if (privacyPolicyUrl.isNotEmpty)
            MenuRow(
                icon: Icons.privacy_tip_rounded,
                title: 'Privacy policy',
                subtitle: 'How your data is handled',
                onTap: openPrivacyPolicy),
        ]),
        const SectionLabel('Units'),
        group([
          ToggleRow(
              icon: Icons.speed_rounded,
              colour: Palette.green,
              title: 'Kilometres and km/h',
              subtitle: Units.metric
                  ? 'Speeds in km/h and distances in km'
                  : 'Off: speeds in mph and distances in miles',
              value: Units.metric,
              onChanged: (v) async {
                await Units.save(v);
                if (mounted) setState(() {});
              }),
          ToggleRow(
              icon: Icons.traffic_rounded,
              colour: Palette.amber,
              title: 'Allow for typical traffic in ETA',
              subtitle: EtaMode.withTraffic
                  ? 'ETA adds the usual delay for the time of day and type of road. Not live traffic.'
                  : 'ETA assumes clear roads. Friends can still see both.',
              value: EtaMode.withTraffic,
              onChanged: (v) async {
                await EtaMode.save(v);
                if (mounted) setState(() {});
              }),
        ]),
        const SectionLabel('Fun'),
        group([
          MenuRow(
              icon: Icons.casino_rounded,
              colour: Palette.violet,
              title: 'Surprise spot distance',
              subtitle: 'Within $spotMiles miles of you',
              onTap: chooseSpotMiles),
        ]),
        const SectionLabel('Voice guidance'),
        group([
          ToggleRow(
              icon: Icons.record_voice_over_rounded,
              colour: Palette.cyan,
              title: 'Spoken directions',
              subtitle: 'Turn instructions read out while you navigate',
              value: data['voiceOn'] != false,
              onChanged: (v) => toggle('voiceOn', v)),
          if (!playBuild) ...[
            MenuRow(
                icon: Icons.graphic_eq_rounded,
                colour: Palette.violet,
                title: 'Voice',
                subtitle: voiceStatus == 'ready'
                    ? 'DriveMates voice is built in. Pick another to hear a sample'
                    : 'Built-in voice: $voiceStatus. Using your phone\'s voices',
                onTap: chooseVoice),
            MenuRow(
                icon: Icons.play_circle_rounded,
                colour: Palette.amber,
                title: 'Test voice',
                subtitle: 'Says a sample line, or tells you what is wrong',
                onTap: testVoice),
          ],
          MenuRow(
              icon: Icons.download_rounded,
              colour: Palette.green,
              title: 'Get more voices',
              subtitle: 'Opens your phone\'s text-to-speech settings',
              onTap: () => channel.invokeMethod('voiceSettings')),
        ]),
        const SectionLabel('Alerts and privacy'),
        group([
          ToggleRow(
              icon: Icons.timeline_rounded,
              colour: Palette.green,
              title: 'Record my drives',
              subtitle: 'Route and speed, saved only on this phone',
              value: data['recordDrives'] == true,
              onChanged: (v) => toggle('recordDrives', v)),
          ToggleRow(
              icon: Icons.notifications_rounded,
              colour: Palette.violet,
              title: 'Friend alerts',
              subtitle: 'When parked, checked about every 15 minutes',
              value: data['alerts'] == true,
              onChanged: (v) => toggle('alerts', v)),
          ToggleRow(
              icon: Icons.bolt_rounded,
              colour: Palette.cyan,
              title: 'Instant mode',
              subtitle: 'Instant alerts and live parked location. Keeps a notification showing',
              value: data['liveAlways'] == true,
              onChanged: (v) => toggle('liveAlways', v)),
          MenuRow(
              icon: Icons.notifications_off_rounded,
              colour: Palette.violet,
              title: 'Hide the driving notification',
              subtitle: 'Turn off "Driving notification" on the next screen. This only hides the '
                  'notification. Drive detection, sharing and alerts keep working, but you will no '
                  'longer see when DriveMates is running in the background',
              onTap: () => channel.invokeMethod('notificationSettings')),
          ToggleRow(
              icon: Icons.speed_rounded,
              colour: Palette.amber,
              title: 'Share my live speed',
              subtitle: 'Shown to friends while driving. Off by default',
              value: data['shareSpeed'] == true,
              onChanged: (v) => toggle('shareSpeed', v)),
        ]),
        const SectionLabel('Backup'),
        group([
          MenuRow(
              icon: Icons.lock_rounded,
              colour: Palette.green,
              title: 'Back up my account',
              subtitle: 'An encrypted file with your keys, friends, garage and places',
              onTap: () => backUpAccount(context)),
          MenuRow(
              icon: Icons.restore_rounded,
              colour: Palette.amber,
              title: 'Restore from a backup',
              subtitle: 'Replaces the account on this phone',
              onTap: () => restoreAccount(context)),
        ]),
        if (!playBuild) ...[
          const SectionLabel('Testing'),
          group([
            MenuRow(
                icon: Icons.notifications_active_rounded,
                title: 'Test the driving prompt',
                onTap: () => channel.invokeMethod('test')),
            ExpansionTile(
                shape: const Border(),
                title: const Text('Recent events'),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (log.isEmpty) const Text('Nothing yet'),
                  for (final line in log)
                    Text('$line', style: const TextStyle(color: Palette.muted, fontSize: 12)),
                ]),
          ]),
        ],
        TextButton(
            onPressed: clearHistory,
            child: const Text('Delete all drive history', style: TextStyle(color: Palette.red))),
      ]),
    );
  }
}
