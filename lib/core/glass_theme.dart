import 'package:flutter/material.dart';

/// The NexaPOS "glass" look (owner, 2026-12-19: "taking inspo from glass morphism lets design our system across all
/// release to be like that"), matching the website, the Lite till and the admin pages (2026-12-13).
///
/// Same indigo colours as before - only the surfaces change:
/// * every page sits on a soft indigo background (light lavender / deep navy, following light/dark mode);
/// * cards, bars, menus, fields and dialogs are frosted panes: see-through tint, a thin bright edge, rounded corners;
/// * buttons are flat and rounded.
///
/// Speed: no live blur anywhere (blur is slow on old Windows PCs, the Windows 7/8 edition and cheap phones). The panes
/// are see-through tints over a soft background that is drawn once per page from gradients, so screens open and
/// scroll as fast as before.
class GlassTheme {
  GlassTheme._();

  static const seed = Colors.indigo;

  /// Light: a lavender page; dark: a deep navy page.
  static const lightPage = Color(0xFFEEF0FA);
  static const darkPage = Color(0xFF07080F);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  /// How see-through a pane is: enough to feel like glass, never so much that text gets hard to read.
  static Color pane(ColorScheme scheme, {double light = 0.62, double dark = 0.52}) =>
      scheme.surface.withValues(alpha: scheme.brightness == Brightness.light ? light : dark);

  /// The thin bright edge of a pane.
  static Color edge(ColorScheme scheme) => scheme.brightness == Brightness.light
      ? Colors.white.withValues(alpha: 0.85)
      : Colors.white.withValues(alpha: 0.10);

  static ThemeData _build(Brightness brightness) {
    final base = ThemeData(colorSchemeSeed: seed, brightness: brightness, useMaterial3: true);
    final scheme = base.colorScheme;
    final isLight = brightness == Brightness.light;
    final edgeSide = BorderSide(color: edge(scheme));
    // What floats over content (dialogs, sheets, menus, the drawer) is solid: see-through, the text behind showed
    // through and made it hard to read (seen 2026-12-19). It keeps the glass edge and the round corners.
    final solid = isLight ? scheme.surfaceContainerLowest : scheme.surfaceContainerHigh;
    const cardShape = 18.0;
    const rounded = WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))));
    // Flat, rounded buttons: a shadow "glow" drew a heavy ring around the small tonal buttons (tried 2026-12-19).
    const flat = ButtonStyle(elevation: WidgetStatePropertyAll(0), shape: rounded);
    // A faint indigo edge: unseen on the dark-indigo main buttons, but it keeps the light "tonal" buttons (Inventory,
    // Categories...) from melting into the lavender background.
    final filled = flat.copyWith(
      side: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.disabled)
          ? null
          : BorderSide(color: isLight ? scheme.primary.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.08))),
    );

    return base.copyWith(
      // The page background is painted by GlassPageTransitionsBuilder (one per page), so Scaffolds stay see-through.
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: isLight ? lightPage : darkPage,
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {
          for (final platform in TargetPlatform.values)
            platform: GlassPageTransitionsBuilder(
              const PageTransitionsTheme().builders[platform] ?? const ZoomPageTransitionsBuilder(),
            ),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: pane(scheme, light: 0.62, dark: 0.45),
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        shape: Border(bottom: edgeSide),
      ),
      cardTheme: CardThemeData(
        color: pane(scheme),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardShape), side: edgeSide),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: solid,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: edgeSide),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: solid,
        modalBackgroundColor: solid,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          side: edgeSide,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: solid,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: edgeSide),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: solid,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: pane(scheme, light: 0.70, dark: 0.55),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      navigationRailTheme: NavigationRailThemeData(backgroundColor: pane(scheme, light: 0.55, dark: 0.40)),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: pane(scheme, light: 0.66, dark: 0.45),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.45)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(style: filled),
      elevatedButtonTheme: const ElevatedButtonThemeData(style: flat),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStatePropertyAll(pane(scheme, light: 0.5, dark: 0.3)),
          shape: rounded,
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: pane(scheme, light: 0.6, dark: 0.4),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.35)),
      ),
      listTileTheme: const ListTileThemeData(tileColor: Colors.transparent),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant.withValues(alpha: 0.6)),
    );
  }
}

/// Keeps the platform's own page animation, and gives every page the glass background of its own - so while one page
/// slides over another the two never show through each other.
class GlassPageTransitionsBuilder extends PageTransitionsBuilder {
  const GlassPageTransitionsBuilder(this.inner);

  final PageTransitionsBuilder inner;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      inner.buildTransitions(route, context, animation, secondaryAnimation, GlassBackground(child: child));
}

/// The soft indigo page background: a gentle diagonal wash with three large, very soft colour glows. Drawn from
/// gradients only (no picture file, no blur), cached by a RepaintBoundary, so it costs next to nothing.
class GlassBackground extends StatelessWidget {
  const GlassBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isLight = scheme.brightness == Brightness.light;
    Widget glow(Alignment at, Color color, double strength) => Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: at,
                radius: 0.9,
                colors: [color.withValues(alpha: strength), color.withValues(alpha: 0)],
              ),
            ),
          ),
        );
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: Stack(
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: isLight
                            ? const [Color(0xFFF4F5FD), GlassTheme.lightPage, Color(0xFFE6E8F8)]
                            : const [Color(0xFF0B0D1C), GlassTheme.darkPage, Color(0xFF0A0B18)],
                      ),
                    ),
                  ),
                ),
                glow(const Alignment(-0.9, -0.95), scheme.primary, isLight ? 0.28 : 0.34),
                glow(const Alignment(1.0, -0.2), const Color(0xFF7C83F5), isLight ? 0.24 : 0.24),
                glow(const Alignment(-0.2, 1.1), scheme.tertiary, isLight ? 0.16 : 0.18),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }
}
