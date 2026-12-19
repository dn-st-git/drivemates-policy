import 'units.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'car_art.dart';
import 'data.dart';
import 'drive_stats.dart';
import 'friend_card.dart';
import 'friends_map.dart';
import 'messages.dart';
import 'pairing.dart';
import 'theme.dart';

/// What a friend is doing, in words, with its colour.
(String, Color) friendStatus(Map? location, DateTime now) {
  if (location == null) return ('No location shared', Palette.muted);
  final age = now.difference(DateTime.fromMillisecondsSinceEpoch(location['time'] as int));
  final ago = age.inMinutes < 1
      ? 'just now'
      : age.inMinutes < 60
          ? '${age.inMinutes} min ago'
          : '${age.inHours} h ago';
  if (location['driving'] == true && age.inMinutes < 5) return ('Driving now', Palette.green);
  return ('Last seen $ago', Palette.muted);
}

String friendTotals(Map? profile) {
  final drives = profile?['drives'] as int?;
  if (drives == null) return 'Totals not shared';
  return '$drives ${drives == 1 ? 'drive' : 'drives'} · '
      '${formatMiles((profile!['metres'] as num).toDouble())} $distUnit';
}

class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key});
  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen> {
  List<Map<String, dynamic>>? friends;
  Map<String, Map> profiles = {}, locations = {};
  String? error, problem;
  Timer? timer;
  int ticks = 0;
  // The friends list is a sheet that can be pulled down to leave just the map.
  // Closed height in pixels: the handle plus the Friends row with its + button, and nothing below.
  static const _closedPixels = 84.0, _sheetOpen = 0.62;
  double get _sheetClosed => (_closedPixels / bodyHeight).clamp(0.05, 0.3);
  final sheet = DraggableScrollableController();
  double bodyHeight = 800;

  /// Sends one of the quick messages to every friend.
  Future<void> messageAll() async {
    final everyone = friends ?? [];
    if (everyone.isEmpty) return say(context, 'Add a friend first.');
    await showMessagePicker(context, 'Message everyone', (type) async {
      try {
        for (final f in everyone) {
          await channel.invokeMethod('poke', {'publicKey': f['publicKey'], 'type': type});
        }
        if (mounted) {
          say(context, 'Sent to ${everyone.length} ${everyone.length == 1 ? 'friend' : 'friends'}');
        }
      } on PlatformException catch (e) {
        if (mounted) say(context, e.message ?? 'Could not send');
      }
    });
  }

  Future<void> toggleSheet() async {
    if (!sheet.isAttached) return;
    await sheet.animateTo(sheet.size > (_sheetClosed + _sheetOpen) / 2 ? _sheetClosed : _sheetOpen,
        duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
  }

  @override
  void initState() {
    super.initState();
    load();
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      refreshLocations();
      if (++ticks % 8 == 0) sync();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    sheet.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      await loadIdentity();
      final list = await loadFriends();
      final saved = await loadFriendProfiles();
      if (!mounted) return;
      setState(() {
        friends = list;
        profiles = saved;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load your friends: $e');
      return;
    }
    await refreshLocations();
    await sync();
  }

  Future<void> sync() async {
    final result = await syncProfiles();
    final saved = await loadFriendProfiles();
    if (mounted) {
      setState(() {
        problem = result;
        profiles = saved;
      });
    }
  }

  Future<void> refreshLocations() async {
    try {
      final list = await channel.invokeListMethod<Map>('friendLocations') ?? [];
      if (mounted) {
        setState(() => locations = {for (final l in list) l['publicKey'] as String: l});
      }
    } on PlatformException catch (_) {
      // Offline: keep what was shown before.
    }
  }

  Future<void> open(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    await load();
  }

  @override
  Widget build(BuildContext context) {
    final list = friends;
    final now = DateTime.now();
    // Whoever is driving comes first.
    final sorted = [...?list]..sort((a, b) {
        int rank(Map f) =>
            friendStatus(locations[f['publicKey']], now).$2 == Palette.green ? 0 : 1;
        return rank(a).compareTo(rank(b));
      });
    final driving = sorted.where((f) => friendStatus(locations[f['publicKey']], now).$2 == Palette.green).length;
    Widget row(Map<String, dynamic> f) {
      final key = f['publicKey'] as String;
      final profile = profiles[key];
      final (status, colour) = friendStatus(locations[key], now);
      return Panel(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        glow: colour == Palette.green ? Palette.green : null,
        onTap: () => open(FriendScreen(friend: f, profile: profile, location: locations[key])),
        child: Row(children: [
          Avatar(
              photo: profile?['photo'] as Uint8List?,
              name: '${f['name']}',
              size: 58,
              ring: colour == Palette.green ? Palette.green : null),
          const SizedBox(width: 14),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${f['name']}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            Text(status, style: TextStyle(color: colour, fontSize: 13, fontWeight: FontWeight.w600)),
            Text(friendTotals(profile),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Palette.muted, fontSize: 12)),
          ])),
          if (profile?['carType'] != null)
            Column(mainAxisSize: MainAxisSize.min, children: [
              CarArt(
                  type: profile!['carType'] as String,
                  colour: profile['carColour'] as int?,
                  width: 88),
              if (carName(profile['carType'] as String?).isNotEmpty)
                SizedBox(
                    width: 88,
                    child: Text(carName(profile['carType'] as String?),
                        maxLines: 1,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Palette.muted, fontSize: 11))),
            ]),
        ]),
      );
    }

    return Material(
      color: Palette.background,
      child: LayoutBuilder(builder: (context, box) {
        bodyHeight = box.maxHeight;
        return Stack(children: [
          // The map fills the screen; the list slides over it.
          Positioned.fill(
              child: FriendsMap(
                  friends: [...?list],
                  profiles: profiles,
                  locations: locations,
                  onFriendTap: (f) => showFriendCard(context,
                      friend: f,
                      profile: profiles[f['publicKey']],
                      location: locations[f['publicKey']]).then((_) => load()),
                  coveredAtBottom: () =>
                      (sheet.isAttached ? sheet.size : _sheetOpen) * bodyHeight)),
          DraggableScrollableSheet(
            controller: sheet,
            initialChildSize: _sheetOpen,
            minChildSize: _sheetClosed,
            maxChildSize: _sheetOpen,
            snap: true,
            snapSizes: [_sheetClosed, _sheetOpen],
            builder: (context, scroll) => Container(
              decoration: const BoxDecoration(
                  color: Palette.background,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                  boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 18)]),
              child: ListView(
                  controller: scroll,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
                  children: [
                    Semantics(
                      button: true,
                      label: 'Show or hide the friends list',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: toggleSheet,
                        child: Center(
                            child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                  color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                        )),
                      ),
                    ),
                    Row(children: [
                      const Expanded(
                          child: Text('Friends',
                              style: TextStyle(
                                  fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.8))),
                      RoundIcon(Icons.chat_bubble_rounded,
                          label: 'Message everyone',
                          onTap: messageAll),
                      const SizedBox(width: 10),
                      RoundIcon(Icons.add_rounded,
                          label: 'Add a friend',
                          colour: Palette.cyan,
                          onTap: () => open(const AddFriendScreen())),
                    ]),
                    const SizedBox(height: 10),
                    if (list == null && error == null)
                      const Center(child: CircularProgressIndicator()),
                    if (error != null) Panel(glow: Palette.amber, child: Text(error!)),
                    if (problem != null) Panel(glow: Palette.amber, child: Text(problem!)),
                    if (list != null && list.isEmpty)
                      Panel(
                          onTap: () => open(const AddFriendScreen()),
                          child: const Text('No friends yet. Tap + and swap invite codes.')),
                    for (var i = 0; i < sorted.length; i++) ...[
                      if (i == 0 && driving > 0) const SectionLabel('Driving now'),
                      if (i == driving && driving > 0) const SectionLabel('Everyone else'),
                      row(sorted[i]),
                    ],
                  ]),
            ),
          ),
        ]);
      }),
    );
  }
}

