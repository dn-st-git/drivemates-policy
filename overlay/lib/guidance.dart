import 'units.dart';

/// Decides when to say each driving instruction: at about half a mile, 300 yards, and
/// just before the turn. Each is said once, and one that is already close is not
/// preceded by the farther ones.
class Announcer {
  String? _text;
  double _last = double.infinity;
  final _fired = <int>{};

  static const _limits = [800.0, 275.0, 70.0];

  void reset() {
    _text = null;
    _last = double.infinity;
    _fired.clear();
  }

  String? update(String instruction, double metres) {
    // A new instruction appears as the distance jumps back up.
    if (instruction != _text || metres > _last + 60) {
      _text = instruction;
      _fired.clear();
    }
    _last = metres;
    int? stage;
    for (var i = 0; i < _limits.length; i++) {
      if (metres <= _limits[i]) stage = i;
    }
    if (stage == null || _fired.contains(stage)) return null;
    for (var i = 0; i <= stage; i++) {
      _fired.add(i);
    }
    return phrase(instruction, stage);
  }

  static String phrase(String instruction, int stage) {
    final arrive = instruction.startsWith('Arrive');
    final lower = instruction.isEmpty
        ? instruction
        : instruction[0].toLowerCase() + instruction.substring(1);
    switch (stage) {
      case 0:
        return 'In ${Units.metric ? '800 metres' : 'half a mile'}, ${arrive ? 'you will arrive at your destination' : lower}';
      case 1:
        return 'In ${Units.metric ? '250 metres' : '300 yards'}, ${arrive ? 'you will arrive at your destination' : lower}';
      default:
        return arrive ? 'Your destination is just ahead' : instruction;
    }
  }
}

/// A distance the way a person says it.
String spokenDistance(double metres) {
  if (Units.metric) {
    if (metres < 1000) {
      final m = (metres / 50).round() * 50;
      return '${m < 50 ? 50 : m} metres';
    }
    final km = metres / 1000;
    return km < 1.15 ? 'a kilometre' : '${km.toStringAsFixed(1)} kilometres';
  }
  if (metres < 400) {
    final yards = (metres * 1.09361 / 50).round() * 50;
    return '${yards < 50 ? 50 : yards} yards';
  }
  final miles = metres / 1609.344;
  if (miles < 0.35) return 'a quarter of a mile';
  if (miles < 0.65) return 'half a mile';
  if (miles < 1.15) return 'a mile';
  return '${miles.toStringAsFixed(1)} miles';
}

const _ones = [
  'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten',
  'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen',
  'nineteen'
];
const _tens = ['', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', 'ninety'];
const _ordinals = [
  '', 'first', 'second', 'third', 'fourth', 'fifth', 'sixth', 'seventh', 'eighth', 'ninth', 'tenth',
  'eleventh', 'twelfth', 'thirteenth', 'fourteenth', 'fifteenth', 'sixteenth', 'seventeenth',
  'eighteenth', 'nineteenth', 'twentieth'
];

String _words(int n) {
  if (n < 20) return _ones[n];
  if (n < 100) return _tens[n ~/ 10] + (n % 10 == 0 ? '' : ' ${_ones[n % 10]}');
  final rest = n % 100;
  return '${_ones[n ~/ 100]} hundred${rest == 0 ? '' : ' ${_words(rest)}'}';
}

/// Writes numbers out as words, so the voice never has to guess: "300 yards" becomes
/// "three hundred yards", "A5" becomes "A five" and "2nd exit" becomes "second exit".
String speakable(String text) {
  String digits(String d) => d.split('').map((c) => _ones[int.parse(c)]).join(' ');
  var out = text.replaceAllMapped(RegExp(r'\b(\d+)(st|nd|rd|th)\b'), (m) {
    final n = int.parse(m[1]!);
    return n >= 1 && n <= 20 ? _ordinals[n] : m[0]!;
  });
  // Road numbers such as A5 or B4034: the letter, then the digits one by one.
  out = out.replaceAllMapped(RegExp(r'\b([A-Z]{1,2})(\d+)\b'), (m) => '${m[1]} ${digits(m[2]!)}');
  out = out.replaceAllMapped(RegExp(r'\b\d{1,3}\b'), (m) => _words(int.parse(m[0]!)));
  return out.replaceAllMapped(RegExp(r'\d+'), (m) => digits(m[0]!));
}
