import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:latlong2/latlong.dart';
import 'data.dart';
import 'nav.dart';

const spotChoices = [2, 5, 10, 25];

Future<int> loadSpotMiles() async {
  final v = int.tryParse(await getSecret('spotMiles') ?? '');
  return spotChoices.contains(v) ? v! : 5;
}

Future<void> saveSpotMiles(int miles) => putSecret('spotMiles', '$miles');

class Spot {
  Spot(this.name, this.kind, this.point, {this.photo, this.blurb, this.scenic = true});
  final String name, kind;
  final LatLng point;

  /// A main picture of the place, when the source has one.
  final String? photo;

  /// A short description such as "Castle in Northumberland".
  final String? blurb;

  /// True for views, castles, coast and the like; false for ordinary villages and towns,
  /// which are only offered when nothing better is near.
  final bool scenic;
}

class SpotPhoto {
  SpotPhoto(this.url, this.title, {this.credit = ''});
  final String url, title;

  /// Who took it and under which licence, e.g. "Jane Smith · CC BY-SA 4.0". Shown under the photo.
  final String credit;
}

/// Plain text from the little bit of HTML Wikimedia gives for an author name.
String plainCredit(String? html) {
  if (html == null) return '';
  return html
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

const _kinds = <String, (String, String)>{
  'tourism=viewpoint': ('Viewpoint', 'viewpoint'),
  'natural=peak': ('Hill top', 'peak'),
  'waterway=waterfall': ('Waterfall', 'waterfall'),
  'historic=castle': ('Castle', 'castle'),
  'man_made=lighthouse': ('Lighthouse', 'lighthouse'),
  'natural=beach': ('Beach', 'beach'),
  'tourism=attraction': ('Attraction', 'attraction'),
};

String spotQuery(LatLng near, double miles) {
  final r = (miles * 1609.344).round();
  final lat = near.latitude.toStringAsFixed(3), lon = near.longitude.toStringAsFixed(3);
  final parts = [
    for (final k in _kinds.keys)
      'nwr["${k.split('=')[0]}"="${k.split('=')[1]}"]["name"](around:$r,$lat,$lon);'
  ];
  return '[out:json][timeout:12];(${parts.join()});out center 120;';
}

/// Named scenic places, at least a mile away so it is a proper drive.
List<Spot> spotsFromOverpass(Map<String, dynamic> json, LatLng near, {double minMetres = 1600}) {
  final seen = <String>{};
  final found = <Spot>[];
  for (final e in (json['elements'] as List? ?? [])) {
    final tags = ((e as Map)['tags'] as Map?) ?? {};
    final name = tags['name'] as String?;
    if (name == null || name.trim().isEmpty) continue;
    final lat = (e['lat'] ?? (e['center'] as Map?)?['lat']) as num?;
    final lon = (e['lon'] ?? (e['center'] as Map?)?['lon']) as num?;
    if (lat == null || lon == null) continue;
    String? kind;
    for (final entry in _kinds.entries) {
      final kv = entry.key.split('=');
      if (tags[kv[0]] == kv[1]) {
        kind = entry.value.$1;
        break;
      }
    }
    if (kind == null) continue;
    final point = LatLng(lat.toDouble(), lon.toDouble());
    if (metres(near, point) < minMetres) continue;
    if (!seen.add(name.toLowerCase())) continue;
    found.add(Spot(name.trim(), kind, point));
  }
  return found;
}

const _agent = 'DriveMates/0.1 (small personal app for friends)';

/// A plain request with no waiting in line, so several can run at once.
Future<dynamic> _fetchJson(Uri uri, Duration limit) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  try {
    final request = await client.getUrl(uri);
    request.headers.set(HttpHeaders.userAgentHeader, _agent);
    final response = await request.close().timeout(limit);
    if (response.statusCode != 200) throw HttpException('Server error ${response.statusCode}');
    final body = await response.transform(utf8.decoder).join().timeout(limit);
    return jsonDecode(body);
  } finally {
    client.close(force: true); // Also abandons a request that timed out.
  }
}

