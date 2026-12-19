import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'data.dart';
import 'friends.dart';
import 'messages.dart';
import 'theme.dart';

/// Opens a friend's own page (their drives, miles and more) from anywhere, for example from
/// a map. The page needs the friend as saved on this phone, so it is looked up by key.
Future<void> openFriendPage(BuildContext context, String publicKey,
    {Map? profile, Map? location}) async {
  final saved = await loadFriends();
  final matches = saved.where((f) => f['publicKey'] == publicKey);
  if (matches.isEmpty || !context.mounted) return;
  await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) =>
              FriendScreen(friend: matches.first, profile: profile, location: location)));
}

/// The small card shown when a friend is tapped on a map: who, how they are doing, a quick
/// message, and a way into their own page.
Future<void> showFriendCard(BuildContext context,
    {required Map<String, dynamic> friend, Map? profile, Map? location}) {
  final name = '${friend['name']}';
  final (status, colour) = friendStatus(location, DateTime.now());
  final lines = <String>[
    if (location?['destName'] != null) 'Going to ${location!['destName']}',
    if (location?['battery'] != null) 'Battery ${location!['battery']}%',
    if (location?['mph'] != null) '${location!['mph']} mph',
  ];
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: Palette.panel,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
            subtitle: Text([status, ...lines].join('\n'), style: TextStyle(color: colour)),
          ),
          ListTile(
              leading: const Icon(Icons.chat_bubble_rounded),
              title: const Text('Send a message'),
              subtitle: const Text('On my way, running late, stopping for fuel and more'),
              onTap: () {
                Navigator.pop(c);
                showMessagePicker(context, 'Message $name', (type) async {
                  try {
                    await channel.invokeMethod('poke', {'publicKey': friend['publicKey'], 'type': type});
                    if (context.mounted) say(context, 'Sent to $name');
                  } on PlatformException catch (e) {
                    if (context.mounted) say(context, e.message ?? 'Could not send');
                  }
                });
              }),
          ListTile(
              leading: const Icon(Icons.person_rounded),
              title: const Text('See their page'),
              subtitle: const Text('Drives, miles and more'),
              onTap: () {
                Navigator.pop(c);
                openFriendPage(context, '${friend['publicKey']}', profile: profile, location: location);
              }),
        ]),
      ),
    ),
  );
}
