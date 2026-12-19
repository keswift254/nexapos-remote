import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/glass_theme.dart';

/// Owner, 2026-12-19: "on windows I've noticed after the glass morphism design the app now is super laggy". The glass
/// background's four full-window gradients were drawn on every frame; now they are drawn once into a small picture
/// that every frame just shows. These tests hold the two promises of that change: the look is the same, and the
/// gradients are not drawn again while the screen changes.
void main() {
  Future<Uint8List> pixels(WidgetTester tester, void Function(Canvas canvas) paint, int width, int height) async {
    final bytes = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      paint(Canvas(recorder, Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble())));
      final picture = recorder.endRecording();
      final image = await picture.toImage(width, height);
      picture.dispose();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    return bytes!;
  }

  for (final dark in [false, true]) {
    testWidgets('the small picture, stretched to the window, looks the same as the gradients (${dark ? 'dark' : 'light'})',
        (tester) async {
      final scheme = (dark ? GlassTheme.dark() : GlassTheme.light()).colorScheme;
      const width = 960, height = 540;
      const full = Rect.fromLTWH(0, 0, 960, 540);
      final smallWidth = (width / GlassBackground.pictureScale).ceil();
      final smallHeight = (height / GlassBackground.pictureScale).ceil();
      final small = Rect.fromLTWH(0, 0, smallWidth.toDouble(), smallHeight.toDouble());

      final direct = await pixels(tester, (canvas) => GlassBackground.paintGradients(canvas, full, scheme), width, height);
      final smallImage = (await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        GlassBackground.paintGradients(Canvas(recorder, small), small, scheme);
        final picture = recorder.endRecording();
        final image = await picture.toImage(smallWidth, smallHeight);
        picture.dispose();
        return image;
      }))!;
      final stretched = await pixels(
        tester,
        (canvas) => canvas.drawImageRect(smallImage, small, full, Paint()..filterQuality = FilterQuality.low),
        width,
        height,
      );
      smallImage.dispose();

      var worst = 0, total = 0, over2 = 0;
      for (var i = 0; i < direct.length; i++) {
        final difference = (direct[i] - stretched[i]).abs();
        if (difference > worst) worst = difference;
        if (difference > 2) over2++;
        total += difference;
      }
      // ignore: avoid_print
      print('glass picture vs gradients (${dark ? 'dark' : 'light'}): largest difference $worst/255, average '
          '${(total / direct.length).toStringAsFixed(3)}, values off by more than 2: $over2 of ${direct.length}');
      // Out of 255 per colour: a few steps cannot be seen; the gradients themselves step by about that much.
      expect(worst, lessThanOrEqualTo(5), reason: 'largest colour difference anywhere');
      expect(total / direct.length, lessThan(0.6), reason: 'average colour difference');
      expect(over2 / direct.length, lessThan(0.01), reason: 'share of colour values off by more than 2');
    });
  }

  // Exactly one background (a MaterialApp page would get a second one from the theme's page builder).
  Widget app(ThemeData theme, [String text = 'Dashboard']) => Theme(
        data: theme,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: GlassBackground(child: Center(child: Text(text))),
        ),
      );

  Future<void> letThePictureArrive(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
  }

  testWidgets('the background shows the picture once it is made, and keeps that same picture while the screen changes',
      (tester) async {
    await tester.pumpWidget(app(GlassTheme.light()));
    // Until the picture is ready, the gradients are drawn directly: the page is never blank.
    expect(find.byKey(const Key('glass-background-live')), findsOneWidget);

    await letThePictureArrive(tester);
    expect(find.byKey(const Key('glass-background-picture')), findsOneWidget);
    expect(find.byKey(const Key('glass-background-live')), findsNothing);
    final picture = tester.widget<RawImage>(find.byKey(const Key('glass-background-picture'))).image;
    expect(picture, isNotNull);
    expect(picture!.width, (800 / GlassBackground.pictureScale).ceil());
    expect(picture.height, (600 / GlassBackground.pictureScale).ceil());

    // The screen changes (new text, a repaint): the same picture is shown, nothing is drawn again.
    await tester.pumpWidget(app(GlassTheme.light(), 'Inventory'));
    await letThePictureArrive(tester);
    expect(find.text('Inventory'), findsOneWidget);
    expect(identical(tester.widget<RawImage>(find.byKey(const Key('glass-background-picture'))).image, picture), isTrue);
  });

  testWidgets('dark mode and a new window size each get their own picture, never a wrong one in between',
      (tester) async {
    await tester.pumpWidget(app(GlassTheme.light()));
    await letThePictureArrive(tester);
    final light = tester.widget<RawImage>(find.byKey(const Key('glass-background-picture'))).image;

    await tester.pumpWidget(app(GlassTheme.dark()));
    // The light picture is not shown on the dark page while the dark one is made.
    expect(find.byKey(const Key('glass-background-picture')), findsNothing);
    expect(find.byKey(const Key('glass-background-live')), findsOneWidget);
    await letThePictureArrive(tester);
    final dark = tester.widget<RawImage>(find.byKey(const Key('glass-background-picture'))).image;
    expect(identical(dark, light), isFalse);

    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pump();
    await letThePictureArrive(tester);
    final big = tester.widget<RawImage>(find.byKey(const Key('glass-background-picture'))).image!;
    expect(big.width, (1920 / GlassBackground.pictureScale).ceil());
    expect(big.height, (1080 / GlassBackground.pictureScale).ceil());
  });
}
