// Miles and mph, or kilometres and km/h. Everything is stored in miles-per-hour and metres;
// only what is shown changes. Pure Dart apart from loading the choice.

import 'data.dart';

class Units {
  static bool metric = false;

  /// Call once when the app starts.
  static Future<void> load() async {
    try {
      metric = (await getSecret('units')) == 'metric';
    } catch (_) {
      metric = false;
    }
  }

  static Future<void> save(bool value) async {
    metric = value;
    await putSecret('units', value ? 'metric' : 'imperial');
  }
}

const _kmPerMile = 1.609344;

/// Speed unit name: mph or km/h.
String get speedUnit => Units.metric ? 'km/h' : 'mph';

/// Whole number in the chosen unit, from miles per hour.
int speedValue(double mph) => (Units.metric ? mph * _kmPerMile : mph).round();

/// For example "70 mph" or "113 km/h".
String speedText(double mph) => '${speedValue(mph)} $speedUnit';

/// The speed limit line: 70 mph or 110 km/h.
String get limitText => Units.metric ? '110' : '70';

/// Long and short distance names.
String get distUnit => Units.metric ? 'km' : 'miles';
String get distUnitShort => Units.metric ? 'km' : 'mi';

/// Metres as a distance in the chosen unit, as a number.
double distValue(double metres) => metres / (Units.metric ? 1000 : 1609.344);

/// Like "12.4" or "152" in the chosen unit, no unit name.
String distNumber(double metres) {
  final v = distValue(metres);
  return v >= 100 ? v.round().toString() : v.toStringAsFixed(1);
}

/// Like "12.4 miles" or "20.0 km".
String distText(double metres) => '${distNumber(metres)} $distUnit';
