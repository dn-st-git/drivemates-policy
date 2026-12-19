// Search, routing and progress along the route. Pure Dart, so it carries over to iPhone.
import 'traffic.dart';
import 'units.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:latlong2/latlong.dart';

const _agent = 'DriveMates/0.1 (small personal app for friends)';
DateTime _lastRequest = DateTime(2000);

Future<Map<String, dynamic>> _getJson(Uri uri,
    {Duration limit = const Duration(seconds: 20)}) async {
  // The free servers allow at most one request per second.
  final wait = const Duration(milliseconds: 1100) - DateTime.now().difference(_lastRequest);
  if (wait > Duration.zero) await Future.delayed(wait);
  _lastRequest = DateTime.now();
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.getUrl(uri);
    request.headers.set(HttpHeaders.userAgentHeader, _agent);
    final response = await request.close().timeout(limit);
    if (response.statusCode != 200) throw HttpException('Server error ${response.statusCode}');
    final body = await response.transform(utf8.decoder).join().timeout(limit);
    return jsonDecode(body) as Map<String, dynamic>;
  } finally {
    client.close(force: true); // Also abandons a request that timed out.
  }
}

class Place {
  Place(this.name, this.address, this.point, {this.isHome = false, this.photo});
  final String name, address;
  final LatLng point;
  final bool isHome;

  /// A picture of the place, when it came from a source that has one.
  final String? photo;
}

/// Photon search. Only a rough position is sent, to rank nearby results first.
Future<List<Place>> searchPlaces(String query, LatLng? near) async {
  final json = await _getJson(Uri.https('photon.komoot.io', '/api/', {
    'q': query,
    'limit': '6',
    if (near != null) 'lat': near.latitude.toStringAsFixed(1),
    if (near != null) 'lon': near.longitude.toStringAsFixed(1),
  }));
  return [
    for (final f in json['features'] as List) _place(f as Map<String, dynamic>),
  ];
}

Place _place(Map<String, dynamic> f) {
  final p = f['properties'] as Map<String, dynamic>;
  final c = (f['geometry'] as Map)['coordinates'] as List;
  final street = [p['housenumber'], p['street']].whereType<String>().join(' ');
  final name = (p['name'] as String?) ?? (street.isEmpty ? 'Unnamed place' : street);
  final address =
      [if (street != name) street, p['city'], p['postcode'], p['country']]
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .join(', ');
  return Place(name, address, LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
}

class RouteStep {
  RouteStep(this.text, this.start, this.distance, this.duration, [this.road = roadMain]);
  final int road; // roadCity, roadMain or roadMotorway
  final String text;
  final double start, distance, duration; // metres, metres, seconds
}

class Progress {
  Progress(this.along, this.offRoute, this.snapped);
  final double along, offRoute;
  final LatLng snapped;
}

class RoutePlan {
  RoutePlan(this.points, this.steps, this.distance, this.duration) {
    lengths = [0];
    for (var i = 1; i < points.length; i++) {
      lengths.add(lengths.last + metres(points[i - 1], points[i]));
    }
  }
  final List<LatLng> points;
  final List<RouteStep> steps;
  final double distance, duration;
  late final List<double> lengths;
  int _segment = 0;

  /// Finds the closest part of the route, looking just ahead of the last match first.
  Progress locate(LatLng here) {
    var best = _search(here, max(0, _segment - 5), min(points.length - 1, _segment + 200));
    if (best.$1 > 60) best = _search(here, 0, points.length - 1);
    final (off, index, t, point) = best;
    if (off <= 60) _segment = index;
    final along = lengths[index] + t * (lengths[index + 1] - lengths[index]);
    return Progress(along, off, point);
  }

  (double, int, double, LatLng) _search(LatLng p, int from, int to) {
    final scale = cos(p.latitude * pi / 180);
    var best = (double.infinity, from, 0.0, points[from]);
    for (var i = from; i < to; i++) {
      final a = points[i], b = points[i + 1];
      final ax = (a.longitude - p.longitude) * scale, ay = a.latitude - p.latitude;
      final dx = (b.longitude - a.longitude) * scale, dy = b.latitude - a.latitude;
      final length = dx * dx + dy * dy;
      final t = length == 0 ? 0.0 : (-(ax * dx + ay * dy) / length).clamp(0.0, 1.0).toDouble();
      final q = LatLng(a.latitude + t * dy, a.longitude + t * (b.longitude - a.longitude));
      final d = metres(p, q);
      if (d < best.$1) best = (d, i, t, q);
    }
    return best;
  }

  /// Where on the route [p] is closest, without disturbing the position tracking.
  Progress project(LatLng p) {
    final (off, index, t, point) = _search(p, 0, points.length - 1);
    final along = lengths[index] + t * (lengths[index + 1] - lengths[index]);
    return Progress(along, off, point);
  }

  LatLng pointAt(double along) {
    for (var i = 1; i < points.length; i++) {
      if (lengths[i] >= along) {
        final span = lengths[i] - lengths[i - 1];
        final t = span == 0 ? 0.0 : ((along - lengths[i - 1]) / span).clamp(0.0, 1.0).toDouble();
        final a = points[i - 1], b = points[i];
        return LatLng(a.latitude + (b.latitude - a.latitude) * t,
            a.longitude + (b.longitude - a.longitude) * t);
      }
    }
    return points.last;
  }

  /// The direction the road goes just ahead, or null at the very end.
  double? headingAt(double along) {
    final a = pointAt(along), b = pointAt(along + 25);
    return metres(a, b) < 1 ? null : bearingBetween(a, b);
  }

  double get _total => lengths.last;
  double remaining(double along) => max(0, _total - along);

  /// Step distances are scaled to match the drawn line.
  double get _scale => distance <= 0 ? 1 : _total / distance;

  double secondsLeft(double along) {
    var seconds = 0.0;
    for (final s in steps) {
      final start = s.start * _scale, end = (s.start + s.distance) * _scale;
      if (along <= start) {
        seconds += s.duration;
      } else if (along < end) {
        seconds += s.duration * (end - along) / (end - start);
      }
    }
    return seconds;
  }

  /// Seconds left allowing for typical traffic, starting at [from]. Works through the journey in
  /// five minute pieces so a drive that runs into (or out of) rush hour is handled, and each
  /// kind of road has its own delay.
  double secondsLeftWithTraffic(double along, DateTime from, {double? until}) {
    var elapsed = 0.0;
    for (final s in steps) {
      final start = s.start * _scale, end = (s.start + s.distance) * _scale;
      if (along >= end) continue;
      if (until != null && until <= start) break;
      final stop = until == null ? end : min(end, until);
      final begin = max(along, start);
      var free = end <= start ? 0.0 : s.duration * (stop - begin) / (end - start);
      while (free > 0) {
        final chunk = min(free, 300.0);
        final extra = trafficExtra(from.add(Duration(seconds: elapsed.round())), s.road);
        elapsed += chunk * (1 + extra);
        free -= chunk;
      }
    }
    return elapsed;
  }

  /// The next instruction and how far away it is.
  (String, double) next(double along) {
    for (final s in steps.skip(1)) {
      final at = s.start * _scale;
      if (at > along + 8) return (s.text, at - along);
    }
    return ('Arrive at your destination', remaining(along));
  }
}

double metres(LatLng a, LatLng b) =>
    const Distance(roundResult: false).as(LengthUnit.Meter, a, b);

/// Degrees clockwise from north.
double bearingBetween(LatLng a, LatLng b) {
  final lat1 = a.latitude * pi / 180, lat2 = b.latitude * pi / 180;
  final dLon = (b.longitude - a.longitude) * pi / 180;
  final y = sin(dLon) * cos(lat2);
  final x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon);
  return (atan2(y, x) * 180 / pi + 360) % 360;
}

