import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

/// How a line of the printed receipt looks.
enum ReceiptLineStyle {
  /// An ordinary line.
  normal,

  /// An ordinary-size line that stands out, in bold: the column labels, the shop's payment details, a TOTAL too long
  /// to print big.
  heading,

  /// The shop name and REFUND, printed big and bold.
  title,

  /// TOTAL, printed bigger than the rest, and bold.
  total,

  /// A dashed line across the paper.
  rule,
}

/// One line of the printed receipt, already laid out for the paper: a [ReceiptLineStyle.normal] or
/// [ReceiptLineStyle.heading] line holds at most [ReceiptPrintLayout.chars] characters, a title at most
/// [ReceiptPrintLayout.titleChars] and a TOTAL at most [ReceiptPrintLayout.totalChars].
class ReceiptPrintLine {
  const ReceiptPrintLine(this.text, {this.style = ReceiptLineStyle.normal, this.centered = false, this.shrunk = false});

  final String text;
  final ReceiptLineStyle style;
  final bool centered;

  /// Longer than its style's line: drawn that much smaller, so a receipt number or a shop name is not broken
  /// (only on a picture receipt, [ReceiptPrintLayout.canShrink]).
  final bool shrunk;

  @override
  String toString() => text;
}

/// How many characters fit on a line of the paper.
class ReceiptPrintLayout {
  const ReceiptPrintLayout({
    required this.paperDots,
    required this.chars,
    required this.titleChars,
    required this.totalChars,
    required this.canShrink,
  });

  /// The printable width in printer dots (203 dots to the inch): 384 on 58 mm paper, 576 on 80 mm.
  final int paperDots;

  /// Characters on an ordinary line.
  final int chars;

  /// Characters on a line of the big shop name / REFUND.
  final int titleChars;

  /// Characters on the TOTAL line.
  final int totalChars;

  /// Whether a line can be drawn smaller to fit ([ReceiptPrintLine.shrunk]) - on a picture receipt, not in the
  /// printer's own letters.
  final bool canShrink;

  /// How much longer than its line a word or a shop name may be and still be drawn smaller rather than broken.
  static const shrinkSlack = 1.25;

  /// The receipt drawn as pictures (2.1.11): 22 characters to a line on 58 mm paper, 33 on 80 mm - letters about one
  /// and a half times the printer's own, at their natural shape (owner, 2026-12-13: double-height printer letters
  /// came out blurry and stretched). The shop name about 1.5 times bigger again, TOTAL about 1.3 times.
  static ReceiptPrintLayout picture(int paperWidthMm) => paperWidthMm <= 58
      ? const ReceiptPrintLayout(paperDots: 384, chars: 22, titleChars: 14, totalChars: 16, canShrink: true)
      : const ReceiptPrintLayout(paperDots: 576, chars: 33, titleChars: 22, totalChars: 25, canShrink: true);

  /// The receipt in the printer's own font A, normal size (if the pictures can't be drawn): 32 characters to a line on
  /// 58 mm paper, 48 on 80 mm; the shop name and TOTAL double width, so half that.
  static ReceiptPrintLayout text(int paperWidthMm) => paperWidthMm <= 58
      ? const ReceiptPrintLayout(paperDots: 384, chars: 32, titleChars: 16, totalChars: 16, canShrink: false)
      : const ReceiptPrintLayout(paperDots: 576, chars: 48, titleChars: 24, totalChars: 24, canShrink: false);
}

/// The receipt's two fonts: regular for most lines, bold for the shop name, the column labels, the shop's payment
/// details and TOTAL (owner, 2026-12-13: "don't make everything bold").
const receiptFontFamily = 'NexaPOS Receipt Mono';
const receiptBoldFontFamily = 'NexaPOS Receipt Mono Bold';
const receiptFontAsset = 'assets/fonts/RobotoMono-Regular.ttf';
const receiptBoldFontAsset = 'assets/fonts/RobotoMono-Bold.ttf';

/// Whether a line of [style] is drawn bold.
bool receiptLineIsBold(ReceiptLineStyle style) => style != ReceiptLineStyle.normal;

/// The letters are drawn this much narrower than the font's own shape: Roboto Mono is a wide font, and slightly
/// narrower letters let a line hold 22 / 33 characters at a bigger size. Mild enough to look natural (2.1.10's
/// double-height letters were twice as tall as wide).
const receiptLetterNarrowing = 0.85;

/// Line spacing, in multiples of the font size.
const receiptLineHeight = 1.12;

const _ruleBand = 16; // the height of a dashed line's strip, in dots
const _dash = 8;
const _dashGap = 6;
const _dashThickness = 3;

Future<void>? _fontLoading;

/// Loads the receipt fonts from the app's own files, once.
Future<void> ensureReceiptFont() => _fontLoading ??= () async {
      try {
        await (FontLoader(receiptFontFamily)..addFont(rootBundle.load(receiptFontAsset))).load();
        await (FontLoader(receiptBoldFontFamily)..addFont(rootBundle.load(receiptBoldFontAsset))).load();
      } catch (_) {
        _fontLoading = null; // try again next time
        rethrow;
      }
    }();