/// Runs every task at once and returns the first that works.
Future<T> _firstSuccess<T>(List<Future<T> Function()> tasks) {
  final done = Completer<T>();
  var failed = 0;
  Object? last;
  for (final task in tasks) {
    task().then((value) {
      if (!done.isCompleted) done.complete(value);
    }, onError: (Object e) {
      last = e;
      if (++failed == tasks.length && !done.isCompleted) done.completeError(last!);
    });
  }
  return done.future;
}

class _Outcome {
  _Outcome(this.spots, this.error);
  final List<Spot>? spots;
  final Object? error;
}

Future<_Outcome> _attempt(Future<List<Spot>> work, Duration limit) async {
  try {
    return _Outcome(await work.timeout(limit), null);
  } catch (e) {
    return _Outcome(null, e);
  }
}

// Words in a Wikipedia one-line description that make a place worth a drive.
final _scenic = RegExp(
    r'\b(castle|hill|hills|mountain|peak|fell|waterfall|falls|beach|bay|cove|cliffs?|lighthouse|'
    r'lake|loch|reservoir|forest|woods|woodland|country park|nature reserve|national park|'
    r'viewpoint|gorge|valley|pass|headland|island|abbey|priory|ruins?|tower|monument|gardens?|'
    r'pier|harbour|dam|stone circle|hillfort|moor|common|heath|beacon|crag|tarn|folly|windmill|'
    r'cairn|estate|palace|mine|quarry|canal|viaduct|bridge)\b');
final _notScenic = RegExp(
    r'\b(village|hamlet|town|suburb|civil parish|school|college|university|station|hospital|'
    r'business park|retail park|car park|industrial|company|football|cricket|church|chapel|'
    r'road|street|junction|housing|estate agent|council|constituency|ward)\b');
// Never worth a trip, even as a fallback.
final _never = RegExp(
    r'\b(school|college|university|station|hospital|business park|retail park|car park|'
    r'industrial|company|football|cricket|road|street|junction|housing|council|constituency|'
    r'ward|suburb|neighbourhood|district|estate agent|railway|airport|prison|barracks)\b');
// Ordinary but pleasant: somewhere to wander and have a coffee.
final _pleasant = RegExp(
    r'\b(village|hamlet|town|market town|seaside|resort|park|hall|manor|house|country house|'
    r'garden|gardens|church|chapel|civil parish|port|spa)\b');

/// Named places from Wikipedia near some positions. Quick, and most come with a picture.
Future<List<Spot>> _wikipediaSpots(LatLng near, int miles, Random random) async {
  final reach = miles * 1609.344;
  // Each search only returns the 50 nearest articles, mostly streets and listed buildings,
  // so many small searches find far more than one big one.
  final radius = min(8000.0, reach * 0.6);
  final count = reach <= 8000 ? 3 : 6;
  final spread = max(0.0, reach - radius / 2);
  final centres = <LatLng>[];
  for (var i = 0; i < count; i++) {
    final d = sqrt(random.nextDouble()) * spread, a = random.nextDouble() * 2 * pi;
    centres.add(LatLng(near.latitude + d * cos(a) / 111320,
        near.longitude + d * sin(a) / (111320 * cos(near.latitude * pi / 180))));
  }
  var failures = 0;
  final lists = await Future.wait(centres.map((c) async {
    try {
      final json = await _fetchJson(
          Uri.https('en.wikipedia.org', '/w/api.php', {
            'action': 'query',
            'format': 'json',
            'formatversion': '2',
            'generator': 'geosearch',
            'ggscoord': '${c.latitude.toStringAsFixed(5)}|${c.longitude.toStringAsFixed(5)}',
            'ggsradius': '${radius.round()}',
            'ggslimit': '50',
            'ggsnamespace': '0',
            'prop': 'coordinates|pageimages|description',
            'coprimary': 'primary',
            'piprop': 'thumbnail',
            'pithumbsize': '640',
            'pilimit': '50',
          }),
          const Duration(seconds: 10));
      return spotsFromWikipedia(json as Map<String, dynamic>, near, reach);
    } catch (_) {
      failures++; // One failed search should not lose the others.
      return <Spot>[];
    }
  }));
  if (failures == centres.length) throw const HttpException('Wikipedia could not be reached');
  final seen = <String>{};
  return [
    for (final l in lists)
      for (final s in l)
        if (seen.add(s.name.toLowerCase())) s
  ];
}