class FriendScreen extends StatefulWidget {
  const FriendScreen({super.key, required this.friend, this.profile, this.location});
  final Map<String, dynamic> friend;
  final Map? profile, location;
  @override
  State<FriendScreen> createState() => _FriendScreenState();
}

class _FriendScreenState extends State<FriendScreen> {
  late Map<String, dynamic> friend = widget.friend;

  Future<void> withdraw() async {
    try {
      await channel.invokeMethod('withdraw', {'publicKey': friend['publicKey']});
    } on PlatformException catch (_) {
      if (mounted) {
        say(context,
            'Could not clear everything from the server. Your location expires within 24 hours.');
      }
    }
  }

  Future<void> setHidden(bool hidden) async {
    final updated = <String, dynamic>{...friend, 'hidden': hidden};
    final list = await loadFriends();
    await saveFriends([
      for (final f in list) f['publicKey'] == friend['publicKey'] ? updated : f
    ]);
    if (mounted) setState(() => friend = updated);
    if (hidden) {
      await withdraw();
    } else {
      await syncProfiles();
    }
  }

  Future<void> remove() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(title: Text('Remove ${friend['name']}?'), actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
      ]),
    );
    if (yes != true) return;
    await withdraw();
    await channel.invokeMethod('forgetProfile', {'publicKey': friend['publicKey']});
    final list = await loadFriends();
    await saveFriends(list.where((f) => f['publicKey'] != friend['publicKey']).toList());
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final model = carName(profile?['carType'] as String?);
    final (status, colour) = friendStatus(widget.location, DateTime.now());
    final name = '${friend['name']}';
    return Scaffold(
      body: PageFrame(title: name, children: [
        Center(
            child: Avatar(
                photo: profile?['photo'] as Uint8List?,
                name: name,
                size: 132,
                ring: colour == Palette.green ? Palette.green : Palette.cyan)),
        const SizedBox(height: 8),
        Center(child: Text(status, style: TextStyle(color: colour, fontWeight: FontWeight.w700))),
        const SizedBox(height: 18),
        if (profile?['carType'] != null)
          Panel(
              child: Column(children: [
            CarArt(
                type: profile!['carType'] as String,
                colour: profile['carColour'] as int?,
                width: 240),
            const SizedBox(height: 8),
            Text(model.isEmpty ? carTypeLabel(profile['carType'] as String?) : model,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            if (model.isNotEmpty)
              Text(carTypeLabel(profile['carType'] as String?),
                  style: const TextStyle(color: Palette.muted)),
          ])),
        if (profile?['eco'] != null) _StyleLine(score: (profile!['eco'] as num).toInt()),
        if (profile?['drives'] != null)
          TileGrid(columns: 3, tiles: [
            StatTile(
                icon: Icons.directions_car_rounded,
                label: 'Drives',
                value: '${profile!['drives']}'),
            StatTile(
                icon: Icons.route_rounded,
                colour: Palette.green,
                label: Units.metric ? 'Km' : 'Miles',
                value: formatMiles((profile['metres'] as num).toDouble())),
            StatTile(
                icon: Icons.emoji_events_rounded,
                colour: Palette.amber,
                label: 'Longest',
                value: formatMiles((profile['longest'] as num).toDouble())),
          ])
        else
          const Panel(child: Text('Totals not shared.', style: TextStyle(color: Palette.muted))),
        Panel(
          padding: EdgeInsets.zero,
          child: Column(children: [
            ToggleRow(
                icon: Icons.location_on_rounded,
                title: 'Share with $name',
                subtitle: 'Location and profile',
                value: friend['hidden'] != true,
                onChanged: (v) => setHidden(!v)),
            MenuRow(
                icon: Icons.verified_user_rounded,
                colour: Palette.green,
                title: 'Safety code',
                subtitle: '${friend['safety']}'),
            MenuRow(
                icon: Icons.person_remove_rounded,
                colour: Palette.red,
                title: 'Remove friend',
                onTap: remove),
          ]),
        ),
      ]),
    );
  }
}