ui.Paragraph _paragraph(String text, double fontSize, double width, {bool centered = false, bool bold = false}) {
  final family = bold ? receiptBoldFontFamily : receiptFontFamily;
  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(
      fontFamily: family,
      fontSize: fontSize,
      height: receiptLineHeight,
      textAlign: centered ? ui.TextAlign.center : ui.TextAlign.left,
    ),
  )
    ..pushStyle(
      ui.TextStyle(
        color: const ui.Color(0xFF000000),
        fontFamily: family,
        fontSize: fontSize,
        height: receiptLineHeight,
        leadingDistribution: ui.TextLeadingDistribution.even,
      ),
    )
    ..addText(text);
  return builder.build()..layout(ui.ParagraphConstraints(width: width));
}

/// The width of one character of the receipt fonts, as a fraction of the font size (0.6 for Roboto Mono, regular and
/// bold alike). Throws if a font is not monospaced or the two differ - i.e. a receipt font did not load and another
/// font stands in - since the columns of numbers would then not line up.
double receiptFontAdvance() {
  double width(String text, bool bold) => _paragraph(text, 100, 100000, bold: bold).maxIntrinsicWidth;
  final widths = [
    for (final bold in [false, true]) ...[width('MMMMMMMMMM', bold), width('iiiiiiiiii', bold)],
  ];
  if (widths.first <= 0 || widths.any((w) => (w - widths.first).abs() > 0.5)) {
    throw StateError('The receipt fonts are not loaded (widths: $widths).');
  }
  return widths.first / 1000;
}

/// The font size, in dots, that fits [chars] characters across [layout]'s paper.
double receiptFontSize(ReceiptPrintLayout layout, int chars, double advance) =>
    layout.paperDots / chars / (advance * receiptLetterNarrowing) * 0.99;

/// [lines] drawn in the receipt font (bold where [receiptLineIsBold]), one picture per line, each [ReceiptPrintLayout.paperDots] wide (2.1.11).
/// Black and white only, as a thermal printer prints. Throws if a line would not fit on one line of the paper.
Future<List<img.Image>> drawReceiptLines(List<ReceiptPrintLine> lines, ReceiptPrintLayout layout) async {
  await ensureReceiptFont();
  final advance = receiptFontAdvance();
  final width = layout.paperDots;
  final drawWidth = width / receiptLetterNarrowing;
  double sizeOf(ReceiptPrintLine line) {
    final chars = switch (line.style) {
      ReceiptLineStyle.title => layout.titleChars,
      ReceiptLineStyle.total => layout.totalChars,
      _ => layout.chars,
    };
    return receiptFontSize(layout, line.shrunk && line.text.length > chars ? line.text.length : chars, advance);
  }

  final paragraphs = <ui.Paragraph?>[];
  final heights = <int>[];
  for (final line in lines) {
    if (line.style == ReceiptLineStyle.rule) {
      paragraphs.add(null);
      heights.add(_ruleBand);
      continue;
    }
    final size = sizeOf(line);
    final paragraph = _paragraph(
      line.text.isEmpty ? ' ' : line.text,
      size,
      drawWidth,
      centered: line.centered,
      bold: receiptLineIsBold(line.style),
    );
    if (paragraph.computeLineMetrics().length != 1) {
      throw StateError('"${line.text}" does not fit on one receipt line.');
    }
    paragraphs.add(paragraph);
    heights.add(paragraph.height.ceil());
  }
  final total = heights.fold(0, (a, b) => a + b);
  if (total == 0) return const [];

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final black = ui.Paint()..color = const ui.Color(0xFF000000);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), total.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  var y = 0;
  for (var i = 0; i < lines.length; i++) {
    final paragraph = paragraphs[i];
    if (paragraph == null) {
      final top = y + (_ruleBand - _dashThickness) ~/ 2;
      for (var x = 0; x < width; x += _dash + _dashGap) {
        canvas.drawRect(
          ui.Rect.fromLTWH(x.toDouble(), top.toDouble(), _dash.toDouble(), _dashThickness.toDouble()),
          black,
        );
      }
    } else {
      canvas
        ..save()
        ..translate(0, y.toDouble())
        ..scale(receiptLetterNarrowing, 1)
        ..drawParagraph(paragraph, ui.Offset.zero)
        ..restore();
    }
    y += heights[i];
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, total);
  picture.dispose();
  final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  if (rgba == null) throw StateError('The receipt picture could not be read.');
  final whole = img.Image.fromBytes(
    width: width,
    height: total,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  final out = <img.Image>[];
  y = 0;
  for (final height in heights) {
    out.add(img.copyCrop(whole, x: 0, y: y, width: width, height: height));
    y += height;
  }
  return out;
}