List<Spot> spotsFromWikipedia(Map<String, dynamic> json, LatLng near, double reach) {
  final pages = (json['query'] as Map?)?['pages'];
  final list = pages is List ? pages : (pages is Map ? pages.values.toList() : const []);
  // Far enough to feel like a drive, but not so far that a short range has nothing.
  final least = max(1600.0, reach * 0.15);
  final found = <Spot>[];
  for (final p in list) {
    final page = p as Map;
    final title = (page['title'] as String?)?.trim();
    final description = (page['description'] as String?)?.trim();
    final coords = page['coordinates'] as List?;
    if (title == null || description == null || coords == null || coords.isEmpty) continue;
    final lower = description.toLowerCase();
    if (_never.hasMatch(lower)) continue;
    final match = _scenic.firstMatch(lower);
    final scenic = match != null && !_notScenic.hasMatch(lower);
    final other = scenic ? null : _pleasant.firstMatch(lower);
    if (!scenic && other == null) continue;
    final c = coords.first as Map;
    final point = LatLng((c['lat'] as num).toDouble(), (c['lon'] as num).toDouble());
    final away = metres(near, point);
    if (away < least || away > reach) continue;
    var photo = (page['thumbnail'] as Map?)?['source'] as String?;
    if (photo != null && photo.toLowerCase().contains('.svg')) photo = null; // Maps and logos.
    final word = (scenic ? match : other)!.group(0)!;
    found.add(Spot(title, word[0].toUpperCase() + word.substring(1), point,
        photo: photo, blurb: description, scenic: scenic));
  }
  return found;
}

/// The older source: OpenStreetMap through several servers at once.
Future<List<Spot>> _overpassSpots(LatLng near, int miles) => _firstSuccess([
      for (final server in const [
        'overpass.private.coffee',
        'overpass-api.de',
        'overpass.kumi.systems'
      ])
        () async {
          final json = await _fetchJson(
              Uri.https(server, '/api/interpreter', {'data': spotQuery(near, miles.toDouble())}),
              const Duration(seconds: 12));
          return spotsFromOverpass(json as Map<String, dynamic>, near);
        }
    ]);

/// Finds places worth a drive. Wikipedia answers in a second or two; OpenStreetMap adds more
/// if it keeps up. Throws only when neither could be reached.
Future<List<Spot>> findSpots(LatLng near, int miles, {Random? random}) async {
  final rng = random ?? Random();
  final wiki = _attempt(_wikipediaSpots(near, miles, rng), const Duration(seconds: 15));
  final osm = _attempt(_overpassSpots(near, miles), const Duration(seconds: 14));
  final w = await wiki;
  // Wikipedia is the fast source. The backup only gets a few seconds once it has answered.
  final o = (w.spots?.isNotEmpty ?? false)
      ? await osm.timeout(const Duration(seconds: 3), onTimeout: () => _Outcome(null, null))
      : await osm;
  if (w.spots == null && o.spots == null) throw (w.error ?? o.error ?? 'No answer');
  final seen = <String>{};
  return [
    for (final s in [...?w.spots, ...?o.spots])
      if (seen.add(s.name.toLowerCase())) s
  ];
}

/// A random spot, avoiding ones already offered while others remain. Views and landmarks
/// come before ordinary villages, and places with a picture come first within each, since
/// the picture is how you decide. Returns null only when the list is empty.
Spot? pickSpot(List<Spot> spots, Random random, Set<String> offered,
    {bool Function(Spot)? prefer}) {
  if (spots.isEmpty) return null;
  var fresh = spots.where((s) => !offered.contains(s.name)).toList();
  if (fresh.isEmpty) {
    offered.clear();
    fresh = spots;
  }
  for (final tier in [
    if (prefer != null) (Spot s) => prefer(s) && s.photo != null,
    if (prefer != null) prefer,
    (Spot s) => s.scenic && s.photo != null,
    (Spot s) => s.scenic,
    (Spot s) => s.photo != null,
  ]) {
    final group = fresh.where(tier).toList();
    if (group.isNotEmpty) {
      fresh = group;
      break;
    }
  }
  final spot = fresh[random.nextInt(fresh.length)];
  offered.add(spot.name);
  return spot;
}

