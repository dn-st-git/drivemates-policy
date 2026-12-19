import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart' as ml;
import 'map_icons.dart';
import 'theme.dart';

const _ukCentre = ml.LatLng(54.4, -3.0);

/// A dark overview map for the top of the Friends tab: one picture pin per friend.
class FriendsMap extends StatefulWidget {
  const FriendsMap(
      {super.key,
      required this.friends,
      required this.profiles,
      required this.locations,
      this.onFriendTap,
      this.coveredAtBottom});
  final List<Map<String, dynamic>> friends;
  /// How much of the map's bottom edge is currently hidden by the friends sheet.
  final double Function()? coveredAtBottom;
  final Map<String, Map> profiles, locations;

  /// Called when a friend's picture on the map is tapped.
  final void Function(Map<String, dynamic> friend)? onFriendTap;
  @override
  State<FriendsMap> createState() => _FriendsMapState();
}

class _FriendsMapState extends State<FriendsMap> {
  ml.MapLibreMapController? map;
  bool ready = false, fitted = false;
  final images = <String>{};
  List<ml.Symbol> symbols = [];
  List<Map<String, dynamic>> owners = []; // Whose picture each symbol is, in the same order.

  @override
  void didUpdateWidget(FriendsMap old) {
    super.didUpdateWidget(old);
    draw();
  }

  Iterable<(Map<String, dynamic>, Map)> located() sync* {
    for (final f in widget.friends) {
      final l = widget.locations[f['publicKey']];
      if (l != null && l['lat'] is num && l['lon'] is num) yield (f, l);
    }
  }

  Future<void> draw() async {
    final m = map;
    if (m == null || !ready) return;
    try {
      await m.removeSymbols(symbols);
      final options = <ml.SymbolOptions>[];
      final who = <Map<String, dynamic>>[];
      for (final (f, l) in located()) {
        final driving = l['driving'] == true;
        final photo = widget.profiles[f['publicKey']]?['photo'] as Uint8List?;
        final name = 'fp:${f['publicKey']}:${photo?.length}:$driving';
        if (images.add(name)) {
          await m.addImage(name,
              await avatarPin(photo, '${f['name']}', driving ? Palette.green : Palette.violet), false, 3);
        }
        who.add(f);
        options.add(ml.SymbolOptions(
            geometry: ml.LatLng((l['lat'] as num).toDouble(), (l['lon'] as num).toDouble()),
            iconImage: name,
            iconSize: 0.75,
            iconAnchor: 'bottom'));
      }
      symbols = await m.addSymbols(options);
      owners = who;
      if (!fitted && options.isNotEmpty) {
        fitted = true;
        await fit();
      }
    } catch (_) {
      // The map is only decoration for the list below; ignore a failed redraw.
    }
  }

  Future<void> fit() async {
    final m = map;
    if (m == null) return;
    final points = [for (final (_, l) in located()) ml.LatLng((l['lat'] as num).toDouble(), (l['lon'] as num).toDouble())];
    if (points.isEmpty) {
      await m.animateCamera(ml.CameraUpdate.newLatLngZoom(_ukCentre, 4.6));
    } else if (points.length == 1) {
      await m.animateCamera(ml.CameraUpdate.newLatLngZoom(points.first, 9));
    } else {
      double lo(double Function(ml.LatLng) g) => points.map(g).reduce((a, b) => a < b ? a : b);
      double hi(double Function(ml.LatLng) g) => points.map(g).reduce((a, b) => a > b ? a : b);
      await m.animateCamera(ml.CameraUpdate.newLatLngBounds(
          ml.LatLngBounds(
              southwest: ml.LatLng(lo((p) => p.latitude), lo((p) => p.longitude)),
              northeast: ml.LatLng(hi((p) => p.latitude), hi((p) => p.longitude))),
          left: 50, right: 50, top: 60, bottom: 40 + (widget.coveredAtBottom?.call() ?? 0)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(fit: StackFit.expand, children: [
      ml.MapLibreMap(
        styleString: 'https://tiles.openfreemap.org/styles/fiord',
        initialCameraPosition: const ml.CameraPosition(target: _ukCentre, zoom: 4.6),
        compassEnabled: false,
        attributionEnabled: false,
        rotateGesturesEnabled: false,
        tiltGesturesEnabled: false,
        onMapCreated: (c) {
          map = c;
          c.onSymbolTapped.add((symbol) {
            final i = symbols.indexWhere((s) => s.id == symbol.id);
            if (i >= 0 && i < owners.length) widget.onFriendTap?.call(owners[i]);
          });
        },
        onStyleLoadedCallback: () {
          ready = true;
          images.clear();
          symbols = [];
          draw();
        },
      ),
      Positioned(
          right: 12,
          top: 12,
          child: Column(children: [
            RoundIcon(Icons.public_rounded, label: 'Show the UK', onTap: () {
              map?.animateCamera(ml.CameraUpdate.newLatLngZoom(_ukCentre, 4.6));
            }),
            const SizedBox(height: 8),
            RoundIcon(Icons.group_rounded, label: 'Show all friends', onTap: fit),
          ])),
      const Positioned(
          left: 8,
          bottom: 4,
          child: IgnorePointer(
              child: Text('© OpenStreetMap · OpenFreeMap',
                  style: TextStyle(color: Colors.white54, fontSize: 9)))),
    ]);
  }
}
