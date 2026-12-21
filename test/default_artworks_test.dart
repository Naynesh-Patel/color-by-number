import 'dart:convert';
import 'package:color_by_number/data/default_artworks.dart';
import 'package:color_by_number/screens/home_screen.dart';
import 'package:color_by_number/services/game_storage_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MissingAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    throw FlutterError('Unable to load asset: $key');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DefaultArtworks catalog & validation', () {
    test('loads all 7 legacy artworks first followed by validated assets/new_artworks.json entries', () async {
      final artworks = await DefaultArtworks.getArtworks();
      final legacy = DefaultArtworks.getLegacyArtworks();

      expect(legacy.length, 7);
      expect(artworks.length, 60);

      for (int i = 0; i < legacy.length; i++) {
        expect(artworks[i].id, legacy[i].id);
        expect(artworks[i].width, 72);
        expect(artworks[i].height, 72);
      }

      final newItems = artworks.sublist(legacy.length);
      for (final art in newItems) {
        expect(art.width, greaterThanOrEqualTo(72));
        expect(art.height, greaterThanOrEqualTo(72));
      }
      final newIds = newItems.map((a) => a.id).toSet();
      expect(newItems.length, 53);
      expect(
        newIds.containsAll({
          'food_donut',
          'food_burger',
          'game_car',
          'game_bike',
          'game_kite',
          'anim_elephant',
          'love_doll',
          'love_cloth',
          'love_flowers',
          'fairy_castle',
          'fairy_spellbook',
          'fairy_belle',
          'fairy_jasmine',
          'fairy_snowwhite',
          'fairy_aurora',
          'fairy_ariel',
        }),
        isTrue,
      );
      expect(newIds.contains('fairy_princess'), isFalse);
      expect(newIds.contains('fairy_mermaid'), isFalse);
      expect(newIds.contains('fairy_fairy'), isFalse);

      final fairyItems =
          newItems.where((a) => a.category == 'Fairytale').toList();
      expect(fairyItems.length, 13);
      for (final art in fairyItems) {
        expect(art.id.startsWith('fairy_'), isTrue);
      }

      for (final art in newItems) {
        expect(DefaultArtworks.allowedCategories.contains(art.category), isTrue);
        expect(art.progress, 0.0);
        expect(art.totalPaintablePixels, greaterThan(0));
        for (final c in art.colors) {
          expect(c.id, greaterThanOrEqualTo(1));
          expect(art.getTotalCountForColor(c.id), greaterThan(0));
        }
      }
    });

    test('falls back safely to legacy artworks when asset is missing or JSON is malformed', () async {
      final legacyCount = DefaultArtworks.getLegacyArtworks().length;

      final missingFallback = await DefaultArtworks.getArtworks(
        bundle: _MissingAssetBundle(),
      );
      expect(missingFallback.length, legacyCount);

      final malformedFallback = await DefaultArtworks.getArtworks(
        jsonOverride: '{not valid json',
      );
      expect(malformedFallback.length, legacyCount);

      final nonListFallback = await DefaultArtworks.getArtworks(
        jsonOverride: '{"id": "food_x"}',
      );
      expect(nonListFallback.length, legacyCount);
    });

    test('skips invalid dimensions, reserved 0 color id, unused colors, wrong categories, and duplicates', () async {
      final validB64 = base64Encode(Uint8List.fromList([0, 1, 1, 2]));
      final badLengthB64 = base64Encode(Uint8List.fromList([0, 1, 1]));

      final payload = jsonEncode([
        // 1. Valid entry
        {
          'id': 'food_test_valid',
          'title': 'Valid Mini',
          'category': 'Food',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
            {'id': 2, 'color': 0xFF43A047, 'name': 'Green'},
          ],
          'gridB64': validB64,
        },
        // 2. Duplicate of valid entry above -> dropped
        {
          'id': 'food_test_valid',
          'title': 'Duplicate Valid',
          'category': 'Food',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
            {'id': 2, 'color': 0xFF43A047, 'name': 'Green'},
          ],
          'gridB64': validB64,
        },
        // 3. Collides with legacy id 'strawberry' -> dropped
        {
          'id': 'strawberry',
          'title': 'Collision',
          'category': 'Food',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
            {'id': 2, 'color': 0xFF43A047, 'name': 'Green'},
          ],
          'gridB64': validB64,
        },
        // 4. width * height != gridB64 length -> skipped
        {
          'id': 'food_bad_len',
          'title': 'Bad Length',
          'category': 'Food',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
          ],
          'gridB64': badLengthB64,
        },
        // 5. Color ID 0 declared in palette -> skipped
        {
          'id': 'anim_zero_id',
          'title': 'Zero Color',
          'category': 'Animals',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 0, 'color': 0xFFFFFFFF, 'name': 'Reserved'},
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
          ],
          'gridB64': base64Encode(Uint8List.fromList([0, 1, 1, 1])),
        },
        // 6. Unused color 3 declared -> skipped
        {
          'id': 'love_unused_color',
          'title': 'Unused Swatch',
          'category': 'Love & Cute',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
            {'id': 2, 'color': 0xFF43A047, 'name': 'Green'},
            {'id': 3, 'color': 0xFF1E88E5, 'name': 'Unused Blue'},
          ],
          'gridB64': validB64,
        },
        // 7. Unknown category -> skipped
        {
          'id': 'misc_bad_cat',
          'title': 'Bad Category',
          'category': 'Space',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
            {'id': 2, 'color': 0xFF43A047, 'name': 'Green'},
          ],
          'gridB64': validB64,
        },
        // 8. Undefined grid color ID (9) -> skipped
        {
          'id': 'game_orphan_cell',
          'title': 'Orphan Cell',
          'category': 'Games',
          'width': 2,
          'height': 2,
          'colors': [
            {'id': 1, 'color': 0xFFE53935, 'name': 'Red'},
          ],
          'gridB64': base64Encode(Uint8List.fromList([0, 1, 9, 1])),
        },
      ]);

      final result = await DefaultArtworks.getArtworks(jsonOverride: payload);
      final legacyCount = DefaultArtworks.getLegacyArtworks().length;

      expect(result.length, legacyCount + 1);
      expect(result.last.id, 'food_test_valid');
      expect(result.last.title, 'Valid Mini');
    });

    test('discards stale mismatched-dimension progress safely when upgrading to 72x72', () async {
      final old20x20Progress = List.generate(20, (_) => List.filled(20, true));
      SharedPreferences.setMockInitialValues({
        'cbn_progress_cupcake': jsonEncode(old20x20Progress),
      });

      final artworks = await DefaultArtworks.getArtworks();
      final cupcake = artworks.firstWhere((a) => a.id == 'cupcake');
      expect(cupcake.width, 72);
      expect(cupcake.height, 72);

      await GameStorageService.loadArtworkProgress(cupcake);
      expect(cupcake.coloredPixelsCount, 0);
      expect(cupcake.progress, 0.0);
    });

    testWidgets('HomeScreen displays Fairytale tab and filters to Fairytale artworks', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('All Artworks (60)'), findsOneWidget);

      final fairyChip = find.text('Fairytale');
      await tester.ensureVisible(fairyChip);
      await tester.tap(fairyChip);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Fairytale Artworks (13)'), findsOneWidget);
      expect(find.text('Fairytale Castle'), findsOneWidget);
      expect(find.text('Golden Belle'), findsOneWidget);
      expect(find.text('Royal Princess'), findsNothing);
      expect(find.text('Little Mermaid'), findsNothing);
      expect(find.text('Garden Fairy'), findsNothing);
      expect(find.text('Sweet Strawberry'), findsNothing);
    });
  });
}