/// True when every spot in the list has already been offered.
bool allOffered(List<Spot> spots, Set<String> offered) =>
    spots.every((s) => offered.contains(s.name));

List<SpotPhoto> photosFromCommons(Map<String, dynamic> json) {
  final pages = ((json['query'] as Map?)?['pages'] as Map?)?.values.toList() ?? [];
  pages.sort((a, b) => ((a as Map)['index'] as num? ?? 0).compareTo((b as Map)['index'] as num? ?? 0));
  final out = <SpotPhoto>[];
  for (final p in pages) {
    final info = (p as Map)['imageinfo'] as List?;
    if (info == null || info.isEmpty) continue;
    final i = info.first as Map;
    final url = i['thumburl'] as String?;
    if (url == null || i['mime'] != 'image/jpeg') continue;
    final title = ((p['title'] as String?) ?? '').replaceFirst('File:', '');
    final meta = (i['extmetadata'] as Map?) ?? const {};
    var author = plainCredit((meta['Artist'] as Map?)?['value'] as String?);
    if (author.length > 40) author = '${author.substring(0, 39)}…';
    final licence = plainCredit((meta['LicenseShortName'] as Map?)?['value'] as String?);
    final credit = [if (author.isNotEmpty) author, if (licence.isNotEmpty) licence].join(' · ');
    out.add(SpotPhoto(url, title, credit: credit));
  }
  return out.take(6).toList();
}

/// Pictures of the spot: its own Wikipedia picture first, then photos taken nearby from
/// Wikimedia Commons (free, no account, no key). Only the spot's position is sent, never yours.
Future<List<SpotPhoto>> spotPhotos(LatLng p,
    {String? lead, String? title, List<int> radii = const [300, 1200]}) async {
  final out = <SpotPhoto>[if (lead != null) SpotPhoto(lead, title ?? '', credit: 'Wikipedia')];
  for (final radius in radii) {
    try {
      final json = await _fetchJson(
          Uri.https('commons.wikimedia.org', '/w/api.php', {
            'action': 'query',
            'generator': 'geosearch',
            'ggscoord': '${p.latitude.toStringAsFixed(5)}|${p.longitude.toStringAsFixed(5)}',
            'ggsradius': '$radius',
            'ggsnamespace': '6',
            'ggslimit': '12',
            'prop': 'imageinfo',
            'iiprop': 'url|mime|extmetadata',
            'iiurlwidth': '600',
            'format': 'json',
          }),
          const Duration(seconds: 10));
      final photos = photosFromCommons(json as Map<String, dynamic>);
      if (photos.isNotEmpty) {
        out.addAll(photos);
        break;
      }
    } catch (_) {
      // Photos are a bonus; keep whatever we have.
    }
  }
  final seen = <String>{};
  return [
    for (final ph in out)
      if (seen.add(ph.url)) ph
  ].take(6).toList();
}

/// The middle of some positions (fine over the short distances friends drive).
LatLng midpoint(List<LatLng> points) => LatLng(
    points.map((p) => p.latitude).reduce((a, b) => a + b) / points.length,
    points.map((p) => p.longitude).reduce((a, b) => a + b) / points.length);

const _chains = [
  'tesco', 'asda', 'sainsbury', 'morrisons', 'lidl', 'aldi', 'waitrose', 'co-op', 'coop',
  'marks & spencer', 'm&s', 'b&q', 'ikea', 'retail park', 'shopping', 'superstore', 'services',
  'retail', 'b & m', 'halfords', 'screwfix', 'wickes', 'costco', 'home bargains',
];