/// Fuel stations from OpenStreetMap, nearest first.
///
/// Uses the search service first, which answers quickly. The busier Overpass
/// servers are only tried if that fails.
Future<List<Place>> searchFuel(LatLng near) async {
  final lat = near.latitude.toStringAsFixed(3), lon = near.longitude.toStringAsFixed(3);
  const limit = Duration(seconds: 8);
  Object? failure;
  try {
    final json = await _getJson(
        Uri.https('photon.komoot.io', '/reverse', {
          'lat': lat,
          'lon': lon,
          'osm_tag': 'amenity:fuel',
          'radius': '10',
          'limit': '20',
        }),
        limit: limit);
    final found = fuelFromSearch(json, near);
    if (found.isNotEmpty) return found;
  } catch (e) {
    failure = e;
  }
  final query = '[out:json][timeout:7];nwr["amenity"="fuel"]'
      '(around:10000,$lat,$lon);out center 60;';
  for (final server in const ['overpass.private.coffee', 'overpass-api.de']) {
    try {
      final json = await _getJson(Uri.https(server, '/api/interpreter', {'data': query}),
          limit: limit);
      return fuelFromOverpass(json, near);
    } catch (e) {
      failure = e;
    }
  }
  if (failure != null) throw failure;
  return [];
}

List<Place> _nearest(List<Place> found, LatLng near) {
  found.sort((a, b) => metres(near, a.point).compareTo(metres(near, b.point)));
  return found.take(20).toList();
}

List<Place> fuelFromSearch(Map<String, dynamic> json, LatLng near) {
  final found = <Place>[];
  for (final f in json['features'] as List) {
    final properties = (f as Map)['properties'] as Map;
    if (properties['osm_value'] != 'fuel') continue;
    final c = (f['geometry'] as Map)['coordinates'] as List;
    final address = [properties['street'], properties['city'], properties['postcode']]
        .whereType<String>()
        .join(', ');
    found.add(Place((properties['name'] as String?) ?? 'Fuel station', address,
        LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble())));
  }
  return _nearest(found, near);
}

