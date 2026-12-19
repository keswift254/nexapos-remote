import 'dart:ui' as ui;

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
/// are see-through tints over a soft background that is made once into a small picture (see [GlassBackground]), so
/// screens open and scroll as fast as on a plain colour.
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

/// The soft indigo page background: a gentle diagonal wash with three large, very soft colour glows.
///
/// Speed (owner, 2026-12-19: "after the glass morphism design the app now is super laggy" on Windows): drawing the four
/// full-window gradients on every frame doubled the cost of each frame - measured on the shop's Windows PC (Intel HD
/// Graphics, 1920x1080) scrolling a long list: 181 ms a frame on a plain colour, 335 ms with the live gradients. So
/// they are now drawn ONCE, into a small picture (a quarter of the window's size - the gradients are so smooth that
/// stretching it back up looks the same), and every frame just shows that picture: 183 ms, the plain-colour cost.
/// A new picture is made only when the window changes size or light/dark mode changes. Until the picture is ready (a
/// frame or two), or if it ever cannot be made, the gradients are drawn directly as before - the look never changes.
class GlassBackground extends StatefulWidget {
  const GlassBackground({super.key, required this.child});

  final Widget child;

  /// How much smaller than the window the picture is made.
  static const pictureScale = 4.0;

  /// Paints the background's gradients over [rect]. Everything is relative to [rect], so the same call paints the
  /// small picture and the full-size fallback alike.
  static void paintGradients(Canvas canvas, Rect rect, ColorScheme scheme) {
    final isLight = scheme.brightness == Brightness.light;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isLight
              ? const [Color(0xFFF4F5FD), GlassTheme.lightPage, Color(0xFFE6E8F8)]
              : const [Color(0xFF0B0D1C), GlassTheme.darkPage, Color(0xFF0A0B18)],
        ).createShader(rect),
    );
    void glow(Alignment at, Color color, double strength) => canvas.drawRect(
          rect,
          Paint()
            ..shader = RadialGradient(
              center: at,
              radius: 0.9,
              colors: [color.withValues(alpha: strength), color.withValues(alpha: 0)],
            ).createShader(rect),
        );
    glow(const Alignment(-0.9, -0.95), scheme.primary, isLight ? 0.28 : 0.34);
    glow(const Alignment(1.0, -0.2), const Color(0xFF7C83F5), isLight ? 0.24 : 0.24);
    glow(const Alignment(-0.2, 1.1), scheme.tertiary, isLight ? 0.16 : 0.18);
  }

  @override
  State<GlassBackground> createState() => _GlassBackgroundState();
}

class _GlassBackgroundState extends State<GlassBackground> {
  /// The finished picture (it may be for the previous size for a frame or two while a new one is made).
  ui.Image? _picture;
  Object? _pictureFor;
  Object? _making;
  bool _cannotMake = false;

  @override
  void dispose() {
    _picture?.dispose();
    _picture = null;
    super.dispose();
  }

  void _makePicture(Size size, ColorScheme scheme) {
    final key = (size, scheme);
    if (_cannotMake || key == _pictureFor || key == _making) return;
    _making = key;
    final width = (size.width / GlassBackground.pictureScale).ceil().clamp(1, 2048);
    final height = (size.height / GlassBackground.pictureScale).ceil().clamp(1, 2048);
    final rect = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    final recorder = ui.PictureRecorder();
    GlassBackground.paintGradients(Canvas(recorder, rect), rect, scheme);
    final recording = recorder.endRecording();
    recording.toImage(width, height).then(
      (image) {
        recording.dispose();
        if (!mounted || _making != key) {
          image.dispose();
          return;
        }
        setState(() {
          _picture?.dispose();
          _picture = image;
          _pictureFor = key;
          _making = null;
        });
      },
      onError: (Object _) {
        recording.dispose();
        if (!mounted) return;
        // Keep drawing the gradients directly (the look of 2.1.12 - 2.1.14), and do not try again.
        setState(() {
          _cannotMake = true;
          _making = null;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: LayoutBuilder(
              builder: (context, box) {
                final size = box.biggest;
                if (!size.isFinite || size.isEmpty) return const SizedBox.shrink();
                _makePicture(size, scheme);
                final picture = _picture;
                if (picture != null && !_cannotMake && (_pictureFor as (Size, ColorScheme)).$2 == scheme) {
                  return RawImage(
                    key: const Key('glass-background-picture'),
                    image: picture,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.low,
                  );
                }
                return CustomPaint(key: const Key('glass-background-live'), painter: _GlassGradientsPainter(scheme));
              },
            ),
          ),
        ),
        widget.child,
      ],
    );
  }
}

/// The background drawn directly (only until the picture is ready, or if it cannot be made).
class _GlassGradientsPainter extends CustomPainter {
  const _GlassGradientsPainter(this.scheme);

  final ColorScheme scheme;

  @override
  void paint(Canvas canvas, Size size) => GlassBackground.paintGradients(canvas, Offset.zero & size, scheme);

  @override
  bool shouldRepaint(_GlassGradientsPainter oldDelegate) => oldDelegate.scheme != scheme;
}
