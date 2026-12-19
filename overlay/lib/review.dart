import 'dart:convert';
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart' as ml;
import 'data.dart';
import 'drive_stats.dart';
import 'map_icons.dart';
import 'speed.dart';
import 'stats_screen.dart';
import 'units.dart';
import 'theme.dart';

const _style = 'https://tiles.openfreemap.org/styles/fiord';

String _hex(int colour) => '#${(colour & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

Map<String, dynamic> _dot(RoutePoint p, String colour) => {
      'type': 'Feature',
      'properties': {'colour': colour},
      'geometry': {
        'type': 'Point',
        'coordinates': [p.lon, p.lat]
      }
    };

/// Heading of the car at [i], looking a few points ahead so it does not jitter.
double _heading(List<RoutePoint> pts, int i) {
  final a = pts[max(0, i - 1)], b = pts[min(pts.length - 1, i + 3)];
  if (a.lat == b.lat && a.lon == b.lon) return 0;
  final dLon = (b.lon - a.lon) * pi / 180;
  final y = sin(dLon) * cos(b.lat * pi / 180);
  final x = cos(a.lat * pi / 180) * sin(b.lat * pi / 180) -
      sin(a.lat * pi / 180) * cos(b.lat * pi / 180) * cos(dLon);
  return (atan2(y, x) * 180 / pi + 360) % 360;
}

Map<String, dynamic> _car(List<RoutePoint> pts, int i) => {
      'type': 'Feature',
      'properties': {'bearing': _heading(pts, i)},
      'geometry': {
        'type': 'Point',
        'coordinates': [pts[i].lon, pts[i].lat]
      }
    };

Map<String, dynamic> _collection(List<Map<String, dynamic>> features) =>
    {'type': 'FeatureCollection', 'features': features};

/// A photo taken during the drive, placed on the route by when it was taken.
class DrivePhoto {
  DrivePhoto(this.uri, this.time, this.thumb, this.lat, this.lon, this.index, [this.mine = false]);
  final String uri;
  final bool mine; // picked by hand and saved with the drive
  final int time, index;
  final Uint8List thumb;
  final double lat, lon;
}

