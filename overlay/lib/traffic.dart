// A guess at how much slower the roads usually are at a given time, since there is no live
// traffic feed. Pure Dart. These are typical delays, not measurements of today.
//
// The shape follows published congestion studies such as the TomTom Traffic Index, which puts
// London drivers around 50% slower than free flow on average, with weekday rush hours worse. Town
// and city roads lose the most, main roads less, and motorways least but still slow at peak.

import 'dart:math';

import 'data.dart';

/// Which kind of road: 0 town or city, 1 main road, 2 motorway.
const roadCity = 0, roadMain = 1, roadMotorway = 2;

/// The most extra time, as a fraction, at the very worst of rush hour.
const _worst = [0.45, 0.25, 0.25];

class EtaMode {
  /// True: show the arrival allowing for typical traffic. False: free-flowing roads.
  static bool withTraffic = true;

  static Future<void> load() async {
    try {
      withTraffic = (await getSecret('etaMode')) != 'free';
    } catch (_) {
      withTraffic = true;
    }
  }

  static Future<void> save(bool value) async {
    withTraffic = value;
    await putSecret('etaMode', value ? 'traffic' : 'free');
  }
}

double _trapezoid(double h, double a, double b, double c, double d) {
  if (h <= a || h >= d) return 0;
  if (h < b) return (h - a) / (b - a);
  if (h <= c) return 1;
  return (d - h) / (d - c);
}

/// 0 for empty roads up to 1 for the worst of rush hour, at local time [t].
double rushLevel(DateTime t) {
  final h = t.hour + t.minute / 60;
  if (t.weekday <= 5) {
    final peaks = max(_trapezoid(h, 6.0, 7.25, 9.0, 10.0), _trapezoid(h, 15.5, 16.75, 18.25, 19.5));
    return max(peaks, max(_trapezoid(h, 9.5, 10.5, 15.0, 16.0) * 0.3, _trapezoid(h, 19, 20, 21, 22) * 0.1));
  }
  return max(_trapezoid(h, 10, 12, 16, 18) * 0.3, _trapezoid(h, 18, 19, 21, 22) * 0.08);
}

/// Extra time as a fraction (0.2 means 20% longer) on [road] at [t].
double trafficExtra(DateTime t, int road) => rushLevel(t) * _worst[road.clamp(0, 2)];