String meetQuery(LatLng mid, int radiusMetres) {
  final lat = mid.latitude.toStringAsFixed(4), lon = mid.longitude.toStringAsFixed(4);
  final at = '(around:$radiusMetres,$lat,$lon)';
  return '[out:json][timeout:20];('
      'nwr["amenity"="parking"]["access"!~"private|no|permit"]["parking"!~"street_side|lane|on_kerb"]$at;'
      'nwr["shop"~"^(supermarket|mall|department_store|doityourself)\$"]["name"]$at;'
      'nwr["highway"~"^(services|rest_area)\$"]$at;'
      'nwr["landuse"="retail"]["name"]$at;'
      // Pubs, cafes and petrol stations all have somewhere to park and are easy to find.
      'nwr["amenity"~"^(pub|cafe|restaurant|fast_food|fuel)\$"]["name"]$at;'
      ');out center 200;';
}

/// Somewhere you can actually pull in and park: supermarket and retail car parks first,
/// then other open car parks. Pay car parks are pushed down the list. Nearest to the
/// middle wins within each group.
List<Place> meetFromOverpass(Map<String, dynamic> json, LatLng mid) {
  final seen = <String>{};
  final scored = <(double, Place)>[];
  for (final e in (json['elements'] as List? ?? [])) {
    final tags = ((e as Map)['tags'] as Map?) ?? {};
    final lat = (e['lat'] ?? (e['center'] as Map?)?['lat']) as num?;
    final lon = (e['lon'] ?? (e['center'] as Map?)?['lon']) as num?;
    if (lat == null || lon == null) continue;
    final name = ((tags['name'] ?? tags['brand'] ?? tags['operator']) as String?)?.trim() ?? '';
    final lower = name.toLowerCase();
    final isParking = tags['amenity'] == 'parking';
    final retail = _chains.any(lower.contains) ||
        tags['shop'] != null ||
        tags['landuse'] == 'retail' ||
        (isParking && (tags['access'] == 'customers'));
    final service = tags['highway'] != null;
    final eatDrink = const {'pub', 'cafe', 'restaurant', 'fast_food', 'fuel'}.contains(tags['amenity']);
    // An unnamed public car park is still somewhere to meet, just ranked lower.
    if (name.isEmpty && !isParking) continue;
    final fee = tags['fee'] == 'yes';
    final free = tags['fee'] == 'no';
    final label = service
        ? 'Services'
        : eatDrink
            ? switch (tags['amenity']) {
                'pub' => 'Pub',
                'cafe' => 'Cafe',
                'fuel' => 'Petrol station',
                _ => 'Restaurant',
              }
            : retail
            ? (isParking ? 'Shop car park' : 'Shops and parking')
            : 'Car park';
    final detail = [
      label,
      if (free) 'free' else if (fee) 'pay to park',
      if (tags['maxstay'] != null) 'max ${tags['maxstay']}',
    ].join(' · ');
    final point = LatLng(lat.toDouble(), lon.toDouble());
    final title = name.isEmpty ? label : name;
    if (!seen.add('${title.toLowerCase()}${point.latitude.toStringAsFixed(3)}')) continue;
    var score = metres(mid, point);
    if (!(retail || service)) score += 600;
    if (eatDrink) score += 400;
    if (name.isEmpty) score += 900;
    if (fee) score += 1500;
    scored.add((score, Place(title, detail, point)));
  }
  scored.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final s in scored.take(8)) s.$2];
}

/// Widens the search until something turns up.
/// [spread] is how far the furthest person is from [mid], in metres. Anywhere within that of the
/// middle is no further from anyone than they already are from each other, so it is a fair
/// place to widen out to when nothing is closer.
Future<List<Place>> findMeetPlaces(LatLng mid, {double spread = 0}) async {
  Object? failure;
  final widest = spread.clamp(8000.0, 20000.0).round();
  for (final radius in [1500, 4000, 8000, if (widest > 8000) widest]) {
    for (final server in const ['overpass.private.coffee', 'overpass-api.de']) {
      try {
        final json = await getJson(
            Uri.https(server, '/api/interpreter', {'data': meetQuery(mid, radius)}),
            limit: const Duration(seconds: 25));
        final found = meetFromOverpass(json, mid);
        if (found.isNotEmpty) return found;
        failure = null;
        break;
      } catch (e) {
        failure = e;
      }
    }
  }
  if (failure != null) throw failure;
  return [];
}
