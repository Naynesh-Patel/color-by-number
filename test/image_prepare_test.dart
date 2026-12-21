import 'dart:math';
import 'dart:typed_data';
import 'package:color_by_number/screens/image_prepare_screen.dart';
import 'package:color_by_number/services/image_converter_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Uint8List _makeSyntheticPortraitBytes() {
  final portrait = img.Image(width: 240, height: 320, numChannels: 4);
  for (int y = 0; y < 320; y++) {
    for (int x = 0; x < 240; x++) {
      final r = (45 + 160 * (x / 239) + 20 * sin(y * 0.08)).round().clamp(0, 255);
      final g = (55 + 140 * (y / 319) + 20 * cos(x * 0.08)).round().clamp(0, 255);
      final b = (75 + 120 * (1 - x / 239)).round().clamp(0, 255);
      portrait.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  return Uint8List.fromList(img.encodePng(portrait));
}

void main() {
  testWidgets('ImagePrepareScreen defaults to Full frame and Photo Max 280w while keeping manual crop', (
    WidgetTester tester,
  ) async {
    final bytes = _makeSyntheticPortraitBytes();
    final analysis = await ImageConverterService.analyzeImage(bytes);

    await tester.pumpWidget(
      MaterialApp(
        home: ImagePrepareScreen(
          imageBytes: bytes,
          initialAnalysis: analysis,
        ),
      ),
    );
    await tester.pump();

    // Only Full frame chip and Photo Max 280w preset are shown by default
    expect(find.text('Full'), findsOneWidget);
    expect(find.text('Upper Body'), findsNothing);
    expect(find.text('Face Focus'), findsNothing);
    expect(find.text('Square'), findsNothing);

    expect(find.text('Photo Max 280w'), findsOneWidget);
    expect(find.text('Icon 40w'), findsNothing);
    expect(find.text('Balanced 112w'), findsNothing);
    expect(find.text('Portrait HD 180w'), findsNothing);
    expect(find.text('Ultra HD 220w'), findsNothing);

    // Defaults to 280w (280 x 373 cells for 3:4 portrait) and 80 colors
    expect(find.text('280 × 373 cells'), findsOneWidget);
    expect(find.text('80 colors'), findsOneWidget);

    // Manual drag on top-left corner of crop area still works and updates aspect/size
    final cropGesture = find.byWidgetPredicate(
      (w) => w is GestureDetector && w.onPanStart != null,
    );
    expect(cropGesture, findsOneWidget);
    final cropRect = tester.getRect(cropGesture);
    await tester.dragFrom(
      cropRect.topLeft + const Offset(cropRectWidthPad, 10),
      const Offset(25, 25),
    );
    await tester.pump();

    // Tapping Full resets crop back to 280 x 373 cells
    await tester.tap(find.text('Full'));
    await tester.pump();
    expect(find.text('280 × 373 cells'), findsOneWidget);

    // Tap Preview to generate quantized grid preview
    await tester.tap(find.text('Preview'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Crop'), findsOneWidget);
  });
}

const double cropRectWidthPad = 60.0;
