import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Colours and shared building blocks for the whole app.
class Palette {
  static const background = Color(0xFF050608);
  static const backgroundTop = Color(0xFF0C1220);
  static const panel = Color(0xFF12141A);
  static const raised = Color(0xFF1C1F28);
  static const line = Color(0x14FFFFFF);
  static const cyan = Color(0xFF3D8BFF); // The main accent.
  static const violet = Color(0xFF8B7CFF);
  static const green = Color(0xFF34D65C);
  static const amber = Color(0xFFFFB020);
  static const red = Color(0xFFFF2D55);
  static const text = Color(0xFFF5F7FA);
  static const muted = Color(0xFFAAB3C5);
}

ThemeData appTheme() {
  const scheme = ColorScheme.dark(
      primary: Palette.cyan,
      onPrimary: Colors.white,
      secondary: Palette.violet,
      surface: Palette.panel,
      onSurface: Palette.text,
      onSurfaceVariant: Palette.muted,
      surfaceContainerHighest: Palette.raised,
      surfaceContainerHigh: Palette.raised,
      error: Palette.red);
  const pill = StadiumBorder();
  const label = TextStyle(fontFamily: 'Manrope', fontSize: 15, fontWeight: FontWeight.w700);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Manrope',
    scaffoldBackgroundColor: Palette.background,
    // No ripples, and pages slide across.
    splashFactory: NoSplash.splashFactory,
    highlightColor: const Color(0x0FFFFFFF),
    pageTransitionsTheme: const PageTransitionsTheme(
        builders: {TargetPlatform.android: CupertinoPageTransitionsBuilder()}),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
            minimumSize: const Size(64, 52), shape: pill, textStyle: label)),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 52),
            foregroundColor: Palette.text,
            backgroundColor: Palette.raised,
            side: BorderSide.none,
            shape: pill,
            textStyle: label)),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(textStyle: label)),
    inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Palette.raised,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(18), borderSide: BorderSide.none)),
    sliderTheme: const SliderThemeData(
        trackHeight: 6,
        activeTrackColor: Palette.cyan,
        inactiveTrackColor: Palette.raised,
        thumbColor: Colors.white,
        thumbShape: RoundSliderThumbShape(enabledThumbRadius: 9),
        overlayShape: RoundSliderOverlayShape(overlayRadius: 18)),
    snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Palette.raised,
        contentTextStyle: const TextStyle(fontFamily: 'Manrope', color: Palette.text),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
  );
}

void say(BuildContext context, String? text) {
  if (context.mounted && text != null) {
    // Longer messages stay up longer, about 15 characters a second plus a little.
    final seconds = (3 + text.length / 15).clamp(4, 14).round();
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(text), duration: Duration(seconds: seconds)));
  }
}

/// A large rounded card.
class Panel extends StatelessWidget {
  const Panel(
      {super.key, required this.child, this.glow, this.onTap, this.padding = const EdgeInsets.all(18)});
  final Widget child;
  final Color? glow;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
          color: Palette.panel,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(26),
              side: BorderSide(color: glow?.withAlpha(140) ?? Palette.line)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
        ),
      );
}

/// A page with a large bold title. Pages opened on top of others get a back button.
class PageFrame extends StatelessWidget {
  const PageFrame(
      {super.key, required this.title, this.subtitle, this.action, required this.children});
  final String title;
  final String? subtitle;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final back = Navigator.canPop(context);
    return Material(
      color: Palette.background,
      child: Container(
        decoration: const BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment(0, -0.35),
                colors: [Palette.backgroundTop, Palette.background])),
        child: SafeArea(
          child: ListView(padding: const EdgeInsets.fromLTRB(18, 14, 18, 28), children: [
            if (back)
              Align(
                  alignment: Alignment.centerLeft,
                  child: RoundIcon(Icons.arrow_back_ios_new_rounded,
                      label: 'Back', onTap: () => Navigator.pop(context))),
            if (back) const SizedBox(height: 14),
            Row(children: [
              Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: -1.2))),
              ?action,
            ]),
            if (subtitle != null)
              Text(subtitle!, style: const TextStyle(color: Palette.muted)),
            const SizedBox(height: 20),
            ...children,
          ]),
        ),
      ),
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 14, 6, 10),
        child: Text(text,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
      );
}

class RoundIcon extends StatelessWidget {
  const RoundIcon(this.icon,
      {super.key, required this.label, required this.onTap, this.colour = Palette.raised});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color colour;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: Material(
          color: colour,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
              onTap: onTap,
              child: SizedBox(width: 44, height: 44, child: Icon(icon, size: 21))),
        ),
      );
}

/// A circular profile picture, or the person's initial.
class Avatar extends StatelessWidget {
  const Avatar({super.key, this.photo, required this.name, this.size = 52, this.ring});
  final Uint8List? photo;
  final String name;
  final double size;
  final Color? ring;

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(ring == null ? 0 : size * 0.05),
      decoration: ring == null
          ? null
          : BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: ring!, width: size * 0.045)),
      child: ClipOval(
        child: photo != null
            ? Image.memory(photo!, fit: BoxFit.cover, gaplessPlayback: true)
            : DecoratedBox(
                decoration: const BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Palette.cyan, Palette.violet])),
                child: Center(
                    child: Text(initial,
                        style: TextStyle(fontSize: size * 0.4, fontWeight: FontWeight.w800)))),
      ),
    );
  }
}