class AddFriendScreen extends StatefulWidget {
  const AddFriendScreen({super.key});
  @override
  State<AddFriendScreen> createState() => _AddFriendScreenState();
}

class _AddFriendScreenState extends State<AddFriendScreen> {
  final nameField = TextEditingController();
  Identity? me;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    nameField.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final identity = await loadIdentity();
      nameField.text = identity.name;
      if (mounted) setState(() => me = identity);
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load your keys: $e');
    }
  }

  Future<void> saveName() async {
    final name = nameField.text.trim();
    if (name.isEmpty) return;
    await putSecret('name', name);
    await load();
  }

  Future<void> add(String code) async {
    final identity = me!;
    final invite = Invite.decode(code);
    if (invite == null) return say(context, 'That is not a valid invite code.');
    final key = base64Encode(invite.publicKey);
    if (key == base64Encode(identity.publicKey)) return say(context, 'That is your own code.');
    final list = await loadFriends();
    if (!mounted) return;
    if (list.any((f) => f['publicKey'] == key)) return say(context, 'Already added.');
    try {
      await saveFriends([
        ...list,
        {
          'name': invite.name,
          'publicKey': key,
          'pairKey': base64Encode(await pairKey(identity.privateKey, invite.publicKey)),
          'safety': await safetyCode(identity.publicKey, invite.publicKey),
        }
      ]);
      syncProfiles();
      if (mounted) say(context, '${invite.name} added. Compare safety codes.');
    } catch (_) {
      if (mounted) say(context, 'Could not add that code.');
    }
  }

  Future<void> scan() async {
    final code = await channel.invokeMethod<String>('scan');
    if (code != null && mounted) await add(code);
  }

  Future<void> paste() async {
    final clip = await Clipboard.getData('text/plain');
    if (mounted) await add(clip?.text ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final identity = me;
    final code = identity != null && identity.name.isNotEmpty
        ? Invite(identity.name, identity.publicKey).encode()
        : null;
    return Scaffold(
      body: PageFrame(title: 'Add a friend', subtitle: 'You must add each other', children: [
        if (error != null) Panel(glow: Palette.amber, child: Text(error!)),
        if (identity == null && error == null)
          const Center(child: CircularProgressIndicator()),
        if (identity != null && code == null)
          Panel(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
                controller: nameField,
                maxLength: 30,
                decoration: const InputDecoration(labelText: 'Your name, as friends see it')),
            FilledButton(onPressed: saveName, child: const Text('Save name')),
          ])),
        if (code != null) ...[
          Panel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Center(
                child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                        color: Colors.white, borderRadius: BorderRadius.circular(22)),
                    child: QrImageView(data: code, size: 220)),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                  onPressed: scan,
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: const Text("Scan a friend's code")),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (context.mounted) say(context, 'Invite copied. Send it only to friends.');
                  },
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('Copy my invite')),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                  onPressed: paste,
                  icon: const Icon(Icons.content_paste_rounded),
                  label: const Text('Add from copied text')),
            ]),
          ),
        ],
      ]),
    );
  }
}