/// Where the car was at [time], between recorded points. Outside the drive, the nearest end.
(double, double, int) _placeAt(List<RoutePoint> pts, int time) {
  if (time <= pts.first.time) return (pts.first.lat, pts.first.lon, 0);
  if (time >= pts.last.time) return (pts.last.lat, pts.last.lon, pts.length - 1);
  var lo = 0, hi = pts.length - 1;
  while (hi - lo > 1) {
    final mid = (lo + hi) ~/ 2;
    if (pts[mid].time <= time) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final a = pts[lo], b = pts[hi];
  final span = b.time - a.time;
  final f = span <= 0 ? 0.0 : (time - a.time) / span;
  return (a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f, lo);
}

/// A finished drive: its route coloured by speed, with a replay.
class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key, required this.drive});
  final Drive drive;
  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  ml.MapLibreMapController? controller;
  List<RoutePoint>? route;
  bool styled = false, drawn = false;
  int position = 0, rate = 1;
  double playMs = 0; // Time into the drive, in real milliseconds.
  Timer? player;
  List<DrivePhoto>? photos; // null while loading
  bool photosDrawn = false, autoAvailable = false, autoOn = false, autoDenied = false, adding = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    player?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    List<RoutePoint> points = [];
    if (widget.drive.hasRoute) {
      final rows =
          await channel.invokeListMethod<List>('driveRoute', {'start': widget.drive.start}) ?? [];
      points = rows.map(RoutePoint.fromRow).toList();
    }
    if (!mounted) return;
    setState(() => route = points);
    await draw();
    await loadPhotos();
  }

  /// Photos added by hand always show. Photos found automatically are opt-in (off by default).
  Future<void> loadPhotos() async {
    final points = route;
    if (points == null || points.length < 2) {
      if (mounted) setState(() => photos = []);
      return;
    }
    try {
      final mine = await channel.invokeListMethod<Map>('journalPhotos', {'start': widget.drive.start}) ?? [];
      final available = await channel.invokeMethod<bool>('photoAutoAvailable') ?? false;
      final on = available &&
          await getSecret('autoPhotos') == '1' &&
          (await channel.invokeMethod<bool>('photoAccess') ?? false);
      final auto = on
          ? await channel.invokeListMethod<Map>('drivePhotos',
                  {'start': points.first.time, 'end': points.last.time}) ??
              []
          : <Map>[];
      final found = <DrivePhoto>[];
      final hidden = await hiddenPhotos();
      final handTimes = <int>[for (final r in mine) (r['time'] as num).toInt()];
      void add(Map r, bool byHand) {
        final time = (r['time'] as num).toInt();
        // The same picture added by hand and found automatically is shown once.
        if (!byHand && (hidden.contains(r['uri']) || handTimes.any((t) => (t - time).abs() < 1500))) return;
        final (lat, lon, at) = _placeAt(points, time);
        found.add(DrivePhoto(r['uri'] as String, time, r['thumb'] as Uint8List, lat, lon, at, byHand));
      }
      for (final r in mine) { add(r, true); }
      for (final r in auto) { add(r, false); }
      found.sort((a, b) => a.time.compareTo(b.time));
      if (!mounted) return;
      setState(() { autoAvailable = available; autoOn = on; photos = found; });
      await drawPhotos();
    } catch (e) {
      debugPrint('Photos: $e');
      if (mounted) setState(() => photos = []);
    }
  }

  /// Pictures found in the gallery that were hidden from drives, by address.
  Future<Set<String>> hiddenPhotos() async {
    try {
      return {...(jsonDecode(await getSecret('hiddenPhotos') ?? '[]') as List).cast<String>()};
    } catch (_) {
      return {};
    }
  }

  /// Takes a picture off this drive. One added by hand is deleted from the journal (the original
  /// in the gallery is never touched). One found automatically is just hidden from the drive.
  Future<void> removePhoto(DrivePhoto p) async {
    if (p.mine) {
      await channel.invokeMethod('removeJournalPhoto', {'uri': p.uri});
    } else {
      final hidden = await hiddenPhotos()
        ..add(p.uri);
      await putSecret('hiddenPhotos', jsonEncode(hidden.toList()));
    }
    await loadPhotos();
  }

  Future<void> askRemovePhoto(DrivePhoto p) async {
    final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Remove this photo?'),
              content: Text(p.mine
                  ? 'It is taken off this drive. The original in your gallery stays where it is.'
                  : 'It will no longer show on this drive. It stays in your gallery.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
              ],
            ));
    if (yes == true) await removePhoto(p);
  }

  /// Android's own picker: nothing to allow, and only the pictures chosen are shared with the app.
  Future<void> addPhotos() async {
    setState(() => adding = true);
    try {
      await channel.invokeMethod('pickJournalPhotos', {'start': widget.drive.start});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Could not open the photo picker.')));
      }
    }
    if (!mounted) return;
    setState(() => adding = false);
    await loadPhotos();
  }

  Future<void> setAuto(bool on) async {
    if (on) {
      final ok = await channel.invokeMethod<bool>('askPhotos') ?? false;
      if (!ok) {
        if (mounted) setState(() => autoDenied = true);
        return;
      }
    }
    await putSecret('autoPhotos', on ? '1' : '0');
    if (mounted) setState(() => autoDenied = false);
    await loadPhotos();
  }

  Future<void> drawPhotos() async {
    final map = controller, found = photos;
    if (map == null || !drawn || found == null || (found.isEmpty && !photosDrawn)) return;
    final data = _collection([
      for (final p in found)
        {
          'type': 'Feature',
          'properties': {},
          'geometry': {'type': 'Point', 'coordinates': [p.lon, p.lat]}
        }
    ]);
    try {
      if (photosDrawn) {
        await map.setGeoJsonSource('photos', data);
        return;
      }
      photosDrawn = true;
      await map.addGeoJsonSource('photos', data);
      await map.addCircleLayer(
          'photos',
          'photos-dot',
          const ml.CircleLayerProperties(
              circleColor: '#FFB020',
              circleRadius: 8,
              circleStrokeColor: '#FFFFFF',
              circleStrokeWidth: 3),
          enableInteraction: false);
    } catch (e) {
      debugPrint('Map: $e');
    }
  }

  void showPhoto(DrivePhoto p) {
    controller?.animateCamera(
        ml.CameraUpdate.newLatLngZoom(ml.LatLng(p.lat, p.lon), 16.5));
    seek(p.index);
    showDialog(
      context: context,
      builder: (c) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: Stack(children: [
          Positioned.fill(
            child: InteractiveViewer(
              child: FutureBuilder<Uint8List?>(
                future: channel.invokeMethod<Uint8List>('photoImage', {'uri': p.uri}),
                builder: (c, snap) => snap.data != null
                    ? Image.memory(snap.data!, fit: BoxFit.contain)
                    : Image.memory(p.thumb, fit: BoxFit.contain),
              ),
            ),
          ),
          SafeArea(
              child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: RoundIcon(Icons.close_rounded,
                      label: 'Close', onTap: () => Navigator.pop(c)))),
          SafeArea(
              child: Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: FilledButton.icon(
                          onPressed: () async {
                            if (c.mounted) Navigator.pop(c);
                            await askRemovePhoto(p);
                          },
                          icon: const Icon(Icons.delete_outline_rounded),
                          label: const Text('Remove'))))),
        ]),
      ),
    );
  }

  Widget photoSection() {
    final found = photos;
    if (found == null) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionLabel(found.isEmpty ? 'Photos from this drive' : 'Photos from this drive (${found.length})'),
      if (found.isEmpty)
        const Padding(
            padding: EdgeInsets.only(bottom: 4),
            child: Text(
                'Add pictures from this drive and they are pinned on the route where you took '
                'them. They stay on your phone. To have pictures from your gallery picked up for '
                'you, turn on "Find photos automatically" below.',
                style: TextStyle(color: Palette.muted)))
      else
        SizedBox(
          height: 110,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: found.length,
            separatorBuilder: (c, i) => const SizedBox(width: 8),
            itemBuilder: (c, i) => GestureDetector(
              onTap: () => showPhoto(found[i]),
              onLongPress: () => askRemovePhoto(found[i]),
              child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(found[i].thumb, height: 110, fit: BoxFit.cover)),
            ),
          ),
        ),
      TextButton.icon(
          onPressed: adding ? null : addPhotos,
          icon: const Icon(Icons.add_photo_alternate_rounded),
          label: const Text('Add photos')),
      if (found.isNotEmpty)
        const Padding(
            padding: EdgeInsets.only(bottom: 4),
            child: Text('Tap a photo to open it. Press and hold one to remove it.',
                style: TextStyle(color: Palette.muted, fontSize: 12))),
      if (autoAvailable)
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Find photos automatically'),
            subtitle: Text(
                autoDenied
                    ? 'Photo access was not allowed. You can still add photos by hand.'
                    : 'Off by default. Lets DriveMates look through your gallery for pictures '
                        'taken during the drive. Nothing leaves your phone.',
                style: const TextStyle(color: Palette.muted, fontSize: 13)),
            value: autoOn,
            onChanged: setAuto),
      const SizedBox(height: 8),
    ]);
  }

  /// Runs once both the map and the route are ready.
  Future<void> draw() async {
    final map = controller, points = route;
    if (map == null || !styled || drawn || points == null || points.length < 2) return;
    drawn = true;
    try {
      await map.addGeoJsonSource(
          'route',
          _collection([
            for (final s in segments(points))
              {
                'type': 'Feature',
                'properties': {'colour': _hex(speedBands[s.band].colour)},
                'geometry': {
                  'type': 'LineString',
                  'coordinates': [for (final p in s.points) [p.lon, p.lat]]
                }
              }
          ]));
      await map.addGeoJsonSource(
          'ends', _collection([_dot(points.first, '#34D65C'), _dot(points.last, '#FF2D55')]));
      final mine = await loadMyProfile();
      await map.addImage(
          'replay-car', await topCar(Color((mine['carColour'] as int?) ?? 0xFF3D8BFF)), false, 3);
      await map.addGeoJsonSource('replay', _collection([_car(points, position)]));
      await map.addLineLayer('route', 'route-edge',
          const ml.LineLayerProperties(
              lineColor: '#05070C', lineWidth: 11, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      await map.addLineLayer('route', 'route-line',
          const ml.LineLayerProperties(
              lineColor: ['get', 'colour'], lineWidth: 6, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      await map.addCircleLayer(
          'ends',
          'ends-dot',
          const ml.CircleLayerProperties(
              circleColor: ['get', 'colour'],
              circleRadius: 7,
              circleStrokeColor: '#05070C',
              circleStrokeWidth: 3),
          enableInteraction: false);
      await map.addSymbolLayer(
          'replay',
          'replay-car-layer',
          const ml.SymbolLayerProperties(
              iconImage: 'replay-car',
              iconSize: 0.55,
              iconRotate: ['get', 'bearing'],
              iconRotationAlignment: 'map',
              iconPitchAlignment: 'map',
              iconAllowOverlap: true,
              iconIgnorePlacement: true),
          enableInteraction: false);
      await frame(points);
      await drawPhotos();
    } catch (e) {
      debugPrint('Map: $e');
    }
  }

  Future<void> frame(List<RoutePoint> points) async {
    final lats = points.map((p) => p.lat), lons = points.map((p) => p.lon);
    await controller?.animateCamera(ml.CameraUpdate.newLatLngBounds(
        ml.LatLngBounds(
            southwest: ml.LatLng(lats.reduce(min) - 0.0005, lons.reduce(min) - 0.0005),
            northeast: ml.LatLng(lats.reduce(max) + 0.0005, lons.reduce(max) + 0.0005)),
        left: 40,
        top: 70,
        right: 40,
        bottom: 40));
  }

  /// Moves the car to [ms] into the drive, between recorded points.
  Future<void> seekTime(double ms, {bool follow = false}) async {
    final pts = route!;
    playMs = ms;
    final (lat, lon, idx) = _placeAt(pts, pts.first.time + ms.round());
    if (idx != position) setState(() => position = idx);
    if (!drawn) return;
    try {
      await controller?.setGeoJsonSource('replay', _collection([
        {
          'type': 'Feature',
          'properties': {'bearing': _heading(pts, idx)},
          'geometry': {
            'type': 'Point',
            'coordinates': [lon, lat]
          }
        }
      ]));
      if (follow) {
        await controller?.moveCamera(ml.CameraUpdate.newCameraPosition(ml.CameraPosition(
            target: ml.LatLng(lat, lon), zoom: 15.5, bearing: _heading(pts, idx))));
      }
    } catch (e) {
      debugPrint('Map: $e');
    }
  }

  Future<void> seek(int index, {bool follow = false}) async {
    playMs = (route![index].time - route!.first.time).toDouble();
    setState(() => position = index);
    if (!drawn) return;
    try {
      await controller?.setGeoJsonSource('replay', _collection([_car(route!, index)]));
      if (follow) {
        await controller?.moveCamera(ml.CameraUpdate.newCameraPosition(ml.CameraPosition(
            target: ml.LatLng(route![index].lat, route![index].lon),
            zoom: 15.5,
            bearing: _heading(route!, index))));
      }
    } catch (e) {
      debugPrint('Map: $e');
    }
  }

  void play() {
    if (player != null) {
      player!.cancel();
      setState(() => player = null);
      return;
    }
    final pts = route!;
    final total = (pts.last.time - pts.first.time).toDouble();
    if (playMs >= total) playMs = 0;
    // Real time: 1x takes as long as the drive did. Stretches where nothing was recorded are
    // crossed in a couple of seconds so the replay does not sit still.
    const tick = 100;
    setState(() {
      player = Timer.periodic(const Duration(milliseconds: tick), (timer) {
        var advance = tick.toDouble() * rate;
        final now = pts.first.time + playMs.round();
        final next = pts.indexWhere((p) => p.time > now);
        if (next > 0 && pts[next].time - pts[next - 1].time > 30000) {
          advance = max(advance, (pts[next].time - pts[next - 1].time) / 20);
        }
        final to = min(playMs + advance, total);
        seekTime(to, follow: true);
        if (to >= total) {
          timer.cancel();
          setState(() => player = null);
        }
      });
    });
  }

  Future<void> delete() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
          title: const Text('Delete this drive?'),
          content: const Text('It is removed from your history and totals.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
          ]),
    );
    if (yes != true) return;
    await channel.invokeMethod('deleteDrive', {'start': widget.drive.start});
    syncProfiles(); // Updates shared totals in the background.
    if (mounted) Navigator.pop(context);
  }

  Future<void> shareRecap() async {
    final d = widget.drive;
    final text = 'Drive on ${formatDate(d.date)}: ${distNumber(d.metres)} $distUnit in '
        '${formatDuration(d.durationMs)}'
        '${d.hasRoute ? ', averaging ${speedText(d.averageMph)}' : ''}. Sent from DriveMates.';
    try {
      await channel.invokeMethod('shareText', {'text': text});
    } catch (_) {
      if (mounted) say(context, 'Could not open sharing.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final drive = widget.drive, points = route;
    final hasMap = drive.hasRoute && points != null && points.length > 1;
    final overs = points == null ? <OverStretch>[] : overStretches(points);
    final current = hasMap ? points[position] : null;
    return Scaffold(
      body: Column(children: [
        if (drive.hasRoute)
          SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.44,
            child: Stack(children: [
              ml.MapLibreMap(
                styleString: _style,
                initialCameraPosition:
                    const ml.CameraPosition(target: ml.LatLng(52.5, -1.5), zoom: 5),
                compassEnabled: false,
                attributionEnabled: false,
                onMapCreated: (map) => controller = map,
                onStyleLoadedCallback: () {
                  styled = true;
                  draw();
                },
              ),
              Positioned(
                  left: 14,
                  top: MediaQuery.paddingOf(context).top + 10,
                  child: RoundIcon(Icons.arrow_back_ios_new_rounded,
                      label: 'Back', onTap: () => Navigator.pop(context))),
              if (current != null)
                Positioned(
                  right: 14,
                  top: MediaQuery.paddingOf(context).top + 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                        color: const Color(0xF0050608),
                        borderRadius: BorderRadius.circular(30),
                        border: Border.all(
                            color: Color(speedBands[bandOf(current.mph)].colour), width: 2)),
                    child: Text(speedText(current.mph),
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  ),
                ),
              const Positioned(
                  left: 8,
                  bottom: 4,
                  right: 8,
                  child: IgnorePointer(
                      child: Text('© OpenStreetMap · OpenMapTiles · OpenFreeMap',
                          style: TextStyle(
                              fontSize: 9,
                              color: Colors.white,
                              backgroundColor: Color(0xB3050608))))),
            ]),
          ),
        Expanded(
          child: SafeArea(
            top: !drive.hasRoute,
            child: ListView(padding: const EdgeInsets.fromLTRB(18, 16, 18, 24), children: [
              if (!drive.hasRoute)
                Align(
                    alignment: Alignment.centerLeft,
                    child: RoundIcon(Icons.arrow_back_ios_new_rounded,
                        label: 'Back', onTap: () => Navigator.pop(context))),
              Text(formatDate(drive.date),
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              if (hasMap)
                Row(children: [
                  RoundIcon(player == null ? Icons.play_arrow_rounded : Icons.pause_rounded,
                      label: player == null ? 'Play' : 'Pause',
                      colour: Palette.cyan,
                      onTap: play),
                  TextButton(
                      onPressed: () => setState(() {
                            const rates = [1, 2, 3, 4, 5, 10, 25, 100];
                            rate = rates[(rates.indexOf(rate) + 1) % rates.length];
                          }),
                      child: Text('${rate}x')),
                  Expanded(
                      child: Slider(
                          value: position.toDouble(),
                          max: (points.length - 1).toDouble(),
                          onChanged: (v) => seek(v.round()))),
                  Text(formatDuration(points[position].time - points.first.time),
                      style: const TextStyle(color: Palette.muted)),
                ]),
              if (hasMap) const SizedBox(height: 14),
              if (hasMap) photoSection(),
              TileGrid(tiles: [
                StatTile(
                    icon: Icons.route_rounded,
                    label: 'Distance ($distUnit)',
                    value: distNumber(drive.metres)),
                StatTile(
                    icon: Icons.schedule_rounded,
                    colour: Palette.amber,
                    label: 'Duration',
                    value: formatDuration(drive.durationMs)),
                if (drive.hasRoute)
                  StatTile(
                      icon: Icons.speed_rounded,
                      colour: Palette.green,
                      label: 'Average moving speed',
                      value: speedText(drive.averageMph)),
                if (drive.hasRoute)
                  StatTile(
                      icon: Icons.bolt_rounded,
                      colour: Palette.red,
                      label: 'Top speed',
                      value: speedText(drive.topMph)),
              ]),
              OutlinedButton.icon(
                  onPressed: shareRecap,
                  icon: const Icon(Icons.ios_share_rounded),
                  label: const Text('Share recap')),
              const Padding(
                  padding: EdgeInsets.fromLTRB(6, 6, 6, 12),
                  child: Text('Sends distance, time and average speed as text. '
                      'No route, top speed or places.',
                      style: TextStyle(color: Palette.muted, fontSize: 12))),
              if (drive.hasRoute) Panel(child: SpeedBar(bands: drive.bandsShown!)),
              if (points == null && drive.hasRoute)
                const Center(child: CircularProgressIndicator()),
              if (overs.isNotEmpty) SectionLabel('Where you went over $limitText'),
              for (final o in overs)
                Panel(
                  glow: Palette.red,
                  padding: EdgeInsets.zero,
                  child: MenuRow(
                      icon: Icons.warning_amber_rounded,
                      colour: Palette.red,
                      title: 'Up to ${speedText(o.peak)}',
                      subtitle: '${formatDuration(points![o.last].time - points.first.time)} into '
                          'the drive, for ${formatDuration(max(1000, o.milliseconds))}. Tap to see.',
                      onTap: () {
                        seek(o.first);
                        frame(points.sublist(max(0, o.first - 3), min(points.length, o.last + 4)));
                      }),
                ),
              if (drive.hasRoute && points != null && overs.isEmpty)
                Panel(
                    glow: Palette.green,
                    child: Text('No speeds over $limitText $speedUnit recorded on this drive.')),
              if (drive.hasRoute)
                Text(
                    "Colours show your GPS speed, not the road's limit. Check the signs: many "
                    'roads are lower than $limitText.',
                    style: TextStyle(color: Palette.muted, fontSize: 12)),
              const SizedBox(height: 8),
              TextButton(
                  onPressed: delete,
                  child: const Text('Delete drive', style: TextStyle(color: Palette.red))),
            ]),
          ),
        ),
      ]),
    );
  }
}