List<Place> fuelFromOverpass(Map<String, dynamic> json, LatLng near) {
  final found = <Place>[];
  for (final e in json['elements'] as List) {
    final m = e as Map<String, dynamic>;
    final centre = (m['center'] as Map?) ?? m;
    final lat = centre['lat'] as num?, lon = centre['lon'] as num?;
    if (lat == null || lon == null) continue;
    final tags = (m['tags'] as Map?) ?? {};
    if (tags['access'] == 'private') continue;
    final name = (tags['name'] ?? tags['brand'] ?? 'Fuel station') as String;
    final address =
        [tags['addr:street'], tags['addr:postcode']].whereType<String>().join(', ');
    found.add(Place(name, address, LatLng(lat.toDouble(), lon.toDouble())));
  }
  return _nearest(found, near);
}

/// A route from [from] to [to], passing through each of [via] in order.
Future<RoutePlan> fetchRoute(LatLng from, LatLng to, {List<LatLng> via = const []}) async {
  final stops = [from, ...via, to].map((p) => '${p.longitude},${p.latitude}').join(';');
  final path = '/routed-car/route/v1/driving/$stops';
  final json = await _getJson(Uri.https('routing.openstreetmap.de', path,
      {'overview': 'full', 'geometries': 'geojson', 'steps': 'true'}));
  if (json['code'] != 'Ok') throw const HttpException('No route found');
  final route = (json['routes'] as List).first as Map<String, dynamic>;
  final points = [
    for (final c in (route['geometry'] as Map)['coordinates'] as List)
      LatLng(((c as List)[1] as num).toDouble(), (c[0] as num).toDouble())
  ];
  if (points.length < 2) throw const HttpException('No route found');
  final steps = <RouteStep>[];
  var start = 0.0;
  final legs = route['legs'] as List;
  for (var l = 0; l < legs.length; l++) {
    final legSteps = (legs[l] as Map)['steps'] as List;
    for (var i = 0; i < legSteps.length; i++) {
      final s = legSteps[i] as Map;
      final distance = (s['distance'] as num).toDouble();
      // The last step of every leg but the final one ends at a stop, not the destination.
      final text = l < legs.length - 1 && i == legSteps.length - 1
          ? 'Arrive at your stop'
          : instruction(s);
      steps.add(RouteStep(text, start, distance, (s['duration'] as num).toDouble(),
          _roadKind(s, distance, (s['duration'] as num).toDouble())));
      start += distance;
    }
  }
  return RoutePlan(points, steps, (route['distance'] as num).toDouble(),
      (route['duration'] as num).toDouble());
}

/// Motorway if the routing service says so (or the road number looks like one), otherwise
/// a main road if it is quick, otherwise town or city.
int _roadKind(Map step, double distance, double duration) {
  final ref = (step['ref'] as String?) ?? '';
  var motorway = RegExp(r'(^|;\s*)(M\d|I-\d)|\(M\)').hasMatch(ref);
  for (final i in (step['intersections'] as List? ?? const [])) {
    final classes = (i as Map)['classes'];
    if (classes is List && classes.contains('motorway')) motorway = true;
  }
  if (motorway) return roadMotorway;
  return duration > 0 && distance / duration >= 20 ? roadMain : roadCity;
}

String instruction(Map step) {
  final m = step['maneuver'] as Map;
  final type = m['type'] as String? ?? '';
  final way = (m['modifier'] as String? ?? '').replaceAll('uturn', 'U-turn');
  final road = [step['name'], step['ref']]
      .whereType<String>()
      .where((s) => s.isNotEmpty)
      .join(', ');
  final onto = road.isEmpty ? '' : ' onto $road';
  if (type == 'arrive') return 'Arrive at your destination';
  if (type == 'roundabout' || type == 'rotary') {
    final exit = m['exit'];
    return exit == null ? 'Enter the roundabout$onto' : 'At the roundabout, take exit $exit$onto';
  }
  if (way == 'U-turn') return 'Make a U-turn$onto';
  if (type == 'merge') return 'Merge $way$onto';
  if (type == 'off ramp') return 'Take the exit on the $way$onto';
  if (type == 'fork') return 'Keep $way$onto';
  if (way.isEmpty || way == 'straight') return 'Continue straight$onto';
  return 'Turn $way$onto';
}

/// UK style: miles, then yards when close. Kilometres, then metres, in metric.
String distanceText(double m) {
  if (Units.metric) {
    return m < 1000 ? '${(m / 10).round() * 10} m' : '${(m / 1000).toStringAsFixed(1)} km';
  }
  return m < 400
      ? '${(m * 1.09361 / 10).round() * 10} yd'
      : '${(m / 1609.34).toStringAsFixed(1)} mi';
}

String clock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Same polite, rate-limited request used by the search and routing code.
Future<Map<String, dynamic>> getJson(Uri uri, {Duration limit = const Duration(seconds: 20)}) =>
    _getJson(uri, limit: limit);