/// A line from economical to spirited, filled as far as the friend's driving style.
class _StyleLine extends StatelessWidget {
  const _StyleLine({required this.score});
  final int score; // 100 is very smooth.

  @override
  Widget build(BuildContext context) {
    final spirited = ((100 - score) / 100).clamp(0.04, 1.0);
    const colours = [Palette.green, Palette.cyan, Palette.amber, Palette.red];
    final label = score >= 80
        ? 'Economical'
        : score >= 60
            ? 'Steady'
            : score >= 40
                ? 'Lively'
                : 'Spirited';
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('Driving style', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          const Spacer(),
          Text(label, style: const TextStyle(color: Palette.muted, fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth;
            return SizedBox(
              height: 18,
              child: Stack(clipBehavior: Clip.none, children: [
                Container(
                    height: 8,
                    margin: const EdgeInsets.only(top: 5),
                    decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        gradient: LinearGradient(colors: [for (final c in colours) c.withAlpha(60)]))),
                ClipRect(
                  clipper: _Width(w * spirited),
                  child: Container(
                      height: 8,
                      width: w,
                      margin: const EdgeInsets.only(top: 5),
                      decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          gradient: const LinearGradient(colors: colours))),
                ),
                Positioned(
                    left: (w * spirited - 9).clamp(0.0, w - 18),
                    child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                            color: Palette.text,
                            shape: BoxShape.circle,
                            border: Border.all(color: Palette.background, width: 3)))),
              ]),
            );
          },
        ),
        const SizedBox(height: 8),
        const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('Economical', style: TextStyle(color: Palette.muted, fontSize: 12)),
          Text('Spirited', style: TextStyle(color: Palette.muted, fontSize: 12)),
        ]),
      ]),
    );
  }
}

class _Width extends CustomClipper<Rect> {
  _Width(this.width);
  final double width;
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, width, size.height);
  @override
  bool shouldReclip(_Width old) => old.width != width;
}
