import 'package:color_by_number/models/artwork.dart';
import 'package:color_by_number/painters/pixel_art_painter.dart';
import 'package:color_by_number/screens/game_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Artwork _buildTestArtwork({
  String id = 'test_art_1',
  String title = 'Test Grid',
}) {
  return Artwork(
    id: id,
    title: title,
    category: 'Test',
    width: 4,
    height: 4,
    colors: const [
      PixelColor(id: 1, color: Color(0xFFE53935), name: 'Red'),
      PixelColor(id: 2, color: Color(0xFF1E88E5), name: 'Blue'),
    ],
    grid: const [
      [1, 1, 2, 2],
      [1, 2, 2, 2],
      [0, 2, 1, 1],
      [0, 0, 1, 2],
    ],
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Artwork cell model & fill logic', () {
    test('tracks targetColorIndex, isFilled, counts, and resetProgress accurately', () {
      final art = _buildTestArtwork();

      // Transparent cells (0) start filled; paintable cells start unfilled
      expect(art.targetColorAt(0, 2), 0);
      expect(art.isCellFilled(0, 2), isTrue);
      expect(art.targetColorAt(0, 0), 1);
      expect(art.isCellFilled(0, 0), isFalse);

      expect(art.totalPaintablePixels, 13);
      expect(art.coloredPixelsCount, 0);
      expect(art.getRemainingCountForColor(1), 6);
      expect(art.getRemainingCountForColor(2), 7);

      // Non-matching fill fails without modifying state
      expect(art.tryFillCell(0, 0, 2), isFalse);
      expect(art.isCellFilled(0, 0), isFalse);
      expect(art.coloredPixelsCount, 0);

      // Matching fill succeeds and updates progress/counts
      expect(art.tryFillCell(0, 0, 1), isTrue);
      expect(art.isCellFilled(0, 0), isTrue);
      expect(art.coloredPixelsCount, 1);
      expect(art.getRemainingCountForColor(1), 5);
      expect(art.progress, closeTo(1 / 13, 1e-6));

      // Reset clears all paintable cells back to unfilled
      art.resetProgress();
      expect(art.coloredPixelsCount, 0);
      expect(art.progress, 0.0);
      expect(art.isCellFilled(0, 0), isFalse);
      expect(art.isCellFilled(0, 2), isTrue);
    });

    test('floodFillRegion fills only connected matching component without bleeding', () {
      final art = _buildTestArtwork();

      // Connected component of color 2 starting at (2, 0) has 5 cells:
      // (2,0), (3,0), (1,1), (2,1), (3,1), (1,2) -> wait: 6 cells!
      // (3,3) is also color 2, separated by color 1 at (2,2),(3,2),(2,3).
      final filled = art.floodFillRegion(2, 0, 2);
      expect(filled.length, 6);
      expect(art.isCellFilled(3, 3), isFalse); // Disconnected island untouched
      expect(art.isCellFilled(0, 0), isFalse); // Color 1 untouched
      expect(art.getRemainingCountForColor(2), 1);
    });
  });

  group('GameScreen coloring, wrong-tap feedback, and state reset', () {
    testWidgets('paints matching cell, rejects wrong color, flood-fills, and resets on new artwork', (
      WidgetTester tester,
    ) async {
      final art1 = _buildTestArtwork(id: 'art_1', title: 'First Art');

      await tester.pumpWidget(
        MaterialApp(
          home: GameScreen(artwork: art1),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('First Art'), findsOneWidget);
      expect(find.text('4×4 • 2 colors'), findsNothing);
      expect(find.text('0/13 cells'), findsNothing);
      expect(find.text('Move'), findsNothing);
      expect(find.text('Paint'), findsOneWidget);
      expect(find.text('Fill'), findsOneWidget);
      expect(find.text('0%'), findsOneWidget);

      // Selected color defaults to #1. Locate the CustomPaint canvas.
      final paintFinder = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.size == const Size(104, 104),
      );
      expect(paintFinder, findsOneWidget);

      // Tap cell (0,0) which is color #1 (matches selected #1)
      final topLeft = tester.getTopLeft(paintFinder);
      final bottomRight = tester.getBottomRight(paintFinder);
      final cellW = (bottomRight.dx - topLeft.dx) / 4.0;
      final cellH = (bottomRight.dy - topLeft.dy) / 4.0;

      await tester.tapAt(topLeft + Offset(cellW * 0.5, cellH * 0.5));
      await tester.pump();

      expect(art1.isCellFilled(0, 0), isTrue);
      expect(art1.coloredPixelsCount, 1);
      expect(find.text('7%'), findsOneWidget);

      // Tap cell (2,0) which is color #2 (mismatch while #1 is selected)
      await tester.tapAt(topLeft + Offset(cellW * 2.5, cellH * 0.5));
      await tester.pump();

      expect(art1.isCellFilled(2, 0), isFalse);
      expect(find.text('That cell is #2 (selected #1)'), findsOneWidget);

      // Switch to #2 via the feedback pill quick action "Use #2"
      await tester.tap(find.text('Use #2'));
      await tester.pump();

      // Switch to Fill mode and tap cell (2,0) to flood-fill connected #2 region
      await tester.tap(find.text('Fill'));
      await tester.pump();
      await tester.tapAt(topLeft + Offset(cellW * 2.5, cellH * 0.5));
      await tester.pump();

      expect(art1.getRemainingCountForColor(2), 1);
      expect(art1.coloredPixelsCount, 7);
      expect(find.text('53%'), findsOneWidget);

      // Test zoom controls (+ and Fit) on InteractiveViewer
      expect(find.byIcon(Icons.add), findsOneWidget);
      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.center_focus_strong));
      await tester.pump();

      // Test drag-to-color across matching #1 cells in Paint mode
      await tester.tap(find.text('Paint'));
      await tester.pump();
      // Select #1 via palette bar (first '1' text is swatch #1; last '1' is #2's remaining count)
      await tester.tap(find.text('1').first);
      await tester.pump();
      final dragStart = tester.getTopLeft(paintFinder);
      final dragEnd = tester.getBottomRight(paintFinder);
      final dCellW = (dragEnd.dx - dragStart.dx) / 4.0;
      final dCellH = (dragEnd.dy - dragStart.dy) / 4.0;
      await tester.dragFrom(
        dragStart + Offset(dCellW * 2.5, dCellH * 2.5),
        Offset(dCellW * 1.0, 0),
      );
      await tester.pump();
      expect(art1.isCellFilled(2, 2), isTrue);
      expect(art1.isCellFilled(3, 2), isTrue);
      expect(art1.coloredPixelsCount, 9);
      expect(find.text('69%'), findsOneWidget);

      // Replace widget with a brand new artwork and verify clean state reset
      final art2 = Artwork(
        id: 'art_2',
        title: 'Second Art',
        category: 'Test',
        width: 3,
        height: 3,
        colors: const [
          PixelColor(id: 1, color: Color(0xFF43A047), name: 'Green'),
        ],
        grid: const [
          [1, 1, 1],
          [1, 1, 1],
          [1, 1, 1],
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: GameScreen(artwork: art2),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Second Art'), findsOneWidget);
      expect(find.text('0/9 cells'), findsNothing);
      expect(find.text('0%'), findsOneWidget);
      expect(find.text('That cell is #2 (selected #1)'), findsNothing);
    });

    testWidgets('high-res 128x171 canvas renders full page at fit zoom (never clipped to corner)', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final bigArt = Artwork(
        id: 'big_portrait',
        title: 'Big Portrait',
        category: 'Custom',
        width: 128,
        height: 171,
        colors: const [
          PixelColor(id: 1, color: Color(0xFFE53935), name: 'Red'),
          PixelColor(id: 2, color: Color(0xFF1E88E5), name: 'Blue'),
        ],
        grid: List.generate(
          171,
          (y) => List.generate(128, (x) => (x + y) % 2 == 0 ? 1 : 2),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: GameScreen(artwork: bigArt),
        ),
      );
      await tester.pump();

      final customPaint = tester.widget<CustomPaint>(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is PixelArtPainter,
        ),
      );
      final painter = customPaint.painter as PixelArtPainter;
      final matrix = painter.transformationController!.value;
      final scale = PixelArtPainter.extract2DScale(matrix);

      // Fit scale must be ~0.21 (< 1.0), not masked by Z=1.0
      expect(scale, lessThan(0.5));
      expect(matrix.storage[10], closeTo(scale, 1e-6));

      // Visible rect must cover the ENTIRE canvas (0..maxW, 0..maxH)
      final maxW = bigArt.width * painter.cellSize;
      final maxH = bigArt.height * painter.cellSize;
      final visible = painter.computeVisibleRect(bigArt.width, bigArt.height);
      expect(visible.left, 0.0);
      expect(visible.top, 0.0);
      expect(visible.right, closeTo(maxW, 1e-6));
      expect(visible.bottom, closeTo(maxH, 1e-6));

      // Magic wand fills 6 cells of color #1 per tap cleanly across the grid
      await tester.tap(find.byIcon(Icons.auto_fix_high));
      await tester.pump();
      expect(bigArt.coloredPixelsCount, 6);
      expect(bigArt.getRemainingCountForColor(2), greaterThan(0));

      // Zoom In scales smoothly from ~0.21 (does not jump above 1.0)
      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
      final zoomedScale =
          PixelArtPainter.extract2DScale(painter.transformationController!.value);
      expect(zoomedScale, closeTo(scale * 1.45, 0.01));

      // Verify completion dialog Back to Gallery + Cancel buttons
      final miniArt = Artwork(
        id: 'mini_complete',
        title: 'Mini Complete',
        category: 'Custom',
        width: 2,
        height: 2,
        colors: const [PixelColor(id: 1, color: Color(0xFFE53935), name: 'Red')],
        grid: const [
          [1, 1],
          [1, 1],
        ],
      );
      await tester.pumpWidget(MaterialApp(home: GameScreen(artwork: miniArt)));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.auto_fix_high));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 120)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('Back to Gallery'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      // Tapping Cancel dismisses the dialog and keeps the colored artwork visible
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Back to Gallery'), findsNothing);
      expect(find.text('Mini Complete'), findsOneWidget);
      expect(miniArt.isCompleted, isTrue);
    });

    testWidgets('header renders cleanly without overflow on narrow 360dp phone with 220x235 grid', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final denseArt = Artwork(
        id: 'dense_phone',
        title: 'My Photo Art',
        category: 'Custom',
        width: 220,
        height: 235,
        colors: const [PixelColor(id: 1, color: Colors.red)],
        grid: List.generate(235, (_) => List.filled(220, 1)),
      );

      await tester.pumpWidget(MaterialApp(home: GameScreen(artwork: denseArt)));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('220×235 • 1 colors'), findsNothing);
      expect(find.text('0/51700 cells'), findsNothing);
      expect(find.text('Move'), findsNothing);
      expect(find.text('0%'), findsOneWidget);
    });
  });
}