class StatTile extends StatelessWidget {
  const StatTile(
      {super.key,
      required this.icon,
      required this.label,
      required this.value,
      this.colour = Palette.cyan});
  final IconData icon;
  final String label, value;
  final Color colour;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: Palette.panel,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Palette.line)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 16, color: colour),
            const SizedBox(width: 6),
            Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Palette.muted, fontSize: 12))),
          ]),
          const SizedBox(height: 6),
          FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value,
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.5))),
        ]),
      );
}

/// Tiles in equal columns.
class TileGrid extends StatelessWidget {
  const TileGrid({super.key, required this.tiles, this.columns = 2});
  final List<Widget> tiles;
  final int columns;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final width = (box.maxWidth - 10 * (columns - 1)) / columns - 0.1;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [for (final t in tiles) SizedBox(width: width, child: t)]),
        );
      });
}

/// A settings line: icon in a soft square, title, note and a control.
class MenuRow extends StatelessWidget {
  const MenuRow(
      {super.key,
      required this.icon,
      required this.title,
      this.subtitle,
      this.colour = Palette.cyan,
      this.trailing,
      this.onTap});
  final IconData icon;
  final String title;
  final String? subtitle;
  final Color colour;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(children: [
            Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                    color: colour.withAlpha(36), borderRadius: BorderRadius.circular(14)),
                child: Icon(icon, size: 21, color: colour)),
            const SizedBox(width: 14),
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              if (subtitle != null)
                Text(subtitle!, style: const TextStyle(color: Palette.muted, fontSize: 12.5)),
            ])),
            const SizedBox(width: 8),
            trailing ??
                (onTap == null
                    ? const SizedBox.shrink()
                    : const Icon(Icons.chevron_right_rounded, color: Palette.muted)),
          ]),
        ),
      );
}

class ToggleRow extends StatelessWidget {
  const ToggleRow(
      {super.key,
      required this.icon,
      required this.title,
      this.subtitle,
      this.colour = Palette.cyan,
      required this.value,
      required this.onChanged});
  final IconData icon;
  final String title;
  final String? subtitle;
  final Color colour;
  final bool value;
  final ValueChanged<bool> onChanged;

  void toggle(bool v) {
    HapticFeedback.selectionClick();
    onChanged(v);
  }

  @override
  Widget build(BuildContext context) => MenuRow(
      icon: icon,
      title: title,
      subtitle: subtitle,
      colour: colour,
      onTap: () => toggle(!value),
      trailing: Semantics(
          toggled: value,
          child: GestureDetector(onTap: () => toggle(!value), child: GlowSwitch(value))));
}

/// Our own switch: a slim track that lights up, with a knob that slides across.
class GlowSwitch extends StatelessWidget {
  const GlowSwitch(this.on, {super.key});
  final bool on;

  @override
  Widget build(BuildContext context) {
    const time = Duration(milliseconds: 260);
    return AnimatedContainer(
      duration: time,
      curve: Curves.easeOutCubic,
      width: 56,
      height: 30,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          gradient: LinearGradient(
              colors: on
                  ? const [Palette.cyan, Palette.violet]
                  : const [Palette.raised, Palette.raised]),
          border: Border.all(color: on ? Colors.transparent : const Color(0x33FFFFFF)),
          boxShadow: [
            BoxShadow(
                color: Palette.cyan.withAlpha(on ? 90 : 0), blurRadius: 14, spreadRadius: -1),
          ]),
      child: AnimatedAlign(
        duration: time,
        curve: Curves.easeOutBack,
        alignment: on ? Alignment.centerRight : Alignment.centerLeft,
        child: AnimatedContainer(
          duration: time,
          width: 24,
          height: 22,
          decoration: BoxDecoration(
              color: on ? Colors.white : const Color(0xFF6B7690),
              borderRadius: BorderRadius.circular(8)),
          child: Center(
            child: AnimatedContainer(
                duration: time,
                width: 3,
                height: on ? 10 : 6,
                decoration: BoxDecoration(
                    color: on ? Palette.cyan : Palette.raised,
                    borderRadius: BorderRadius.circular(2))),
          ),
        ),
      ),
    );
  }
}

/// The floating bar at the bottom of the app.
/// True while the bottom bar should be tucked away so the map has the whole screen. The map sets
/// it when a route is chosen, and the Shell hides the bar only on the map tab.
final ValueNotifier<bool> navHidden = ValueNotifier<bool>(false);

class PillNav extends StatelessWidget {
  const PillNav({super.key, required this.selected, required this.onSelected});
  final int selected;
  final ValueChanged<int> onSelected;

  static const _items = [
    (Icons.directions_car_rounded, 'Drive'),
    (Icons.near_me_rounded, 'Map'),
    (Icons.people_alt_rounded, 'Friends'),
    (Icons.bar_chart_rounded, 'Stats'),
  ];

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Palette.background,
        child: SafeArea(
          top: false,
          child: Container(
            margin: const EdgeInsets.fromLTRB(20, 8, 20, 10),
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
                color: Palette.panel,
                borderRadius: BorderRadius.circular(40),
                border: Border.all(color: Palette.line)),
            child: Row(children: [
              for (var i = 0; i < _items.length; i++)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: i == selected,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onSelected(i);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                            color: i == selected ? Palette.raised : Colors.transparent,
                            borderRadius: BorderRadius.circular(34)),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(_items[i].$1,
                              size: 23, color: i == selected ? Palette.cyan : Palette.muted),
                          Text(_items[i].$2,
                              style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: i == selected ? Palette.text : Palette.muted)),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      );
}
