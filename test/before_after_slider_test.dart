import 'dart:math';
import 'dart:typed_data';
import 'package:color_by_number/models/artwork.dart';
import 'package:color_by_number/screens/game_screen.dart';
import 'package:color_by_number/screens/home_screen.dart';
import 'package:color_by_number/screens/image_prepare_screen.dart';
import 'package:color_by_number/services/image_converter_service.dart';
import 'package:color_by_number/widgets/before_after_grid_slider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _makeSyntheticPortraitBytes() {
  final portrait = img.Image(width: 120, height: 160, numChannels: 4);
  for (int y = 0; y < 160; y++) {
    for (int x = 0; x < 120; x++) {
      final r = (45 + 160 * (x / 119) + 20 * sin(y * 0.08)).round().clamp(0, 255);
      final g = (55 + 140 * (y / 159) + 20 * cos(x * 0.08)).round().clamp(0, 255);
      final b = (75 + 120 * (1 - x / 119)).round().clamp(0, 255);
      portrait.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  return Uint8List.fromList(img.encodePng(portrait));
}

Artwork _makeOneColorArtwork({Uint8List? originalImageBytes}) {
  return Artwork(
    id: 'test_complete_slider',
    title: 'Test Heart',
    category: 'Love & Cute',
    width: 4,
    height: 4,
    colors: const [
      PixelColor(id: 1, color: Colors.red, name: 'Red'),
    ],
    grid: const [
      [1, 1, 1, 1],
      [1, 1, 1, 1],
      [1, 1, 1, 1],
      [1, 1, 1, 1],
    ],
    isCustom: originalImageBytes != null,
    originalImageBytes: originalImageBytes,
  );
}

class _BuildCounterWidget extends StatefulWidget {
  final VoidCallback onBuild;
  const _BuildCounterWidget({required this.onBuild});

  @override
  State<_BuildCounterWidget> createState() => _BuildCounterWidgetState();
}

class _BuildCounterWidgetState extends State<_BuildCounterWidget> {
  @override
  Widget build(BuildContext context) {
    widget.onBuild();
    return Container(color: Colors.teal);
  }
}

void main() {
  group('BeforeAfterGridSlider', () {
    testWidgets('drags horizontally without rebuilding afterWidget and disposes cleanly', (
      WidgetTester tester,
    ) async {
      double? latestSplit;
      int afterBuildCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 240,
                height: 240,
                child: BeforeAfterGridSlider(
                  beforeWidget: Container(color: Colors.amber),
                  afterWidget: _BuildCounterWidget(
                    onBuild: () => afterBuildCount++,
                  ),
                  initialSplit: 0.5,
                  autoSweepOnMount: true,
                  loopSweep: true,
                  beforeLabel: 'Original',
                  afterLabel: 'Colored',
                  onSplitChanged: (v) => latestSplit = v,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Original'), findsOneWidget);
      expect(find.text('Colored'), findsOneWidget);
      expect(afterBuildCount, 1);

      // Drag right from center to stop loop sweep and move divider
      final sliderFinder = find.byType(BeforeAfterGridSlider);
      await tester.drag(sliderFinder, const Offset(60, 0));
      await tester.pump();

      expect(latestSplit, isNotNull);
      expect(latestSplit!, greaterThan(0.65));
      expect(afterBuildCount, 1);

      // Verify clean disposal while loop sweep was interrupted
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Original image persistence & screen integrations', () {
    test('convertImageToArtwork stores originalImageBytes and preserves via JSON', () async {
      final bytes = _makeSyntheticPortraitBytes();
      final art = await ImageConverterService.convertImageToArtwork(
        bytes: bytes,
        title: 'Portrait Compare',
        targetResolution: 32,
        maxColors: 12,
      );

      expect(art.originalImageBytes, isNotNull);
      expect(art.originalImageBytes!.isNotEmpty, isTrue);

      final roundTrip = Artwork.fromJson(art.toJson());
      expect(roundTrip.originalImageBytes, isNotNull);
      expect(roundTrip.originalImageBytes!.length, art.originalImageBytes!.length);
    });

    testWidgets('HomeScreen shows clean gallery cards without BeforeAfterGridSlider', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
      for (int i = 0; i < 40; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
        if (find.text('All Artworks (60)').evaluate().isNotEmpty) break;
      }
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('All Artworks (60)'), findsOneWidget);
      expect(find.text('Paint by Numbers Easily'), findsOneWidget);
      expect(find.text('Numbered'), findsOneWidget);
      expect(find.text('Colored!'), findsOneWidget);
      expect(find.text('Upload Photo'), findsNothing);
      expect(find.byType(BeforeAfterGridSlider), findsNothing);
      expect(find.byIcon(Icons.compare_rounded), findsNothing);
    });

    testWidgets('ImagePrepareScreen shows interactive BeforeAfterGridSlider in Preview mode', (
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

      await tester.tap(find.text('Preview'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(BeforeAfterGridSlider), findsOneWidget);
      expect(find.text('Original'), findsOneWidget);
      expect(find.text('Grid'), findsOneWidget);
    });

    testWidgets('GameScreen shows manual Empty vs Colored BeforeAfterGridSlider for gallery artworks and View Pixels on left corner', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final artwork = _makeOneColorArtwork();

      await tester.pumpWidget(
        MaterialApp(
          home: GameScreen(artwork: artwork),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Slider is not shown while coloring is incomplete
      expect(find.byType(BeforeAfterGridSlider), findsNothing);

      // Complete all 16 cells using the 6-cell magic wand button (3 taps)
      for (int i = 0; i < 3; i++) {
        await tester.tap(find.byIcon(Icons.auto_fix_high));
        await tester.pump();
      }
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 120)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.text('🎉 Fantastic! 🎉'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      // Tapping Cancel dismisses popup and opens manual Empty vs Colored slider
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('🎉 Fantastic! 🎉'), findsNothing);
      final sliderFinder = find.byType(BeforeAfterGridSlider);
      expect(sliderFinder, findsOneWidget);
      final sliderWidget = tester.widget<BeforeAfterGridSlider>(sliderFinder);
      expect(sliderWidget.autoSweepOnMount, isFalse);
      expect(sliderWidget.loopSweep, isFalse);

      expect(find.text('Drag Slider to Fill Color'), findsOneWidget);
      expect(find.text('Empty'), findsOneWidget);
      expect(find.text('Colored'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('View Pixels')).dx,
        lessThan(tester.getTopLeft(find.text('Drag Slider to Fill Color')).dx),
      );

      // Toggling back to View Pixels restores grid + Slide Compare button
      await tester.tap(find.text('View Pixels'));
      await tester.pump();
      expect(find.byType(BeforeAfterGridSlider), findsNothing);
      expect(find.text('Slide Compare'), findsOneWidget);
    });

    testWidgets('GameScreen omits slide bar animation on uploaded custom images after Cancel', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final originalBytes = _makeSyntheticPortraitBytes();
      final customArtwork = _makeOneColorArtwork(originalImageBytes: originalBytes);

      await tester.pumpWidget(
        MaterialApp(
          home: GameScreen(artwork: customArtwork),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      for (int i = 0; i < 3; i++) {
        await tester.tap(find.byIcon(Icons.auto_fix_high));
        await tester.pump();
      }
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 120)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(BeforeAfterGridSlider), findsNothing);
      expect(find.text('Drag Slider to Fill Color'), findsNothing);
      expect(find.text('Slide Compare'), findsNothing);
      expect(find.text('View Pixels'), findsNothing);
    });
  });
}
