// Speed bands and route sections. Pure Dart.

import 'dart:math';
import 'units.dart';

class SpeedBand {
  const SpeedBand(this.label, this.colour);
  final String label;
  final int colour;
}

const speedLimitMph = 70;

/// Keep the edges in step with DriveStats.band in the Android code.
const speedBands = <SpeedBand>[
  SpeedBand('0–30', 0xFF22D3EE),
  SpeedBand('30–50', 0xFF34D65C),
  SpeedBand('50–60', 0xFFF5DB13),
  SpeedBand('60–70', 0xFFFF8A1F),
  SpeedBand('Over 70', 0xFFFF2D55),
];

/// Band name in the chosen unit: 30, 50, 60, 70 mph, or 50, 80, 100, 110 km/h.
String bandLabel(int i) {
  if (!Units.metric) return speedBands[i].label;
  return const ['0–50', '50–80', '80–100', '100–110', 'Over 110'][i];
}

int bandOf(double mph) {
  if (Units.metric) {
    final k = (mph * 1.609344).round();
    if (k > 110) return 4;
    if (k > 100) return 3;
    if (k > 80) return 2;
    if (k > 50) return 1;
    return 0;
  }
  final v = mph.round();
  if (v > speedLimitMph) return 4;
  if (v > 60) return 3;
  if (v > 50) return 2;
  if (v > 30) return 1;
  return 0;
}

class RoutePoint {
  const RoutePoint(this.time, this.lat, this.lon, this.mph);
  final int time;
  final double lat, lon, mph;

  static RoutePoint fromRow(List row) => RoutePoint((row[0] as num).toInt(),
      (row[1] as num).toDouble(), (row[2] as num).toDouble(), (row[3] as num).toDouble());
}

/// Points further apart in time than this are not joined up.
const _gapMs = 30000;

class Segment {
  Segment(this.band, this.points);
  final int band;
  final List<RoutePoint> points;
}

double _metres(RoutePoint a, RoutePoint b) {
  const p = pi / 180;
  final h = pow(sin((b.lat - a.lat) * p / 2), 2) +
      cos(a.lat * p) * cos(b.lat * p) * pow(sin((b.lon - a.lon) * p / 2), 2);
  return 2 * 6371000.0 * asin(min(1.0, sqrt(h)));
}

/// The speed that must have been kept to get from [a] to [b], or null if that is not believable
/// (not moving, or faster than 156 mph).
double? impliedMph(RoutePoint a, RoutePoint b) {
  final seconds = (b.time - a.time) / 1000;
  if (seconds <= 0) return null;
  final mph = _metres(a, b) / seconds * 2.2369362920544;
  return (mph >= 3 && mph <= 156) ? mph : null;
}

/// Splits a route into runs of one colour, which share their end points. Where recording stopped
/// for a while, the gap is joined up and coloured by the speed it must have taken to cross it.
List<Segment> segments(List<RoutePoint> route) {
  final result = <Segment>[];
  Segment? current;
  for (var i = 1; i < route.length; i++) {
    final a = route[i - 1], b = route[i];
    if (b.time - a.time > _gapMs) {
      final implied = impliedMph(a, b);
      current = null;
      if (implied != null) result.add(Segment(bandOf(implied), [a, b]));
      continue;
    }
    final band = bandOf(b.mph);
    if (current == null || current.band != band) {
      current = Segment(band, [a]);
      result.add(current);
    }
    current.points.add(b);
  }
  return result;
}

class OverStretch {
  OverStretch(this.first, this.last, this.peak, this.milliseconds);
  final int first, last, milliseconds;
  final double peak;
}

/// Each continuous period over 70, with its position in the route.
List<OverStretch> overStretches(List<RoutePoint> route) {
  final result = <OverStretch>[];
  int? first;
  var peak = 0.0;
  var time = 0;
  void close(int last) {
    if (first != null) result.add(OverStretch(first!, last, peak, time));
    first = null;
    peak = 0;
    time = 0;
  }

  for (var i = 1; i < route.length; i++) {
    if (bandOf(route[i].mph) == 4) {
      first ??= i;
      if (route[i].mph > peak) peak = route[i].mph;
      final step = route[i].time - route[i - 1].time;
      if (step <= _gapMs) time += step;
    } else {
      close(i - 1);
    }
  }
  close(route.length - 1);
  return result;
}
