import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:maplibre_gl/maplibre_gl.dart' as ml;
import 'car_art.dart';
import 'convoy.dart';
import 'friend_card.dart';
import 'guidance.dart';
import 'data.dart' show loadFriendProfiles, loadFriends, loadMyProfile;
import 'disclosure.dart' show playBuild;
import 'map_icons.dart';
import 'golden.dart';
import 'music.dart';
import 'stops.dart';
import 'nav.dart';
import 'places.dart';
import 'session.dart';
import 'speed.dart' show bandOf, speedBands;
import 'traffic.dart';
import 'units.dart';
import 'spots.dart';
import 'messages.dart';
import 'theme.dart';

const _channel = MethodChannel('drivemates/drive');
const _dayStyle = 'https://tiles.openfreemap.org/styles/liberty';
const _nightStyle = 'https://tiles.openfreemap.org/styles/fiord';
const _empty = <String, dynamic>{'type': 'FeatureCollection', 'features': <dynamic>[]};
ml.LatLng _point(LatLng p) => ml.LatLng(p.latitude, p.longitude);

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});
  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with SingleTickerProviderStateMixin {
  ml.MapLibreMapController? controller;
  /// Whether the phone was held sideways when the map was last built. Turning the phone leaves the
  /// map's native view the wrong size (half the screen goes black and touches stop working), so
  /// the map is started afresh when this changes, at the camera the old one had.
  bool? landscape;
  ml.CameraPosition? savedCamera;
  final search = TextEditingController();
  late final AnimationController glide =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1000))
        ..addListener(frame);
  Timer? friendTimer, locationTimer;
  List<Map> friends = [];
  Map<String, Map> profiles = {};
  final pinned = <String>{};
  List<Place> results = [], fuel = [];
  Spot? spot;
  String? convoyId, convoyName;
  LatLng? convoyDest;
  Set<String> behind = {}, announced = {}, declined = {};
  List<Lag> lags = [];
  RoutePlan? detour;
  double detourAlong = 0;
  DateTime lastDetour = DateTime(2000);
  int friendTicks = 0;
  final announcer = Announcer();
  bool voiceOn = true, voiceWarned = false;
  List<SpotPhoto> spotImages = [];
  bool spotPhotosLoading = false;
  List<Spot> spotPool = [];

  /// Set when the spot on screen was chosen for the sunset; null for an ordinary surprise.
  GoldenInfo? golden;
  final offeredSpots = <String>{};
  final random = Random();
  LatLng? me, from, to;
  double heading = 0, along = 0, viewHeight = 700;

  /// True on short screens (small or old phones), where the cards are made more compact.
  bool get compactScreen => viewHeight < 620;
  int offCount = 0, lastFix = 0, ticks = 0;
  bool tracking = false, trackFailed = false;
  DateTime lastReroute = DateTime(2000), lastShared = DateTime(2000), lastDraw = DateTime(2000);
  String? error;
  bool follow = true, busy = false, reading = false;

  /// For smooth movement: when the last fix arrived, where it was, and how far apart fixes
  /// really come (the glide to each new position lasts about that long).
  // Smooth movement: the car is dead-reckoned from the last fix (using GPS speed and direction)
  // and eased towards that every frame, like a navigation app does, rather than jumping from fix
  // to fix. The camera is moved in the same frame as the car, so the two never drift apart.
  LatLng? fixAt;
  int fixStamp = 0;
  double vNorth = 0, vEast = 0; // Metres per second.
  double speedMs = 0, shownSpeed = 0;
  double shownHeading = 0;
  DateTime lastFrame = DateTime.now(), lastCamera = DateTime(2000), lastBearingRedraw = DateTime(2000);
  bool cameraBusy = false;
  final speedMph = ValueNotifier<int>(0);
  LatLng? lastFixPoint;
  int lastFixTime = 0;
  double fixGap = 1000;
  bool locating = false, drawingMe = false;

  // 3D cars: my own car, the bearing the map is turned to, and where friends were last seen.
  String? myCarType;
  int myCarColour = 0xFF3D8BFF;
  double cameraBearing = 0;
  final carLoading = <String>{}, carReady = <String>{};
  final lastSeen = <String, LatLng>{};
  final friendHeading = <String, double>{};

  /// What the follow camera last showed, so it is only moved when something changed.
  LatLng? shownAt;
  double shownBearing = 0;
  bool inset = false, moving = false;
  bool night = false, styleLoaded = false, settingHome = false, canLocate = false;

  @override
  void initState() {
    super.initState();
    // Keep a previewed route in view when returning to this tab.
    follow = Session.route == null || Session.active;
    loadStyle();
    refreshFriends();
    locateNow().then((_) => readLocation());
    friendTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (inConvoy || ++friendTicks % 2 == 0) refreshFriends();
    });
    locationTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      // Outside a journey, ask for a fresh position about once a second while following,
      // but never start another request while one is still running.
      // One steady request does this without making the phone's location icon flash. If that is
      // not possible, it falls back to asking once a second.
      final wantTrack = canLocate && follow && !Session.active;
      if (wantTrack != tracking) {
        tracking = wantTrack;
        _channel.invokeMethod<bool>(wantTrack ? 'trackStart' : 'trackStop').then((ok) {
          if (wantTrack && ok != true) trackFailed = true;
        }).catchError((_) {
          trackFailed = true;
        });
      }
      if (++ticks % 4 == 0 && wantTrack && trackFailed && !locating) {
        locating = true;
        locateNow().whenComplete(() => locating = false);
      }
      // Checked often so a new fix shows within a quarter of a second of arriving.
      readLocation();
    });
  }

  Future<void> loadStyle() async {
    final d = await _channel.invokeMapMethod<String, dynamic>('extras');
    final saved = d?['nightMap'] == true;
    voiceOn = d?['voiceOn'] != false;
    if (mounted && saved != night) {
      setState(() {
        night = saved;
        styleLoaded = false;
        controller = null;
      });
    }
  }

  Future<void> toggleNight() async {
    setState(() {
      night = !night;
      styleLoaded = false;
      controller = null;
    });
    await _channel.invokeMethod('setOption', {'name': 'nightMap', 'value': night});
  }

  Future<bool> locateNow() async {
    try {
      await _channel.invokeMethod('locate');
      canLocate = true;
    } on PlatformException catch (_) {
      canLocate = false;
    }
    return canLocate;
  }

  /// Map calls can fail while the map is being rebuilt, which is safe to ignore.
  Future<void> onMap(Future<dynamic> Function(ml.MapLibreMapController map) action) async {
    final map = controller;
    if (map == null || !styleLoaded || !mounted) return;
    try {
      await action(map);
    } catch (e) {
      debugPrint('Map: $e');
    }
  }

  Future<void> styleReady() async {
    final map = controller;
    if (map == null) return;
    try {
      final mine = await loadMyProfile();
      myCarType = mine['carType'] as String?;
      myCarColour = (mine['carColour'] as int?) ?? 0xFF3D8BFF;
      final images = {
        'car': await topCar(Color(myCarColour)),
        'friend': await badge(Icons.person, const Color(0xFF7457E8)),
        'driving': await badge(Icons.directions_car, const Color(0xFF0F9D58)),
        'destination': await badge(Icons.flag, const Color(0xFFE8710A)),
        'stop': await badge(Icons.outlined_flag, const Color(0xFF7457E8)),
        'via': await badge(Icons.add_location_alt_rounded, const Color(0xFFE0A100)),
        'fuel': await badge(Icons.local_gas_station, const Color(0xFFD93025)),
        // Shop, food and place labels are drawn by us in both day and night, so they match.
        ...{
          'poi-shop': await badge(Icons.shopping_cart, const Color(0xFF3D6FD8)),
          'poi-food': await badge(Icons.restaurant, const Color(0xFFE8710A)),
          'poi-cafe': await badge(Icons.local_cafe, const Color(0xFFA0622D)),
          'poi-bar': await badge(Icons.local_bar, const Color(0xFF8E4EC6)),
          'poi-fuel': await badge(Icons.local_gas_station, const Color(0xFFD93025)),
          'poi-parking': await badge(Icons.local_parking, const Color(0xFF5F6B7A)),
          'poi-lodging': await badge(Icons.hotel, const Color(0xFF0F8F8F)),
          'poi-health': await badge(Icons.local_hospital, const Color(0xFFD93070)),
          'poi-other': await badge(Icons.place, const Color(0xFF6B7A99)),
        },
      };
      for (final image in images.entries) {
        await map.addImage(image.key, image.value, false, 3);
      }
      // The night style draws buildings flat, so raise them like the day map does.
      if (night) {
        try {
          await map.addFillExtrusionLayer(
              'openmaptiles',
              'night-buildings',
              const ml.FillExtrusionLayerProperties(
                  fillExtrusionColor: '#55638C',
                  fillExtrusionHeight: ['get', 'render_height'],
                  fillExtrusionBase: ['get', 'render_min_height'],
                  fillExtrusionOpacity: 0.85),
              sourceLayer: 'building',
              belowLayerId: 'water_name', // Keeps street names on top.
              minzoom: 14,
              filter: ['!', ['has', 'hide_3d']],
              enableInteraction: false);
        } catch (e) {
          debugPrint('Buildings: $e');
        }
      }
      // Shops, food, fuel and so on with their names. The same layer and icons are used on
      // the day and night maps, so they look identical, and tapping one sets a destination.
      try {
        await map.addSymbolLayer(
            'openmaptiles',
            'poi-layer',
            ml.SymbolLayerProperties(
                iconImage: [
                  'match', ['get', 'class'],
                  ['shop', 'grocery', 'convenience', 'clothing_store', 'alcohol_shop',
                    'florist', 'butcher', 'bakery', 'department_store'], 'poi-shop',
                  ['restaurant', 'fast_food', 'ice_cream'], 'poi-food',
                  'cafe', 'poi-cafe',
                  ['bar', 'pub'], 'poi-bar',
                  'fuel', 'poi-fuel',
                  ['parking', 'bicycle_parking'], 'poi-parking',
                  'lodging', 'poi-lodging',
                  ['hospital', 'pharmacy', 'doctor', 'dentist'], 'poi-health',
                  'poi-other',
                ],
                iconAllowOverlap: false,
                textField: ['get', 'name'],
                textFont: ['Noto Sans Regular'],
                textSize: 11,
                textMaxWidth: 8,
                textAnchor: 'top',
                textOffset: [0, 0.9],
                textOptional: true,
                textColor: night ? '#E3E8F5' : '#2B3350',
                textHaloColor: night ? '#12182B' : '#FFFFFF',
                textHaloWidth: 1.5),
            sourceLayer: 'poi',
            minzoom: 14,
            filter: ['has', 'name'],
            enableInteraction: false);
        // Only now that ours is drawn, hide the style's own labels so they are not doubled.
        try {
          for (final id in await map.getLayerIds()) {
            if ('$id'.startsWith('poi') && id != 'poi-layer') {
              await map.setLayerVisibility('$id', false);
            }
          }
        } catch (e) {
          debugPrint('Hiding style labels: $e');
        }
      } catch (e) {
        debugPrint('Labels: $e');
      }
      await map.addGeoJsonSource('route', _empty);
      await map.addGeoJsonSource('detour', _empty);
      await map.addGeoJsonSource('places', _empty);
      await map.addGeoJsonSource('me', _empty);
      await map.addGeoJsonSource('friendcars', _empty);
      await map.addLineLayer('route', 'route-edge',
          const ml.LineLayerProperties(
              lineColor: '#0B3C91', lineWidth: 13, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      await map.addLineLayer('route', 'route-line',
          const ml.LineLayerProperties(
              lineColor: '#2E9BFF', lineWidth: 8, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      await map.addLineLayer('detour', 'detour-edge',
          const ml.LineLayerProperties(
              lineColor: '#8A5A00', lineWidth: 13, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      await map.addLineLayer('detour', 'detour-line',
          const ml.LineLayerProperties(
              lineColor: '#FFB020', lineWidth: 8, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      // Friends' 3D cars sit under the pins, which float above them.
      await map.addSymbolLayer(
          'friendcars',
          'friendcars-layer',
          const ml.SymbolLayerProperties(
              iconImage: ['get', 'icon'],
              iconSize: 0.78,
              iconRotationAlignment: 'viewport',
              iconPitchAlignment: 'viewport',
              iconAllowOverlap: true),
          enableInteraction: false);
      await map.addSymbolLayer(
          'places',
          'places-layer',
          const ml.SymbolLayerProperties(
              iconImage: ['get', 'icon'],
              iconOffset: [
                'case',
                ['==', ['get', 'car'], true],
                ['literal', [0, -44]],
                ['literal', [0, 0]]
              ],
              iconAllowOverlap: true,
              textField: ['get', 'label'],
              textFont: ['Noto Sans Bold'],
              textSize: 14,
              textAnchor: 'top',
              textOffset: [0, 1.7],
              textColor: '#101828',
              textHaloColor: '#FFFFFF',
              textHaloWidth: 2,
              textOptional: true));
      await map.addSymbolLayer(
          'me',
          'me-layer',
          const ml.SymbolLayerProperties(
              iconImage: 'car',
              iconRotate: ['get', 'bearing'],
              iconRotationAlignment: 'map',
              iconPitchAlignment: 'map',
              iconAllowOverlap: true),
          filter: ['!=', ['get', 'mode'], 'car'],
          enableInteraction: false);
      // My 3D car stands upright on the screen and is turned to match the map's rotation.
      await map.addSymbolLayer(
          'me',
          'me-car-layer',
          const ml.SymbolLayerProperties(
              iconImage: ['get', 'icon'],
              iconSize: 1.0,
              iconRotationAlignment: 'viewport',
              iconPitchAlignment: 'viewport',
              iconAllowOverlap: true),
          filter: ['==', ['get', 'mode'], 'car'],
          enableInteraction: false);
      if (!mounted || controller != map) return;
      styleLoaded = true;
      pinned.clear();
      carLoading.clear();
      carReady.clear();
      inset = false;
      shownAt = null;
      await drawRoute();
      await drawDetour();
      await drawPlaces();
      await drawMe();
      if (follow) {
        await snapToMe();
      } else if (Session.route != null) {
        await showAll(Session.route!.points);
      }
    } catch (e) {
      say('The map did not load fully. Tap the day or night button to retry.');
      debugPrint('Map style: $e');
    }
  }

  Map<String, dynamic> feature(String id, LatLng p, Map<String, dynamic> properties) => {
        'type': 'Feature',
        'id': id,
        'properties': {'key': id, ...properties},
        'geometry': {
          'type': 'Point',
          'coordinates': [p.longitude, p.latitude]
        },
      };

  Future<void> drawRoute() => onMap((map) {
        final route = Session.route;
        return map.setGeoJsonSource(
            'route',
            route == null
                ? _empty
                : {
                    'type': 'FeatureCollection',
                    'features': [
                      {
                        'type': 'Feature',
                        'properties': <String, dynamic>{},
                        'geometry': {
                          'type': 'LineString',
                          'coordinates': [
                            for (final p in route.points) [p.longitude, p.latitude]
                          ]
                        }
                      }
                    ]
                  });
      });

  /// Gives each friend a picture pin, redrawn only when their picture or state changes.
  Future<String> pinFor(ml.MapLibreMapController map, Map f) async {
    final photo = profiles[f['publicKey']]?['photo'] as Uint8List?;
    final driving = f['driving'] == true;
    final name = 'pin:${f['publicKey']}:${photo?.length}:$driving';
    if (pinned.add(name)) {
      try {
        await map.addImage(
            name,
            await avatarPin(photo, '${f['name']}', driving ? Palette.green : Palette.violet),
            false,
            3);
      } catch (e) {
        pinned.remove(name);
        return driving ? 'driving' : 'friend';
      }
    }
    return name;
  }

  Future<void> drawPlaces() => onMap((map) async {
        final destination = Session.destination;
        final pins = [for (final f in friends) await pinFor(map, f)];
        final cars = <Map<String, dynamic>>[];
        final withCar = <int>{};
        for (var i = 0; i < friends.length; i++) {
          final key = '${friends[i]['publicKey']}';
          final profile = profiles[friends[i]['publicKey']];
          // A friend who has not saved a car yet shows as the default 3D car.
          final type = profile == null ? null : validCarType(profile['carType']);
          final icon = carIcon(map, type,
              (profile?['carColour'] as num?)?.toInt() ?? carModels[type]?.defaultColour ?? carColours.first,
              false, friendHeading[key] ?? 0.0);
          if (icon == null) continue;
          withCar.add(i);
          cars.add(feature('car:$i', position(friends[i]), {'icon': icon}));
        }
        await map.setGeoJsonSource('friendcars', {'type': 'FeatureCollection', 'features': cars});
        return map.setGeoJsonSource('places', {
          'type': 'FeatureCollection',
          'features': [
            for (var i = 0; i < fuel.length; i++)
              feature('fuel:$i', fuel[i].point, {'icon': 'fuel', 'label': fuel[i].name}),
            if (spot != null)
              feature('spot', spot!.point, {'icon': 'destination', 'label': spot!.name}),
            if (destination != null)
              feature('destination', destination.point,
                  {'icon': 'destination', 'label': destination.name}),
            for (var i = 0; i < Session.stops.length; i++)
              feature('via:$i', Session.stops[i].point,
                  {'icon': 'via', 'label': 'Stop · ${Session.stops[i].name}'}),
            for (var i = 0; i < friends.length; i++) ...[
              if (friends[i]['destLat'] != null)
                feature(
                    'stop:$i',
                    LatLng(friends[i]['destLat'] as double, friends[i]['destLon'] as double),
                    {'icon': 'stop', 'label': "${friends[i]['name']}'s stop"}),
              feature('friend:$i', position(friends[i]), {
                'icon': pins[i],
                if (withCar.contains(i)) 'car': true,
                'label': friendEta(friends[i]) == null
                    ? '${friends[i]['name']}'
                    : '${friends[i]['name']} · ${friendEta(friends[i])}',
              }),
            ],
          ]
        });
      });

  Future<void> drawMe() => onMap((map) async {
        if (me == null) return;
        final icon = carIcon(map, myCarType, myCarColour, true, shownHeading);
        await map.setGeoJsonSource('me', {
          'type': 'FeatureCollection',
          'features': [
            feature(
                'me',
                me!,
                icon == null
                    ? {'mode': 'arrow', 'bearing': shownHeading}
                    : {'mode': 'car', 'icon': icon})
          ]
        });
      });

  Timer? peekTimer;
  bool peeking = false;

  /// Shows the bottom bar for five seconds, then tucks it away again, in case of a stray tap.
  void peekNav() {
    if (Session.route == null || Session.destination == null) return;
    peeking = true;
    navHidden.value = false;
    peekTimer?.cancel();
    peekTimer = Timer(const Duration(seconds: 5), () {
      peeking = false;
      if (mounted) syncNav();
    });
  }

  /// The bottom bar steps aside while a route is chosen or under way.
  void syncNav() {
    final want = Session.route != null && Session.destination != null && !peeking;
    if (navHidden.value != want) navHidden.value = want;
  }

  /// A round button that opens the list of friends, with a green dot while any is driving.
  Widget friendsButton() {
    final driving = friends.any((f) => f['driving'] == true);
    return Stack(clipBehavior: Clip.none, children: [
      roundButton(Icons.people_alt_rounded, 'Friends', showFriendsSheet),
      if (driving)
        Positioned(
            right: 2,
            top: 2,
            child: Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                    color: Palette.green,
                    shape: BoxShape.circle,
                    border: Border.all(color: Palette.background, width: 2)))),
    ]);
  }

  void showFriendsSheet() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      backgroundColor: Palette.panel,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
            const Text('Friends', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            for (final f in friends)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Avatar(
                    photo: profiles[f['publicKey']]?['photo'] as Uint8List?,
                    name: '${f['name']}',
                    size: 44,
                    ring: f['driving'] == true ? Palette.green : Palette.violet),
                title: Text('${f['name']}'),
                subtitle: Text([
                  f['driving'] == true ? 'Driving' : 'Not driving',
                  if (friendEta(f) != null) 'Expected at ${friendEta(f)}',
                ].join(' · ')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheet);
                  open(f);
                },
              ),
          ]),
        ),
      ),
    );
  }

  /// Tapping a shop, cafe, fuel station or other labelled place picks it as the destination,
  /// the same as choosing a fuel station from the list.
  Future<void> mapTapped(Point<double> point) async {
    final map = controller;
    if (map == null || !styleLoaded || busy) return;
    // While you are driving, only offer a stop; picking a new destination mid-journey is done from the search box.
    try {
      // Friend pins and our own markers take priority over the places beneath them.
      if ((await map.queryRenderedFeatures(point, ['places-layer', 'me-layer', 'me-car-layer'], null))
          .isNotEmpty) {
        return;
      }
      final hits = await map.queryRenderedFeatures(point, ['poi-layer'], null);
      if (hits.isEmpty) {
        peekNav(); // A tap on empty map brings the bottom bar back for a few seconds.
        return;
      }
      var f = hits.first;
      if (f is String) f = jsonDecode(f);
      final props = (f['properties'] as Map?) ?? {};
      final coords = ((f['geometry'] as Map?)?['coordinates'] as List?);
      final name = (props['name'] as String?)?.trim();
      if (name == null || name.isEmpty || coords == null || coords.length < 2) return;
      final kind = '${props['class'] ?? ''}'.replaceAll('_', ' ');
      final place = Place(
          name,
          kind.isEmpty ? '' : kind[0].toUpperCase() + kind.substring(1),
          LatLng((coords[1] as num).toDouble(), (coords[0] as num).toDouble()));
      // With a journey planned or under way, a tap offers a stop; otherwise it picks a destination.
      if (Session.destination != null && Session.route != null) {
        await offerStop(place);
      } else {
        await choose(place);
      }
    } catch (e) {
      debugPrint('Map tap: $e');
    }
  }

  /// A photo with its credit in small text underneath (never on top of the picture).
  Widget photoTile(SpotPhoto p, double width, double height) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: SizedBox(
          width: width,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Image.network(p.url,
                  height: height,
                  width: width,
                  fit: BoxFit.cover,
                  semanticLabel: p.title,
                  errorBuilder: (_, _, _) => SizedBox(width: width, height: height)),
            ),
            if (p.credit.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 3, left: 2),
                  child: Text(p.credit,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Palette.muted, fontSize: 10))),
          ]),
        ),
      );

  /// Pictures of the chosen destination, when Wikipedia or Wikimedia Commons have any.
  void showPhotos(Place place) {
    final photos = spotPhotos(place.point,
        lead: place.photo, title: place.name, radii: const [150, 500]);
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      backgroundColor: Palette.panel,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
         child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(place.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            FutureBuilder<List<SpotPhoto>>(
              future: photos,
              builder: (c, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Padding(
                      padding: EdgeInsets.all(28), child: Center(child: CircularProgressIndicator()));
                }
                final list = snap.data ?? [];
                if (list.isEmpty) {
                  return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text(
                          'No photos found for this place. They come from Wikipedia and '
                          'Wikimedia Commons, so shops and small places often have none.',
                          style: TextStyle(color: Palette.muted)));
                }
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    height: 212,
                    child: ListView(scrollDirection: Axis.horizontal, children: [
                      for (final p in list) photoTile(p, 280, 190),
                    ]),
                  ),
                  const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text('Photos from Wikipedia and Wikimedia Commons',
                          style: TextStyle(color: Palette.muted, fontSize: 11))),
                ]);
              },
            ),
          ]),
         ),
        ),
      ),
    );
  }

  /// The name of the map picture for a 3D car travelling in [carHeading], or null if the car
  /// is not 3D or its pictures are not ready yet (they are made in the background).
  String? carIcon(ml.MapLibreMapController map, String? type, int? colour, bool mine,
      double carHeading) {
    if (type == null || colour == null || !is3dCar(type)) return null;
    final key = '${mine ? 'me' : 'fr'}:$type:${colour.toRadixString(16)}';
    if (carReady.contains(key)) return 'car:$key:${headingFrame(carHeading, cameraBearing)}';
    if (carLoading.add(key)) makeCar(map, key, type, colour, mine);
    return null;
  }

  Future<void> makeCar(
      ml.MapLibreMapController map, String key, String type, int colour, bool mine) async {
    try {
      for (var k = 0; k < carFrames; k++) {
        final picture = await carMarker(type, Color(colour), k, glow: mine ? Palette.cyan : null);
        await map.addImage('car:$key:$k', picture, false, 3);
      }
      carReady.add(key);
      drawMe();
      drawPlaces();
    } catch (e) {
      // Stays unavailable until the map style is reloaded; the flat arrow or pin shows instead.
      debugPrint('Car pictures: $e');
    }
  }

  /// The map was turned by hand: aim the cars at the new rotation.
  void cameraIdle() {
    final bearing = controller?.cameraPosition?.bearing;
    if (bearing == null || !styleLoaded) return;
    if (((bearing - cameraBearing + 540) % 360 - 180).abs() < 6) return;
    cameraBearing = bearing;
    drawMe();
    drawPlaces();
  }

  void tapped(String id) {
    final parts = id.split(':');
    final index = parts.length > 1 ? int.tryParse(parts[1]) : null;
    if (index == null) return;
    if (parts[0] == 'fuel' && index < fuel.length) {
      choose(fuel[index]);
    } else if ((parts[0] == 'friend' || parts[0] == 'stop') && index < friends.length) {
      open(friends[index]);
    }
  }

  /// Close, tilted view with the car low on the screen so the road ahead is visible.
  ///
  /// Only one camera move runs at a time, and the screen padding is set once:
  /// changing it during a move cuts the move short and makes the view jump.
  Future<void> followCamera({int milliseconds = 700, bool force = false, LatLng? aim}) async {
    final target = aim ?? to ?? me;
    if (target == null) return;
    final last = shownAt;
    final turned = ((heading - shownBearing + 540) % 360 - 180).abs();
    if (inset && !force) {
      // Once set up, each new position simply replaces the move in progress. Waiting for the
      // last move to finish used to drop updates, so the view stopped and then jumped.
      if (last != null && metres(last, target) < 3 && turned < 4) return;
      shownAt = target;
      shownBearing = heading;
      unawaited(onMap((map) => map.easeCamera(
          ml.CameraUpdate.newCameraPosition(ml.CameraPosition(
              target: _point(target), zoom: 17.3, tilt: 60, bearing: heading)),
          duration: Duration(milliseconds: milliseconds),
          interpolation: ml.CameraAnimationInterpolation.linear)));
      return;
    }
    if (moving) return;
    moving = true;
    try {
      await onMap((map) async {
        if (!inset) {
          await map.updateContentInsets(EdgeInsets.only(top: viewHeight * 0.38));
          inset = true;
        }
        shownAt = target;
        shownBearing = heading;
        cameraBearing = heading;
        if (turned > 8) drawPlaces();
        await map.easeCamera(
            ml.CameraUpdate.newCameraPosition(ml.CameraPosition(
                target: _point(target), zoom: 17.3, tilt: 60, bearing: heading)),
            duration: Duration(milliseconds: milliseconds),
            interpolation: ml.CameraAnimationInterpolation.linear);
      }).timeout(const Duration(seconds: 3), onTimeout: () {});
    } finally {
      moving = false;
    }
  }

  /// Waits for any move in progress, then always applies the follow view.
  Future<void> snapToMe() async {
    for (var i = 0; i < 40 && moving; i++) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    await followCamera(force: true);
  }

  /// A flat, north-up view that fits every point.
  Future<void> showAll(List<LatLng> points) => onMap((map) async {
        if (points.isEmpty) return;
        var south = points.first.latitude, north = south;
        var west = points.first.longitude, east = west;
        for (final p in points) {
          south = min(south, p.latitude);
          north = max(north, p.latitude);
          west = min(west, p.longitude);
          east = max(east, p.longitude);
        }
        await map.updateContentInsets(EdgeInsets.zero);
        inset = false;
        shownAt = null;
        await map.moveCamera(ml.CameraUpdate.newCameraPosition(
            ml.CameraPosition(target: ml.LatLng((south + north) / 2, (west + east) / 2), zoom: 12)));
        await map.animateCamera(ml.CameraUpdate.newLatLngBounds(
            ml.LatLngBounds(
                southwest: ml.LatLng(south - 0.001, west - 0.001),
                northeast: ml.LatLng(north + 0.001, east + 0.001)),
            left: 50,
            top: 150,
            right: 50,
            bottom: 300));
      });

  Future<void> centre() async {
    setState(() {
      follow = true;
      fuel = [];
    });
    drawPlaces();
    // Move straight away, then again if a fresher position arrives.
    await snapToMe();
    if (!Session.active) {
      final found = await locateNow()
          .timeout(const Duration(seconds: 8), onTimeout: () => true);
      if (!found) say('Allow precise location, then tap again.');
      await readLocation();
    }
  }

  @override
  void dispose() {
    friendTimer?.cancel();
    peekTimer?.cancel();
    // Not straight away: the tree is locked while a screen is being removed.
    WidgetsBinding.instance.addPostFrameCallback((_) => navHidden.value = false);
    locationTimer?.cancel();
    if (tracking) _channel.invokeMethod('trackStop').catchError((_) {});
    speedMph.dispose();
    glide.dispose();
    search.dispose();
    controller = null;
    super.dispose();
  }

  void say(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
    }
  }

  Future<void> refreshFriends() async {
    List<Map>? found;
    String? problem;
    try {
      found = await _channel.invokeListMethod<Map>('friendLocations');
    } on PlatformException catch (e) {
      problem = e.message;
    }
    var saved = profiles;
    try {
      saved = await loadFriendProfiles();
    } on PlatformException catch (_) {
      // Keep the pictures already shown.
    }
    if (!mounted) return;
    setState(() {
      if (found != null) friends = found;
      profiles = saved;
      error = problem;
    });
    for (final f in friends) {
      final key = '${f['publicKey']}';
      final now = position(f);
      final before = lastSeen[key];
      if (before == null) {
        lastSeen[key] = now;
      } else if (metres(before, now) > 12) {
        friendHeading[key] = bearingBetween(before, now);
        lastSeen[key] = now;
      }
    }
    drawPlaces();
    convoyTick();
  }

  // ---- Convoy: everyone drives to one destination and sees who falls behind. ----

  bool get inConvoy => convoyId != null;

  bool fresh(Map f) =>
      DateTime.now().millisecondsSinceEpoch - (f['time'] as int) < 3 * 60 * 1000;

  List<Map> get convoyFriends =>
      [for (final f in friends) if (inConvoy && f['convoyId'] == convoyId && fresh(f)) f];

  ConvoyInvite? get invite {
    if (inConvoy) return null;
    for (final f in friends) {
      final i = ConvoyInvite.fromFriend(f);
      if (i != null && !declined.contains(i.id) && fresh(f)) return i;
    }
    return null;
  }

  Future<void> joinConvoy(String id, String name, LatLng dest, Iterable<String> others) async {
    await _channel.invokeMethod('convoyJoin', {
      'id': id,
      'name': name,
      'lat': dest.latitude,
      'lon': dest.longitude,
      'members': others.toList(),
    });
    if (!mounted) return;
    setState(() {
      convoyId = id;
      convoyName = name;
      convoyDest = dest;
      behind = {};
      announced = {};
      lags = [];
    });
  }

  /// From the route preview: pick who is coming, tell them, and set off.
  Future<void> driveAsConvoy() async {
    final place = Session.destination;
    if (place == null || busy) return;
    final all = (await loadFriends()).where((f) => f['hidden'] != true).toList();
    if (all.isEmpty) return say('Add friends first.');
    if (!mounted) return;
    final chosen = <String>{};
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: Text('Who is coming to ${place.name}?'),
          content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final f in all)
              CheckboxListTile(
                  value: chosen.contains(f['publicKey']),
                  title: Text('${f['name']}'),
                  onChanged: (v) => update(
                      () => v == true ? chosen.add('${f['publicKey']}') : chosen.remove('${f['publicKey']}'))),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Start convoy')),
          ],
        ),
      ),
    );
    if (go != true || chosen.isEmpty) return;
    try {
      await joinConvoy(newConvoyId(DateTime.now(), random.nextInt(1 << 20)), place.name,
          place.point, chosen);
      await start();
      say('Convoy started. They can join from their map.');
    } on PlatformException catch (e) {
      say(e.message ?? 'Could not start the convoy');
    }
  }

  Future<void> acceptInvite(ConvoyInvite i) async {
    try {
      await joinConvoy(i.id, i.name, i.destination, [...i.members, i.from]);
    } on PlatformException catch (e) {
      return say(e.message ?? 'Could not join the convoy');
    }
    await choose(Place(i.name, '', i.destination));
    if (Session.route == null) {
      await leaveConvoy();
      return say('Could not plan the route. You are not in the convoy.');
    }
    if (!Session.active) await start();
  }

  Future<void> leaveConvoy() async {
    try {
      await _channel.invokeMethod('convoyLeave');
    } on PlatformException catch (_) {
      // Expires by itself within six hours.
    }
    if (!mounted) return;
    setState(() {
      convoyId = convoyName = null;
      convoyDest = null;
      behind = {};
      announced = {};
      lags = [];
      detour = null;
    });
    drawDetour();
  }

  /// Runs after every friend refresh: who has fallen behind, and do I need to catch up.
  Future<void> convoyTick() async {
    final here = me, dest = convoyDest;
    if (!inConvoy || here == null || dest == null) return;
    final members = [
      ConvoyMember('me', 'You', here, me: true),
      for (final f in convoyFriends) ConvoyMember('${f['publicKey']}', '${f['name']}', position(f)),
    ];
    final found = findLags(members, dest, behind);
    for (final l in found) {
      if (!l.member.me && announced.add(l.member.key)) {
        say('${l.member.name} is ${distanceText(l.metres)} behind.');
        talk('${l.member.name} is ${spokenDistance(l.metres)} behind');
      }
    }
    final keys = {for (final l in found) l.member.key};
    announced.removeWhere((k) => !keys.contains(k));
    final mine = found.where((l) => l.member.me).firstOrNull;
    setState(() {
      lags = found;
      behind = keys;
    });
    if (mine != null && Session.active) {
      if (DateTime.now().difference(lastDetour) < const Duration(seconds: 12)) return;
      lastDetour = DateTime.now();
      try {
        final plan = await fetchRoute(here, mine.ahead.point);
        if (!mounted || !inConvoy) return;
        final first = detour == null;
        setState(() {
          detour = plan;
          detourAlong = 0;
        });
        if (first) {
          announcer.reset();
          talk('You are falling behind the convoy. Catching up.');
        }
        await drawDetour();
      } catch (_) {
        // Keep the last detour, or the normal route.
      }
    } else if (mine == null && detour != null) {
      setState(() => detour = null);
      await drawDetour();
      announcer.reset();
      say('Back with the convoy. Carrying on to the destination.');
      talk('Back with the convoy');
    }
  }

  Future<void> drawDetour() => onMap((map) {
        final plan = detour;
        return map.setGeoJsonSource(
            'detour',
            plan == null
                ? _empty
                : {
                    'type': 'FeatureCollection',
                    'features': [
                      {
                        'type': 'Feature',
                        'properties': <String, dynamic>{},
                        'geometry': {
                          'type': 'LineString',
                          'coordinates': [for (final p in plan.points) [p.longitude, p.latitude]]
                        }
                      }
                    ]
                  });
      });

  Widget convoyCard() {
    final cars = convoyFriends.length + 1;
    final catching = lags.where((l) => l.member.me).firstOrNull;
    return Panel(
      glow: lags.isEmpty ? Palette.green : Palette.amber,
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.group_work_rounded, color: Palette.green),
          const SizedBox(width: 10),
          Expanded(
              child: Text('Convoy to $convoyName · $cars ${cars == 1 ? 'car' : 'cars'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          IconButton(tooltip: 'Leave convoy', icon: const Icon(Icons.close), onPressed: leaveConvoy),
        ]),
        if (catching != null)
          Text('Catching up with ${catching.ahead.name}: the amber route leads to them, '
              'then on to the destination.',
              style: const TextStyle(color: Palette.amber, fontSize: 13))
        else if (lags.isEmpty)
          const Text('Everyone together', style: TextStyle(color: Palette.muted, fontSize: 13)),
        for (final l in lags.where((l) => !l.member.me))
          Text('${l.member.name} is ${distanceText(l.metres)} behind',
              style: const TextStyle(color: Palette.amber, fontSize: 13, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget inviteCard(ConvoyInvite i) {
    final who = friends.firstWhere((f) => f['publicKey'] == i.from, orElse: () => {'name': 'A friend'});
    return Panel(
      glow: Palette.green,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${who['name']} invited you on a convoy',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        Text('To ${i.name}', style: const TextStyle(color: Palette.muted)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
              child: FilledButton(
                  onPressed: busy ? null : () => acceptInvite(i), child: const Text('Join'))),
          const SizedBox(width: 10),
          OutlinedButton(
              onPressed: () => setState(() => declined.add(i.id)), child: const Text('No thanks')),
        ]),
      ]),
    );
  }


  /// A friend's picture, name and car, so you can tell who is who on the map.
  Widget friendChip(Map f) {
    final profile = profiles[f['publicKey']];
    final driving = f['driving'] == true;
    final eta = friendEta(f);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: Palette.panel,
        shape: StadiumBorder(
            side: BorderSide(color: driving ? Palette.green : Palette.line)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => open(f),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 5, 14, 5),
            child: Row(children: [
              Avatar(
                  photo: profile?['photo'] as Uint8List?,
                  name: '${f['name']}',
                  size: 40,
                  ring: driving ? Palette.green : Palette.violet),
              const SizedBox(width: 8),
              Text(eta == null ? '${f['name']}' : '${f['name']} · $eta',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              if (profile?['carType'] != null) const SizedBox(width: 8),
              if (profile?['carType'] != null)
                CarArt(
                    type: profile!['carType'] as String,
                    colour: profile['carColour'] as int?,
                    width: 52),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> readLocation() async {
    if (reading) return;
    reading = true;
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('myLocation');
      if (!mounted || m == null) return;
      final time = m['time'] as int;
      if (time == lastFix) return;
      lastFix = time;
      var point = LatLng(m['lat'] as double, m['lon'] as double);
      // GPS direction of travel, never the way the phone is facing.
      var direction = m['bearing'] as double;
      final route = Session.route;
      if (Session.active && route != null) {
        final progress = route.locate(point);
        along = progress.along;
        // A stop you have reached is done; later reroutes should not go back to it.
        Session.stops.removeWhere((s) => metres(point, s.point) < 100);
        final accurate = (m['accuracy'] as double) < 40;
        final catchUp = detour;
        if (catchUp != null) {
          // Catching up with the convoy: the arrow follows the amber route.
          final d = catchUp.locate(point);
          detourAlong = d.along;
          if (d.offRoute <= 40) {
            point = d.snapped;
            direction = catchUp.headingAt(detourAlong) ?? direction;
          }
          offCount = 0;
        } else if (progress.offRoute <= 40) {
          // On the route, the arrow follows the road itself.
          point = progress.snapped;
          direction = route.headingAt(along) ?? direction;
        }
        offCount = accurate && progress.offRoute > 60 ? offCount + 1 : 0;
        final line = catchUp ?? route;
        final (text, away) = line.next(catchUp != null ? detourAlong : along);
        final spoken = announcer.update(
            catchUp != null && text.startsWith('Arrive') ? 'Join the convoy' : text, away);
        if (spoken != null) talk(spoken);
        if (metres(point, Session.destination!.point) < 60) {
          await end();
          say('You have arrived.');
          talk('You have arrived.');
        } else if (offCount >= 3 &&
            DateTime.now().difference(lastReroute) > const Duration(seconds: 15)) {
          reroute(point);
        } else if (offCount == 0 &&
            DateTime.now().difference(lastShared) > const Duration(seconds: 15)) {
          shareEta(route);
        }
      }
      if (!mounted) return;
      setState(() => heading = direction);
      // Remember this fix and how fast and which way it is travelling; frame() does the moving.
      final previous = lastFixPoint;
      var speed = (m['speed'] as num?)?.toDouble() ?? -1;
      if (speed < 0 && previous != null && lastFixTime != 0 && time > lastFixTime) {
        speed = metres(previous, point) / ((time - lastFixTime) / 1000);
      }
      if (speed < 0.8 || speed > 90) speed = 0; // Standing still, or nonsense.
      lastFixTime = time;
      lastFixPoint = point;
      fixAt = point;
      fixStamp = DateTime.now().millisecondsSinceEpoch;
      speedMs = speed;
      final rad = direction * pi / 180;
      vNorth = speed * cos(rad);
      vEast = speed * sin(rad);
      to = point;
      if (me == null) {
        setState(() => me = point);
        shownHeading = direction;
      }
      if (!glide.isAnimating) glide.repeat();
      // The first time, and after the view was changed, put the follow camera in place.
      if (follow && !inset) followCamera(milliseconds: 700, aim: point);
    } finally {
      reading = false;
    }
  }

  /// Says a line out loud if voice guidance is on.
  void talk(String text) {
    if (!voiceOn) return;
    _channel.invokeMethod<bool>('voiceSpeak', {'text': speakable(text)}).then((spoken) {
      if (spoken == false && !voiceWarned) {
        voiceWarned = true;
        say(playBuild
            ? 'Voice is not working on this phone. Check its text-to-speech settings.'
            : 'Voice is not working on this phone. Open Settings, then Voice, then Test voice.');
      }
    }).catchError((_) {});
  }

  Future<void> toggleVoice() async {
    setState(() => voiceOn = !voiceOn);
    await _channel.invokeMethod('setOption', {'name': 'voiceOn', 'value': voiceOn});
    if (!voiceOn) await _channel.invokeMethod('voiceStop');
  }

  LatLng _offset(LatLng p, double north, double east) => LatLng(
      p.latitude + north / 111320.0,
      p.longitude + east / (111320.0 * max(0.2, cos(p.latitude * pi / 180))));

  /// Runs every screen frame: moves the car, turns it, moves the camera with it, updates the speed.
  void frame() {
    final fix = fixAt;
    if (fix == null || !mounted) return;
    final now = DateTime.now();
    final dt = (now.difference(lastFrame).inMicroseconds / 1e6).clamp(0.0, 0.25);
    lastFrame = now;
    final sinceFix = (now.millisecondsSinceEpoch - fixStamp) / 1000;
    // No fix for a few seconds: treat the car as stopped.
    final stale = sinceFix > 4;
    if (stale) speedMs = 0;
    // Where the car should be by now: the last fix, carried on for the time since it arrived
    // (at most two seconds, in case the signal drops).
    final ahead = stale ? 0.0 : sinceFix.clamp(0.0, 2.0);
    final target = _offset(fix, vNorth * ahead, vEast * ahead);
    var cur = me ?? target;
    var en = (target.latitude - cur.latitude) * 111320.0;
    var ee = (target.longitude - cur.longitude) * 111320.0 * max(0.2, cos(cur.latitude * pi / 180));
    if (sqrt(en * en + ee * ee) > 80) {
      cur = target; // Too far to glide, such as after a long gap.
    } else {
      if (speedMs > 1.5) {
        // A small correction backwards would make the car shuffle back and forth, so most of it is ignored.
        final rad = heading * pi / 180;
        final dn = cos(rad), de = sin(rad);
        final along = en * dn + ee * de;
        if (along < 0) {
          en -= dn * along * 0.85;
          ee -= de * along * 0.85;
        }
      }
      final k = 1 - exp(-dt / 0.28);
      cur = _offset(cur, en * k, ee * k);
    }
    me = cur;
    // Turn smoothly the short way round.
    final diff = ((heading - shownHeading + 540) % 360) - 180;
    shownHeading = (shownHeading + diff * (1 - exp(-dt / 0.3)) + 360) % 360;
    // Speed shown, eased so the number does not flicker.
    shownSpeed += (speedMs - shownSpeed) * (1 - exp(-dt / 0.45));
    final mph = shownSpeed < 0.4 ? 0 : (shownSpeed * 2.23694).round();
    if (mph != speedMph.value) speedMph.value = mph;

    if (now.difference(lastDraw) > const Duration(milliseconds: 33) && !drawingMe) {
      lastDraw = now;
      drawingMe = true; // Skip a frame rather than queue up behind a slow one.
      drawMe().whenComplete(() => drawingMe = false);
    }
    // The follow camera is moved in the same frame, with no easing, so the car stays put on screen.
    if (follow && inset && !moving && !cameraBusy && now.difference(lastCamera) > const Duration(milliseconds: 33)) {
      cameraBusy = true;
      lastCamera = now;
      shownAt = cur;
      shownBearing = shownHeading;
      onMap((map) => map.moveCamera(ml.CameraUpdate.newCameraPosition(
          ml.CameraPosition(target: _point(cur), zoom: 17.3, tilt: 60, bearing: shownHeading))))
          .whenComplete(() => cameraBusy = false);
      final turned = ((shownHeading - cameraBearing + 540) % 360 - 180).abs();
      if (turned > 8 && now.difference(lastBearingRedraw) > const Duration(seconds: 1)) {
        lastBearingRedraw = now;
        cameraBearing = shownHeading;
        drawPlaces();
      }
    }
  }

  /// Seconds from [from] along [route] to the end, or to [until], the way I chose to see ETAs.
  double secondsShown(RoutePlan route, double from, {double? until}) {
    if (EtaMode.withTraffic) {
      return route.secondsLeftWithTraffic(from, DateTime.now(), until: until);
    }
    return route.secondsLeft(from) - (until == null ? 0 : route.secondsLeft(until));
  }

  DateTime arrivalFree(RoutePlan route) =>
      DateTime.now().add(Duration(seconds: route.secondsLeft(along).round()));

  DateTime arrivalTraffic(RoutePlan route) => DateTime.now()
      .add(Duration(seconds: route.secondsLeftWithTraffic(along, DateTime.now()).round()));

  /// The arrival shown to me, as chosen in Settings.
  DateTime arrival(RoutePlan route) =>
      EtaMode.withTraffic ? arrivalTraffic(route) : arrivalFree(route);

  Future<void> shareEta(RoutePlan route) async {
    lastShared = DateTime.now();
    // Friends get both, so they can see the usual delay as well as the clear-road time.
    await _channel.invokeMethod('navUpdate', {
      'eta': arrivalTraffic(route).millisecondsSinceEpoch,
      'etaFree': arrivalFree(route).millisecondsSinceEpoch,
    });
  }

  Future<void> reroute(LatLng here) async {
    lastReroute = DateTime.now();
    talk('Recalculating');
    final destination = Session.destination;
    if (destination == null) return;
    try {
      final route =
          await fetchRoute(here, destination.point, via: [for (final s in Session.stops) s.point]);
      if (!Session.active || Session.destination != destination) return;
      Session.route = route;
      along = 0;
      offCount = 0;
      await drawRoute();
      await shareEta(route);
      announcer.reset();
      say('Route updated');
    } catch (_) {
      say('Could not update the route. Trying again shortly.');
    }
  }

  Future<void> runSearch() async {
    final query = search.text.trim();
    if (query.length < 3 || busy) return;
    FocusScope.of(context).unfocus();
    setState(() => busy = true);
    try {
      final found = await searchPlaces(query, me);
      if (found.isEmpty) say('Nothing found.');
      if (mounted) setState(() => results = found);
    } catch (_) {
      say('Search failed. Check your connection.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// A recent position if there is one, so searches do not wait for the GPS.
  Future<LatLng> whereAmI() async {
    var m = await _channel.invokeMapMethod<String, dynamic>('myLocation');
    final fresh = m != null &&
        DateTime.now().millisecondsSinceEpoch - (m['time'] as int) < 120000;
    if (!fresh) {
      try {
        await _channel.invokeMethod('locate').timeout(const Duration(seconds: 8));
      } on TimeoutException {
        // Fall back to the last known position.
      } on PlatformException catch (_) {
        if (m == null) rethrow;
      }
      m = await _channel.invokeMapMethod<String, dynamic>('myLocation');
    }
    if (m == null) {
      throw PlatformException(code: 'location', message: 'No GPS position yet. Try again.');
    }
    return LatLng(m['lat'] as double, m['lon'] as double);
  }

  Future<void> choose(Place place) async {
    if (busy) return;
    if (settingHome && !place.isHome) {
      await _channel.invokeMethod(
          'setHomeAt', {'lat': place.point.latitude, 'lon': place.point.longitude});
      if (!mounted) return;
      setState(() {
        settingHome = false;
        results = [];
        search.clear();
      });
      say('Home saved on this phone only.');
      place = Place('Home', '', place.point, isHome: true);
    }
    setState(() {
      busy = true;
      results = [];
      fuel = [];
    });
    try {
      final here = await whereAmI();
      final route = await fetchRoute(here, place.point);
      if (!mounted) return;
      Session.destination = place;
      Session.stops = [];
      Session.route = route;
      // Your home address stays private unless you switch sharing on.
      Session.shareDestination = !place.isHome;
      along = 0;
      setState(() => follow = false);
      await drawRoute();
      await showAll(route.points);
    } on PlatformException catch (e) {
      say(e.message ?? 'Location unavailable');
    } catch (_) {
      say('Could not find a route.');
    } finally {
      if (mounted) setState(() => busy = false);
      drawPlaces();
    }
  }

  Future<void> goHome() async {
    final home = await _channel.invokeMapMethod<String, dynamic>('getHome');
    if (!mounted) return;
    if (home == null) return homeOptions();
    await choose(Place('Home', '', LatLng(home['lat'] as double, home['lon'] as double),
        isHome: true));
  }

  void homeOptions() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      backgroundColor: Palette.panel,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Set your home'), subtitle: Text('Saved on this phone only')),
          ListTile(
              leading: const Icon(Icons.search),
              title: const Text('Search for my address'),
              onTap: () {
                Navigator.pop(c);
                setState(() => settingHome = true);
              }),
          ListTile(
              leading: const Icon(Icons.my_location),
              title: const Text('Use where I am now'),
              onTap: () async {
                Navigator.pop(c);
                if (await locateNow() && await _channel.invokeMethod<bool>('setHome') == true) {
                  say('Home saved on this phone only.');
                } else {
                  say('Could not get your location.');
                }
              }),
        ]),
      ),
    );
  }

  /// The places you and your friends have shared. Tap one to plan a route there.
  Future<void> showPlaces() async {
    if (busy) return;
    List<SharedPlace> list;
    try {
      list = await loadPlaces();
    } catch (e) {
      return say('Could not load shared places.');
    }
    if (!mounted) return;
    final picked = await showModalBottomSheet<SharedPlace>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: Palette.panel,
      builder: (c) => StatefulBuilder(builder: (c, setSheet) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.75),
            child: ListView(shrinkWrap: true, children: [
              const ListTile(
                  title: Text('Shared places'),
                  subtitle: Text('Places you and your friends have saved for each other')),
              ListTile(
                  leading: const Icon(Icons.add_location_alt_rounded, color: Palette.cyan),
                  title: const Text('Share where I am now'),
                  onTap: () async {
                    final name = await askPlaceName(c);
                    if (name == null) return;
                    try {
                      final here = await whereAmI();
                      await addPlace(name, here);
                      final fresh = await loadPlaces();
                      setSheet(() => list = fresh);
                      say('Shared with your friends.');
                    } on PlatformException catch (e) {
                      say(e.message ?? 'Could not get your location.');
                    } catch (e) {
                      say('$e');
                    }
                  }),
              if (list.isEmpty)
                const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('Nothing here yet. Share a good road, a car park or a meeting spot.',
                        style: TextStyle(color: Palette.muted))),
              for (final p in list)
                ListTile(
                  leading: Icon(p.mine ? Icons.place_rounded : Icons.people_alt_rounded,
                      color: p.mine ? Palette.cyan : Palette.violet),
                  title: Text(p.name),
                  subtitle: Text([
                    p.mine ? 'Shared by you' : 'Shared by ${p.owner}',
                    if (me != null) '${distanceText(metres(me!, p.point))} away',
                  ].join('  ·  ')),
                  trailing: p.mine
                      ? IconButton(
                          tooltip: 'Stop sharing ${p.name}',
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () async {
                            await removePlace(p.id);
                            final fresh = await loadPlaces();
                            setSheet(() => list = fresh);
                          })
                      : null,
                  onTap: () => Navigator.pop(c, p),
                ),
            ]),
          ),
        );
      }),
    );
    if (picked != null && mounted) await choose(Place(picked.name, '', picked.point));
  }

  /// Saves the place you have picked as a destination to the shared list.
  Future<void> shareDestination() async {
    final place = Session.destination;
    if (place == null || place.isHome) return;
    final name = await askPlaceName(context, initial: place.name);
    if (name == null) return;
    try {
      await addPlace(name, place.point);
      say('Shared with your friends.');
    } catch (e) {
      say('$e');
    }
  }

  Future<void> findFuel() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      results = [];
    });
    try {
      final here = await whereAmI();
      final found = await searchFuel(here);
      if (!mounted) return;
      if (found.isEmpty) return say('No fuel stations found nearby.');
      Session.route = null;
      Session.destination = null;
      setState(() {
        fuel = found;
        follow = false;
      });
      await drawRoute();
      await drawPlaces();
      await showAll([here, for (final p in found.take(6)) p.point]);
    } on PlatformException catch (e) {
      say(e.message ?? 'Location unavailable');
    } catch (_) {
      say('Fuel search is unavailable. Try again shortly.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Picks somewhere to meet halfway between you and one friend, or all of them.
  Future<void> meetInMiddle() async {
    if (busy) return;
    final live = [for (final f in friends) if (f['lat'] != null && f['lon'] != null) f];
    if (live.isEmpty) return say('No friend has a location on the map yet.');
    Map? who;
    if (live.length > 1) {
      final choice = await showDialog<int>(
        context: context,
        builder: (c) => SimpleDialog(title: const Text('Meet in the middle with'), children: [
          for (var i = 0; i < live.length; i++)
            SimpleDialogOption(
                onPressed: () => Navigator.pop(c, i), child: Text('${live[i]['name']}')),
          SimpleDialogOption(
              onPressed: () => Navigator.pop(c, -1), child: const Text('Everyone')),
        ]),
      );
      if (choice == null) return;
      who = choice >= 0 ? live[choice] : null;
    } else {
      who = live.first;
    }
    setState(() {
      busy = true;
      results = [];
      fuel = [];
      spot = null;
    });
    try {
      final here = await whereAmI();
      final others = who == null ? live : [who];
      final mid = midpoint([here, for (final f in others) position(f)]);
      final spread = [here, for (final f in others) position(f)]
          .map((p) => metres(mid, p))
          .reduce(max);
      final found = await findMeetPlaces(mid, spread: spread);
      if (!mounted) return;
      if (found.isEmpty) return say('Nothing found near the middle, even after widening the search. Try the map search.');
      Session.route = null;
      Session.destination = null;
      setState(() {
        results = found;
        follow = false;
      });
      await drawRoute();
      await drawPlaces();
      await showAll([here, for (final f in others) position(f), mid]);
      say('Places near the middle. Check the signs for parking time limits.');
    } on PlatformException catch (e) {
      say(e.message ?? 'Location unavailable');
    } catch (_) {
      say('Could not look for meeting places. Try again shortly.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> surprise({bool again = false}) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      results = [];
      fuel = [];
    });
    try {
      final here = await whereAmI();
      final miles = await loadSpotMiles();
      if (!again || spotPool.isEmpty || allOffered(spotPool, offeredSpots)) {
        spotPool = await findSpots(here, miles, random: random)
            .timeout(const Duration(seconds: 25));
        offeredSpots.clear();
      }
      final pick = pickSpot(spotPool, random, offeredSpots);
      if (!mounted) return;
      if (pick == null) {
        return say('No scenic spots within $miles miles. Try a bigger distance in Settings.');
      }
      Session.route = null;
      Session.destination = null;
      setState(() {
        spot = pick;
        golden = null;
        // The place's own picture shows straight away; nearby photos are added when they arrive.
        spotImages = pick.photo == null ? [] : [SpotPhoto(pick.photo!, pick.name)];
        spotPhotosLoading = true;
        follow = false;
      });
      await drawRoute();
      await drawPlaces();
      await showAll([here, pick.point]);
      final photos = await spotPhotos(pick.point, lead: pick.photo, title: pick.name);
      if (mounted && spot == pick) {
        setState(() {
          spotImages = photos;
          spotPhotosLoading = false;
        });
      }
    } on PlatformException catch (e) {
      say(e.message ?? 'Location unavailable');
    } catch (e) {
      final why = e is TimeoutException ? 'took too long' : '$e'.split('\n').first;
      say('Could not look for spots ($why). Check your connection and try again.');
    } finally {
      if (mounted && spotPhotosLoading) setState(() => spotPhotosLoading = false);
      if (mounted) setState(() => busy = false);
    }
  }

  /// Finds a spot with a view that you can reach about half an hour before sunset, and says when
  /// to leave. If today's sunset is too close or past, plans for tomorrow's.
  Future<void> goldenHour({bool again = false}) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      results = [];
      fuel = [];
    });
    try {
      final here = await whereAmI();
      final now = DateTime.now();
      final window = goldenWindow(here, now);
      if (window == null) return say('There is no sunset to plan for at this location.');
      final available = window.arriveBy.difference(now).inMinutes;
      final setting = await loadSpotMiles();
      // About 0.45 miles per minute on ordinary roads, and never more than 90 minutes' drive.
      final reach = max(3, min(setting, (min(available, 90) * 0.45).round()));
      if (!(again && golden != null) || spotPool.isEmpty || allOffered(spotPool, offeredSpots)) {
        spotPool = await findSpots(here, reach, random: random)
            .timeout(const Duration(seconds: 25));
        offeredSpots.clear();
      }
      Spot? pick;
      DateTime? leaveBy;
      var minutes = 0;
      var routingFailed = 0, tried = 0;
      for (; tried < 6 && pick == null; tried++) {
        final candidate = pickSpot(spotPool, random, offeredSpots, prefer: goodForSunset);
        if (candidate == null) break;
        try {
          final route = await fetchRoute(here, candidate.point);
          final leave = window.arriveBy.subtract(Duration(seconds: route.duration.round()));
          if (route.duration <= 90 * 60 && !leave.isBefore(now.add(const Duration(minutes: 2)))) {
            pick = candidate;
            leaveBy = leave;
            minutes = (route.duration / 60).ceil();
          }
        } catch (_) {
          routingFailed++;
        }
      }
      if (!mounted) return;
      if (pick == null || leaveBy == null) {
        return say(routingFailed > 0 && routingFailed == tried
            ? 'Could not work out drive times. Check your connection and try again.'
            : 'No scenic spot you can reach before ${window.tomorrow ? "tomorrow's" : "today's"} '
                'sunset (${clock(window.sunset)}). Try again later, or raise the distance in Settings.');
      }
      final chosen = pick;
      final info = GoldenInfo(window, leaveBy, minutes);
      Session.route = null;
      Session.destination = null;
      setState(() {
        spot = chosen;
        golden = info;
        spotImages = chosen.photo == null ? [] : [SpotPhoto(chosen.photo!, chosen.name)];
        spotPhotosLoading = true;
        follow = false;
      });
      await drawRoute();
      await drawPlaces();
      await showAll([here, chosen.point]);
      skyAt(chosen.point, window.sunset).then((sky) {
        if (mounted && golden == info) {
          setState(() {
            info.sky = sky;
            info.skyChecked = true;
          });
        }
      });
      final photos = await spotPhotos(chosen.point, lead: chosen.photo, title: chosen.name);
      if (mounted && spot == chosen) {
        setState(() {
          spotImages = photos;
          spotPhotosLoading = false;
        });
      }
    } on PlatformException catch (e) {
      say(e.message ?? 'Location unavailable');
    } catch (e) {
      final why = e is TimeoutException ? 'took too long' : '$e'.split('\n').first;
      say('Could not plan a sunset drive ($why). Check your connection and try again.');
    } finally {
      if (mounted && spotPhotosLoading) setState(() => spotPhotosLoading = false);
      if (mounted) setState(() => busy = false);
    }
  }

  void closeSpot() {
    setState(() {
      spot = null;
      golden = null;
      spotImages = [];
    });
    drawPlaces();
  }

  Widget goldenSection(GoldenInfo g) {
    final sky = g.sky;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: const Color(0x22FFB020),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0x66FFB020))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.wb_twilight_rounded, color: Palette.amber, size: 20),
          const SizedBox(width: 8),
          Expanded(
              child: Text(
                  'Sunset ${clock(g.window.sunset)}${g.window.tomorrow ? ' tomorrow' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w800))),
        ]),
        const SizedBox(height: 4),
        Text(
            'Leave by ${clock(g.leaveBy)} · ${g.driveMinutes} min drive · '
            'arrive ${clock(g.window.arriveBy)}',
            style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 4),
        if (sky != null) ...[
          Text(sky.summary, style: TextStyle(fontSize: 13, color: sky.poor ? Palette.amber : Palette.text)),
          Text(sky.hint, style: const TextStyle(color: Palette.muted, fontSize: 12)),
        ] else
          Text(g.skyChecked ? 'Forecast unavailable right now.' : 'Checking the sky…',
              style: const TextStyle(color: Palette.muted, fontSize: 12)),
      ]),
    );
  }

  Widget spotCard() {
    final s = spot!;
    return Panel(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          const Icon(Icons.casino_rounded, color: Palette.violet),
          const SizedBox(width: 10),
          Expanded(
              child: Text(s.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          IconButton(tooltip: 'Close', icon: const Icon(Icons.close), onPressed: closeSpot),
        ]),
        Text(
            [
              if (s.blurb != null) s.blurb! else s.kind,
              if (me != null) '${distanceText(metres(me!, s.point))} away',
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Palette.muted)),
        if (golden != null) goldenSection(golden!),
        if (spotImages.isEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                  spotPhotosLoading
                      ? 'Looking for photos…'
                      : 'No photos found for this one. Tap Another to try a different spot.',
                  style: const TextStyle(color: Palette.muted, fontSize: 12))),
        if (spotImages.isNotEmpty) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 128,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final p in spotImages) photoTile(p, 160, 110),
            ]),
          ),
          const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('Photos from Wikipedia and Wikimedia Commons',
                  style: TextStyle(color: Palette.muted, fontSize: 11))),
        ],
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
              child: FilledButton.icon(
                  onPressed: busy
                      ? null
                      : () {
                          final p = Place(s.name, s.kind, s.point, photo: s.photo);
                          closeSpot();
                          choose(p);
                        },
                  icon: const Icon(Icons.navigation_rounded),
                  label: const Text("Let's go"))),
          const SizedBox(width: 10),
          OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => golden != null ? goldenHour(again: true) : surprise(again: true),
              icon: const Icon(Icons.shuffle_rounded),
              label: const Text('Another')),
        ]),
      ]),
    );
  }

  Future<void> start() async {
    final route = Session.route!, place = Session.destination!;
    try {
      await _channel.invokeMethod('navStart', {
        'name': place.name,
        'lat': place.point.latitude,
        'lon': place.point.longitude,
        'eta': arrivalTraffic(route).millisecondsSinceEpoch,
        'etaFree': arrivalFree(route).millisecondsSinceEpoch,
        'seconds': route.duration.round(),
        'share': Session.shareDestination,
      });
      await _channel.invokeMethod('keepAwake', {'on': true});
      setState(() {
        Session.active = true;
        follow = true;
        lastFix = 0;
      });
      announcer.reset();
      talk('Starting navigation');
      await readLocation();
      await snapToMe();
    } on PlatformException catch (e) {
      say(e.message ?? 'Could not start');
    }
  }

  /// Reroutes through [stop], keeping stops already added, in the order you will reach them.
  /// Returns true when the new route is in place.
  Future<bool> addStop(Place stop) async {
    final route = Session.route, destination = Session.destination;
    if (route == null || destination == null || busy) return false;
    setState(() => busy = true);
    try {
      final here = Session.active ? (me ?? await whereAmI()) : await whereAmI();
      final stops = [...Session.stops, stop]
        ..sort((a, b) => route.project(a.point).along.compareTo(route.project(b.point).along));
      final updated =
          await fetchRoute(here, destination.point, via: [for (final s in stops) s.point]);
      if (!mounted || Session.destination != destination) return false;
      final extra = ((secondsShown(updated, 0) - secondsShown(route, along)) / 60).round();
      Session.stops = stops;
      Session.route = updated;
      along = 0;
      offCount = 0;
      await drawRoute();
      if (Session.active) {
        await shareEta(updated);
      } else {
        await showAll(updated.points);
      }
      say(extra > 0 ? 'Stop added · about $extra min longer' : 'Stop added');
      return true;
    } on PlatformException catch (e) {
      say(e.message ?? 'Location unavailable');
      return false;
    } catch (_) {
      say('Could not add that stop.');
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
      drawPlaces();
    }
  }

  /// Tapped a place on the map during a journey: works out the new times, then asks.
  Future<void> offerStop(Place stop) async {
    final route = Session.route, destination = Session.destination;
    if (route == null || destination == null || busy) return;
    setState(() => busy = true);
    List<Place>? stops;
    RoutePlan? updated;
    try {
      final here = Session.active ? (me ?? await whereAmI()) : await whereAmI();
      stops = [...Session.stops, stop]
        ..sort((a, b) => route.project(a.point).along.compareTo(route.project(b.point).along));
      updated = await fetchRoute(here, destination.point, via: [for (final s in stops) s.point]);
    } on PlatformException catch (e) {
      say(e.message ?? 'Location unavailable');
    } catch (_) {
      say('Could not work out a route through ${stop.name}.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (!mounted || stops == null || updated == null) return;
    final plan = updated, list = stops;
    final toStop = secondsShown(plan, 0, until: plan.project(stop.point).along);
    final total = secondsShown(plan, 0);
    final now = DateTime.now();
    final stopArrival = now.add(Duration(seconds: toStop.round()));
    final finalArrival = now.add(Duration(seconds: total.round()));
    final before = secondsShown(route, along);
    final extra = ((total - before) / 60).round();
    String mins(num seconds) {
      final m = (seconds / 60).round();
      return m < 60 ? '$m min' : '${m ~/ 60} h ${m % 60} min';
    }

    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: Palette.panel,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Add ${stop.name} as a stop?',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          if (stop.address.isNotEmpty)
            Text(stop.address, style: const TextStyle(color: Palette.muted)),
          const SizedBox(height: 14),
          Panel(
              child: Column(children: [
            Row(children: [
              const Icon(Icons.add_location_alt_rounded, color: Palette.amber),
              const SizedBox(width: 10),
              Expanded(child: Text('Arrive at ${stop.name}')),
              Text('${mins(toStop)}  ·  ${clock(stopArrival)}',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ]),
            const Divider(height: 22),
            Row(children: [
              const Icon(Icons.flag_rounded, color: Palette.cyan),
              const SizedBox(width: 10),
              Expanded(child: Text('Arrive at ${destination.name}')),
              Text('${mins(total)}  ·  ${clock(finalArrival)}',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            ]),
          ])),
          const SizedBox(height: 8),
          Text(
              extra > 0
                  ? 'This adds about $extra min to your journey.'
                  : 'This does not add any time to your journey.',
              style: const TextStyle(color: Palette.muted)),
          if (list.length > 1)
            Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Stops in order: ${list.map((s) => s.name).join(' → ')}',
                    style: const TextStyle(color: Palette.muted, fontSize: 12))),
          const SizedBox(height: 14),
          SizedBox(
              width: double.infinity,
              child: FilledButton(
                  onPressed: () => Navigator.pop(sheet, 'add'), child: const Text('Add stop'))),
          if (!Session.active)
            TextButton(
                onPressed: () => Navigator.pop(sheet, 'go'),
                child: Text('Go to ${stop.name} instead')),
          TextButton(
              onPressed: () => Navigator.pop(sheet, 'no'),
              child: const Text('Cancel', style: TextStyle(color: Palette.muted))),
        ]),
      ),
    );
    if (!mounted) return;
    if (choice == 'go') {
      await choose(stop);
    } else if (choice == 'add' && Session.destination == destination) {
      Session.stops = list;
      Session.route = plan;
      along = 0;
      offCount = 0;
      await drawRoute();
      if (Session.active) {
        await shareEta(plan);
      } else {
        await showAll(plan.points);
      }
      say('Stop added');
      drawPlaces();
      setState(() {});
    }
  }

  /// Takes one stop off the journey and plans again through the rest.
  Future<void> removeStop(int index) async {
    final destination = Session.destination;
    if (destination == null || index >= Session.stops.length || busy) return;
    final rest = [...Session.stops]..removeAt(index);
    setState(() => busy = true);
    try {
      final here = Session.active ? (me ?? await whereAmI()) : await whereAmI();
      final updated = await fetchRoute(here, destination.point, via: [for (final s in rest) s.point]);
      if (!mounted || Session.destination != destination) return;
      Session.stops = rest;
      Session.route = updated;
      along = 0;
      offCount = 0;
      await drawRoute();
      if (Session.active) {
        await shareEta(updated);
      } else {
        await showAll(updated.points);
      }
    } catch (_) {
      say('Could not remove that stop.');
    } finally {
      if (mounted) setState(() => busy = false);
      drawPlaces();
    }
  }

  /// The list of stops, with a button to take each one off. Kept in a sheet so the journey card
  /// stays the same size however many stops are added.
  Future<void> manageStops() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: Palette.panel,
      builder: (sheet) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text('Your stops', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
              if (Session.stops.isEmpty)
                const Padding(padding: EdgeInsets.fromLTRB(20, 0, 20, 16), child: Text('No stops.')),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (var i = 0; i < Session.stops.length; i++)
                    ListTile(
                        leading: CircleAvatar(
                            radius: 14,
                            backgroundColor: Palette.amber,
                            child: Text('${i + 1}',
                                style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w800))),
                        title: Text(Session.stops[i].name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: IconButton(
                            tooltip: 'Remove this stop',
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () async {
                              await removeStop(i);
                              setSheet(() {});
                              if (Session.stops.isEmpty && sheet.mounted) Navigator.pop(sheet);
                            })),
                ]),
              ),
              if (Session.stops.length > 1)
                Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    child: TextButton(
                        onPressed: () async {
                          await clearStops();
                          if (sheet.mounted) Navigator.pop(sheet);
                        },
                        child: const Text('Clear all stops'))),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> clearStops() async {
    final destination = Session.destination;
    if (destination == null || Session.stops.isEmpty || busy) return;
    setState(() => busy = true);
    try {
      final here = Session.active ? (me ?? await whereAmI()) : await whereAmI();
      final updated = await fetchRoute(here, destination.point);
      if (!mounted || Session.destination != destination) return;
      Session.stops = [];
      Session.route = updated;
      along = 0;
      offCount = 0;
      await drawRoute();
      if (Session.active) {
        await shareEta(updated);
      } else {
        await showAll(updated.points);
      }
    } catch (_) {
      say('Could not remove the stops.');
    } finally {
      if (mounted) setState(() => busy = false);
      drawPlaces();
    }
  }

  Future<void> end() async {
    if (inConvoy) await leaveConvoy();
    announcer.reset();
    _channel.invokeMethod('voiceStop').catchError((_) {});
    await Session.stop();
    if (!mounted) return;
    setState(() {
      along = 0;
      follow = true;
    });
    await drawRoute();
    await drawPlaces();
    await snapToMe();
  }

  String age(int time) {
    final minutes = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(time)).inMinutes;
    if (minutes < 1) return 'just now';
    return minutes < 60 ? '$minutes min ago' : '${minutes ~/ 60} h ago';
  }

  LatLng position(Map f) => LatLng(f['lat'] as double, f['lon'] as double);
  String? friendEta(Map f) {
    // Their estimate with traffic or without, the way I chose to see it.
    final v = (!EtaMode.withTraffic && f['etaFree'] != null) ? f['etaFree'] : f['eta'];
    return v == null ? null : clock(DateTime.fromMillisecondsSinceEpoch(v as int));
  }

  String details(Map f) {
    final parts = <String>[
      if (f['destName'] != null) 'Going to ${f['destName']}',
      if (f['eta'] != null && f['etaFree'] != null && f['eta'] != f['etaFree'])
        'Expected at ${clock(DateTime.fromMillisecondsSinceEpoch(f['eta'] as int))} with usual traffic, '
            '${clock(DateTime.fromMillisecondsSinceEpoch(f['etaFree'] as int))} on clear roads'
      else if (friendEta(f) != null)
        'Expected at ${friendEta(f)}',
      if (me != null) '${distanceText(metres(me!, position(f)))} away in a straight line',
      if (f['battery'] != null) 'Battery ${f['battery']}%',
      if (f['mph'] != null) speedText((f['mph'] as num).toDouble()),
      'Updated ${age(f['time'] as int)}',
    ];
    return parts.join('\n');
  }

  Future<void> poke(Map f, String type) async {
    try {
      await _channel.invokeMethod('poke', {'publicKey': f['publicKey'], 'type': type});
      say('Sent to ${f['name']}');
    } on PlatformException catch (e) {
      say(e.message ?? 'Could not send');
    }
  }

  void open(Map f) {
    // Keep the driving view during a journey.
    if (!Session.active) {
      setState(() => follow = false);
      showAll([position(f)]);
    }
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: Palette.panel,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text('${f['name']}'), subtitle: Text(details(f))),
          ListTile(
              leading: const Icon(Icons.chat_bubble_rounded),
              title: const Text('Send a message'),
              subtitle: const Text('On my way, running late, stopping for fuel and more'),
              onTap: () {
                Navigator.pop(c);
                showMessagePicker(context, 'Message ${f['name']}', (type) => poke(f, type));
              }),
          ListTile(
              leading: const Icon(Icons.person_rounded),
              title: const Text('See their page'),
              subtitle: const Text('Drives, miles and more'),
              onTap: () {
                Navigator.pop(c);
                openFriendPage(context, '${f['publicKey']}',
                    profile: profiles[f['publicKey']], location: f);
              }),
          if (f['destName'] != null && !Session.active)
            ListTile(
                leading: const Icon(Icons.flag),
                title: const Text('Go to their destination'),
                onTap: () {
                  Navigator.pop(c);
                  choose(Place('${f['destName']}', '',
                      LatLng(f['destLat'] as double, f['destLon'] as double)));
                }),
        ]),
      ),
    );
  }

  Widget shortcut(IconData icon, String label, Color colour, VoidCallback onTap,
          [VoidCallback? onLongPress]) =>
      Padding(
        padding: const EdgeInsets.only(right: 10),
        child: Material(
          color: Palette.panel,
          elevation: 4,
          borderRadius: BorderRadius.circular(30),
          child: InkWell(
            borderRadius: BorderRadius.circular(30),
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, color: colour, size: 22),
                const SizedBox(width: 8),
                Text(label,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ),
      );

  /// Live speed, bottom left. The ring takes the colour of the speed band, the same colours the
  /// drive recap uses, so it goes from blue through green and yellow to red as you speed up.
  Widget speedometer() => ValueListenableBuilder<int>(
        valueListenable: speedMph,
        builder: (context, mph, _) {
          if (me == null) return const SizedBox.shrink();
          final colour = Color(speedBands[bandOf(mph.toDouble())].colour);
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Semantics(
              label: 'Speed ${speedValue(mph.toDouble())} ${Units.metric ? 'kilometres' : 'miles'} per hour',
              child: Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Palette.panel.withAlpha(240),
                  border: Border.all(color: colour, width: 3.5),
                  boxShadow: [BoxShadow(color: colour.withAlpha(90), blurRadius: 14)],
                ),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text('${speedValue(mph.toDouble())}',
                      style: const TextStyle(
                          fontSize: 28, fontWeight: FontWeight.w800, height: 1.0, color: Palette.text)),
                  Text(speedUnit,
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Palette.muted)),
                ]),
              ),
            ),
          );
        },
      );

  Widget roundButton(IconData icon, String tip, VoidCallback onPressed) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: FloatingActionButton(
            heroTag: tip,
            tooltip: tip,
            backgroundColor: Palette.panel,
            foregroundColor: Palette.cyan,
            onPressed: onPressed,
            child: Icon(icon, size: 28)),
      );

  Widget fuelList() => Panel(
        padding: EdgeInsets.zero,
        child: SizedBox(
          height: 210,
          child: Column(children: [
            ListTile(
                dense: true,
                title: const Text('Fuel nearby · straight-line distance',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                trailing: IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      setState(() => fuel = []);
                      drawPlaces();
                    })),
            Expanded(
              child: ListView(padding: EdgeInsets.zero, children: [
                for (final p in fuel)
                  ListTile(
                      dense: true,
                      leading: const Icon(Icons.local_gas_station, color: Palette.amber),
                      title: Text(p.name),
                      subtitle: p.address.isEmpty ? null : Text(p.address),
                      trailing: Text(me == null ? '' : distanceText(metres(me!, p.point))),
                      onTap: () => choose(p)),
              ]),
            ),
          ]),
        ),
      );

  Widget searchBar() => Panel(
        padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
        child: Row(children: [
          Expanded(
              child: TextField(
                  controller: search,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => runSearch(),
                  style: const TextStyle(color: Colors.white, fontSize: 17),
                  decoration: InputDecoration(
                      border: InputBorder.none,
                      hintStyle: const TextStyle(color: Palette.muted),
                      hintText:
                          settingHome ? 'Search your home address' : 'Where to? Place or postcode'))),
          if (busy)
            const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)))
          else
            IconButton(tooltip: 'Search', onPressed: runSearch, icon: const Icon(Icons.search)),
        ]),
      );

  Widget instructionBar(RoutePlan route) {
    final catchUp = detour;
    final (text, distance) =
        catchUp != null ? catchUp.next(detourAlong) : route.next(along);
    return Panel(
      glow: catchUp != null ? Palette.amber : Palette.cyan,
      child: Row(children: [
        const Icon(Icons.navigation, color: Palette.cyan, size: 34),
        const SizedBox(width: 14),
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(distanceText(distance),
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
          Text(catchUp != null && text.startsWith('Arrive') ? 'Join the convoy' : text,
              maxLines: 2, overflow: TextOverflow.ellipsis),
        ])),
        IconButton(
            tooltip: voiceOn ? 'Mute voice' : 'Unmute voice',
            icon: Icon(voiceOn ? Icons.volume_up_rounded : Icons.volume_off_rounded),
            onPressed: toggleVoice),
      ]),
    );
  }

  bool? journeyOpen; // null: decide from the screen size and whether the journey has started.
  bool? _cardActive;

  bool get journeyExpanded {
    if (_cardActive != Session.active) {
      _cardActive = Session.active;
      journeyOpen = null;
    }
    return journeyOpen ?? (!Session.active && MediaQuery.sizeOf(context).height >= 720);
  }

  /// A slim bar while driving or on a small screen, so the car stays in view. Tap to open the
  /// full card, and again to fold it away. The open card scrolls if it is taller than 40% of the
  /// screen.
  Widget journeyCard(RoutePlan route) {
    final height = MediaQuery.sizeOf(context).height;
    if (journeyExpanded) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: height * 0.4),
        child: Stack(children: [
          SingleChildScrollView(child: journeyDetails(route)),
          Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                  tooltip: 'Fold away',
                  icon: const Icon(Icons.expand_more_rounded, color: Palette.muted),
                  onPressed: () => setState(() => journeyOpen = false))),
        ]),
      );
    }
    final minutes = ((EtaMode.withTraffic
                ? route.secondsLeftWithTraffic(along, DateTime.now())
                : route.secondsLeft(along)) /
            60)
        .ceil();
    return Panel(
      glow: Session.active ? Palette.green : Palette.violet,
      child: Row(children: [
        Expanded(
            child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() => journeyOpen = true),
                child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(children: [
                      Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(Session.destination!.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Palette.muted, fontSize: 12)),
                        Text('$minutes min  ·  ${distanceText(route.remaining(along))}  ·  ETA ${clock(arrival(route))}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      ])),
                      const Icon(Icons.expand_less_rounded, color: Palette.muted),
                    ])))),
        if (!Session.active) ...[
          const SizedBox(width: 8),
          FilledButton(onPressed: start, child: const Text('Start')),
        ],
      ]),
    );
  }

  Widget journeyDetails(RoutePlan route) {
    final withTraffic = EtaMode.withTraffic;
    final minutes = ((withTraffic
                ? route.secondsLeftWithTraffic(along, DateTime.now())
                : route.secondsLeft(along)) /
            60)
        .ceil();
    return Panel(
      glow: Session.active ? Palette.green : Palette.violet,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(Session.destination!.name,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Palette.muted)),
        const SizedBox(height: 6),
        Text('$minutes min  ·  ${distanceText(route.remaining(along))}  ·  ETA ${clock(arrival(route))}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        InkWell(
          onTap: () async {
            await EtaMode.save(!EtaMode.withTraffic);
            if (mounted) setState(() {});
            final r = Session.route;
            if (r != null && Session.active) shareEta(r);
          },
          child: Text(
              withTraffic
                  ? 'Allows for usual traffic at this time, not live. Tap for clear roads.'
                  : 'Clear roads, no traffic allowed for. Tap to allow for usual traffic.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Palette.muted, fontSize: 12)),
        ),
        // One line however many stops there are; the list opens in a sheet so the card stays small.
        if (Session.stops.isNotEmpty)
          InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: manageStops,
              child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.add_location_alt_rounded, size: 16, color: Palette.amber),
                    const SizedBox(width: 6),
                    Flexible(
                        child: Text(
                            Session.stops.length == 1
                                ? 'Via ${Session.stops.first.name}'
                                : '${Session.stops.length} stops',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Palette.amber, fontSize: 13))),
                    const Icon(Icons.chevron_right_rounded, size: 18, color: Palette.amber),
                  ]))),
        const SizedBox(height: 8),
        if (!Session.active) ...[
          ToggleRow(
              icon: Icons.ios_share_rounded,
              title: 'Share destination and ETA',
              subtitle: 'Needs location sharing on',
              value: Session.shareDestination,
              onChanged: (v) => setState(() => Session.shareDestination = v)),
          const SizedBox(height: 6),
          SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                  onPressed: start,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Start'))),
          if (compactScreen)
            Wrap(alignment: WrapAlignment.center, children: [
              if (friends.isNotEmpty)
                TextButton.icon(
                    onPressed: driveAsConvoy,
                    icon: const Icon(Icons.group_work_rounded),
                    label: const Text('Convoy')),
              TextButton.icon(
                  onPressed: () => showPhotos(Session.destination!),
                  icon: const Icon(Icons.photo_library_rounded),
                  label: const Text('Photos')),
              TextButton.icon(
                  onPressed: () => showStops(context, route, along, addStop),
                  icon: const Icon(Icons.add_location_alt_rounded),
                  label: const Text('Stops')),
              if (!(Session.destination?.isHome ?? false))
                TextButton(onPressed: shareDestination, child: const Text('Share place')),
              TextButton(onPressed: end, child: const Text('Cancel')),
            ])
          else ...[
          if (friends.isNotEmpty)
            TextButton.icon(
                onPressed: driveAsConvoy,
                icon: const Icon(Icons.group_work_rounded),
                label: const Text('Drive as a convoy')),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: () => showPhotos(Session.destination!),
                    icon: const Icon(Icons.photo_library_rounded),
                    label: const Text('Photos'))),
            const SizedBox(width: 10),
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: () => showStops(context, route, along, addStop),
                    icon: const Icon(Icons.add_location_alt_rounded),
                    label: const Text('Stops'))),
          ]),
          if (!(Session.destination?.isHome ?? false))
            TextButton(onPressed: shareDestination, child: const Text('Share this place with friends')),
          TextButton(onPressed: end, child: const Text('Cancel')),
          ],
        ] else
          Row(children: [
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: () => showStops(context, route, along, addStop),
                    icon: const Icon(Icons.add_location_alt_rounded),
                    label: const Text('Stops'))),
            const SizedBox(width: 10),
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: end,
                    icon: const Icon(Icons.close),
                    label: const Text('End journey'))),
          ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final route = Session.route;
    final sideways = MediaQuery.orientationOf(context) == Orientation.landscape;
    if (landscape != null && landscape != sideways) {
      savedCamera = controller?.cameraPosition ?? savedCamera;
      controller = null;
      styleLoaded = false;
    }
    landscape = sideways;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) syncNav();
    });
    return LayoutBuilder(builder: (context, box) {
      viewHeight = box.maxHeight;
      return Stack(fit: StackFit.expand, children: [
        ml.MapLibreMap(
          key: ValueKey('$night-$sideways'),
          styleString: night ? _nightStyle : _dayStyle,
          initialCameraPosition: savedCamera ??
              ml.CameraPosition(
                  target: me == null ? const ml.LatLng(52.5, -1.5) : _point(me!),
                  zoom: me == null ? 5.5 : 16),
          compassEnabled: false,
          attributionEnabled: false,
          onMapCreated: (map) {
            controller = map;
            savedCamera = null;
            map.onFeatureTapped.add((point, coordinates, id, layerId, annotation) {
              if (layerId == 'places-layer') tapped(id);
            });
          },
          onMapClick: (point, _) => mapTapped(point),
          onStyleLoadedCallback: styleReady,
          trackCameraPosition: true,
          onCameraIdle: cameraIdle,
          onCameraMoveStarted: (reason) {
            if (reason == ml.CameraMoveReason.gesture && follow && mounted) {
              setState(() => follow = false);
            }
          },
        ),
        const Positioned(
          left: 8,
          bottom: 4,
          right: 8,
          child: IgnorePointer(
            child: Text(
                '© OpenStreetMap · OpenMapTiles · OpenFreeMap · routing FOSSGIS · openstreetmap.org/fixthemap',
                style: TextStyle(
                    fontSize: 9, color: Colors.white, backgroundColor: Color(0xB3101828))),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 30),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (Session.active && route != null) instructionBar(route) else searchBar(),
              if (!Session.active && results.isEmpty)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(children: [
                      if (settingHome)
                        shortcut(Icons.close, 'Cancel setting home', Palette.amber,
                            () => setState(() => settingHome = false))
                      else ...[
                        shortcut(Icons.home, 'Home', Palette.cyan, goHome, homeOptions),
                        shortcut(Icons.local_gas_station, 'Fuel', Palette.amber, findFuel),
                        shortcut(Icons.casino_rounded, 'Surprise me', Palette.violet, surprise),
                        shortcut(Icons.wb_twilight_rounded, 'Golden hour', Palette.amber, goldenHour),
                        if (friends.isNotEmpty)
                          shortcut(Icons.people_alt_rounded, 'Meet halfway', Palette.green, meetInMiddle),
                        shortcut(Icons.bookmark_rounded, 'Places', Palette.violet, showPlaces),
                      ],
                    ]),
                  ),
                ),
              if (results.isNotEmpty)
                Flexible(
                  child: Panel(
                    padding: EdgeInsets.zero,
                    child: ListView(shrinkWrap: true, children: [
                      for (final p in results)
                        ListTile(
                            leading: const Icon(Icons.place, color: Palette.cyan),
                            title: Text(p.name),
                            subtitle: Text(p.address),
                            onTap: () => choose(p)),
                      TextButton(
                          onPressed: () => setState(() => results = []),
                          child: const Text('Close')),
                    ]),
                  ),
                ),
              if (error != null && !Session.active && results.isEmpty) Panel(child: Text(error!)),
              if (results.isNotEmpty)
                const Spacer()
              else
                // On a short screen this part scrolls instead of running down behind the bottom bar.
                Expanded(
                  // Scaled down to fit if it is ever too tall. Not a scroll view: a scroll view
                  // catches every drag over its whole area, which stopped the map being moved.
                  child: LayoutBuilder(
                    builder: (context, area) => Align(
                    alignment: Alignment.bottomLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.bottomLeft,
                      child: SizedBox(
                        width: area.maxWidth,
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // The full journey card takes the room on a short screen, so the
                              // round buttons and friends step aside while it is open.
                              if (!(compactScreen &&
                                  route != null &&
                                  Session.destination != null &&
                                  spot == null &&
                                  fuel.isEmpty &&
                                  journeyExpanded)) ...[
                                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                                  speedometer(),
                                  // Takes the rest of the row, pushed to the right edge, and scales down
                                  // rather than overflowing on a very narrow phone.
                                  Expanded(
                                      child: Align(
                                    alignment: Alignment.bottomRight,
                                    child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.bottomRight,
                                    child: compactScreen
                                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                                          roundButton(Icons.music_note_rounded, 'Music', () => showMusic(context)),
                                          const SizedBox(width: 10),
                                          roundButton(night ? Icons.light_mode : Icons.dark_mode,
                                              'Day or night map', toggleNight),
                                          const SizedBox(width: 10),
                                          roundButton(follow ? Icons.navigation : Icons.my_location,
                                              'Centre on me', centre),
                                          if (friends.isNotEmpty) ...[
                                            const SizedBox(width: 10),
                                            friendsButton(),
                                          ],
                                        ])
                                      : Column(mainAxisSize: MainAxisSize.min, children: [
                                          roundButton(Icons.music_note_rounded, 'Music', () => showMusic(context)),
                                          roundButton(night ? Icons.light_mode : Icons.dark_mode,
                                              'Day or night map', toggleNight),
                                          roundButton(follow ? Icons.navigation : Icons.my_location,
                                              'Centre on me', centre),
                                          if (friends.isNotEmpty) friendsButton(),
                                        ]),
                                  ))),
                                ]),
                              ],
                              if (inConvoy) convoyCard() else if (invite != null) inviteCard(invite!),
                              if (spot != null)
                                spotCard()
                              else if (fuel.isNotEmpty)
                                fuelList()
                              else if (route != null && Session.destination != null)
                                journeyCard(route),
                            ]),
                      ),
                    ),
                  ),
                  ),
                ),
            ]),
          ),
        ),
      ]);
    });
  }
}
