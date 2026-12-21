import 'dart:math';
import 'dart:typed_data';
import 'package:color_by_number/models/artwork.dart';
import 'package:color_by_number/services/image_converter_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Uint8List _encodePng(img.Image image) => Uint8List.fromList(img.encodePng(image));

/// Builds a synthetic detailed photo region with smooth skin/sky/foliage gradients.
void _fillPhotoRegion(
  img.Image canvas, {
  required int left,
  required int top,
  required int right,
  required int bottom,
}) {
  final w = right - left;
  final h = bottom - top;
  for (int y = top; y < bottom; y++) {
    final ny = (y - top) / max(1, h - 1);
    for (int x = left; x < right; x++) {
      final nx = (x - left) / max(1, w - 1);
      final r = (40 + 180 * nx + 25 * sin(ny * 12)).round().clamp(0, 255);
      final g = (55 + 140 * ny + 30 * cos(nx * 10)).round().clamp(0, 255);
      final b = (65 + 150 * (1 - nx * 0.6) + 20 * sin((nx + ny) * 8))
          .round()
          .clamp(0, 255);
      canvas.setPixelRgba(x, y, r, g, b, 255);
    }
  }
}

void main() {
  group('ImageConverterService border trimming & tuning', () {
    test('trims phone screenshot black status bar and bottom home bar', () async {
      const w = 240;
      const h = 400;
      final screenshot = img.Image(width: w, height: h, numChannels: 4);
      img.fill(screenshot, color: img.ColorRgba8(0, 0, 0, 255));

      // Status bar glyphs
      img.fillRect(
        screenshot,
        x1: 16,
        y1: 14,
        x2: 44,
        y2: 20,
        color: img.ColorRgba8(255, 255, 255, 255),
      );
      img.fillRect(
        screenshot,
        x1: 200,
        y1: 14,
        x2: 224,
        y2: 20,
        color: img.ColorRgba8(255, 255, 255, 255),
      );
      // Home indicator pill
      img.fillRect(
        screenshot,
        x1: 80,
        y1: 382,
        x2: 160,
        y2: 386,
        color: img.ColorRgba8(255, 255, 255, 255),
      );

      // Actual photo content at y=40..319
      _fillPhotoRegion(screenshot, left: 0, top: 40, right: w, bottom: 320);

      final trimmed = ImageConverterService.smartTrimBorders(screenshot);
      expect(trimmed.width, w);
      expect(trimmed.height, inInclusiveRange(276, 282));

      final artwork = await ImageConverterService.convertImageToArtwork(
        bytes: _encodePng(screenshot),
        title: 'Screenshot Photo',
      );

      expect(artwork.width, 180);
      expect(artwork.height, greaterThan(artwork.width));
      expect(artwork.colors.length, inInclusiveRange(28, 60));

      for (final c in artwork.colors) {
        expect(artwork.getTotalCountForColor(c.id), greaterThan(0));
      }
      expect(artwork.coloredPixelsCount, 0);
      expect(artwork.progress, 0.0);
    });

    test('trims white pillarbox side bars while preserving subject aspect ratio', () {
      const w = 320;
      const h = 200;
      final image = img.Image(width: w, height: h, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(255, 255, 255, 255));
      _fillPhotoRegion(image, left: 70, top: 0, right: 250, bottom: h);

      final trimmed = ImageConverterService.smartTrimBorders(image);
      expect(trimmed.width, inInclusiveRange(176, 182));
      expect(trimmed.height, h);
    });

    test('does not over-crop a vivid blue sky on a full-bleed photo', () {
      const w = 200;
      const h = 200;
      final image = img.Image(width: w, height: h, numChannels: 4);
      for (int y = 0; y < 70; y++) {
        for (int x = 0; x < w; x++) {
          image.setPixelRgba(x, y, 100, 175, 245, 255);
        }
      }
      _fillPhotoRegion(image, left: 0, top: 70, right: w, bottom: h);

      final trimmed = ImageConverterService.smartTrimBorders(image);
      expect(trimmed.width, w);
      expect(trimmed.height, h);
    });

    test('classifies crisp transparent icon vs detailed photo and tunes settings', () async {
      final icon = img.Image(width: 120, height: 120, numChannels: 4);
      img.fill(icon, color: img.ColorRgba8(0, 0, 0, 0));
      img.fillRect(
        icon,
        x1: 20,
        y1: 20,
        x2: 99,
        y2: 99,
        color: img.ColorRgba8(230, 50, 50, 255),
      );
      img.fillRect(
        icon,
        x1: 40,
        y1: 40,
        x2: 79,
        y2: 79,
        color: img.ColorRgba8(255, 220, 40, 255),
      );

      final iconAnalysis =
          await ImageConverterService.analyzeImage(_encodePng(icon));
      expect(iconAnalysis.kind, ImageKind.icon);
      expect(iconAnalysis.wasBorderTrimmed, isTrue);
      expect(iconAnalysis.croppedWidth, 80);
      expect(iconAnalysis.croppedHeight, 80);
      expect(iconAnalysis.recommendedResolution, 40);
      expect(iconAnalysis.recommendedColors, 12);

      final iconArt = await ImageConverterService.convertImageToArtwork(
        bytes: _encodePng(icon),
        title: 'Simple Icon',
      );
      expect(iconArt.width, 40);
      expect(iconArt.height, 40);
      expect(iconArt.colors.length, 2);

      final photo = img.Image(width: 240, height: 180, numChannels: 4);
      _fillPhotoRegion(photo, left: 0, top: 0, right: 240, bottom: 180);

      final photoAnalysis =
          await ImageConverterService.analyzeImage(_encodePng(photo));
      expect(photoAnalysis.kind, ImageKind.photo);
      expect(photoAnalysis.recommendedResolution, 280);
      expect(photoAnalysis.recommendedColors, 80);
    });

    test('supports 160-wide portrait grids with exact aspect ratio and face crop clarity', () async {
      // Full-body portrait (300x400) with dark background and small lit face
      // containing distinct skin, white sclera, dark pupils, and warm lips.
      const w = 300;
      const h = 400;
      final portrait = img.Image(width: w, height: h, numChannels: 4);

      // Dark textured background so it's classified as photo and tests shadow balance
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final v = (12 + 14 * sin(x * 0.08) + 12 * cos(y * 0.07))
              .round()
              .clamp(4, 48);
          portrait.setPixelRgba(x, y, v, v + 2, v + 8, 255);
        }
      }

      // Face oval-ish box at x=105..195, y=45..135
      for (int y = 45; y < 135; y++) {
        for (int x = 105; x < 195; x++) {
          final dx = (x - 150) / 45.0;
          final dy = (y - 90) / 45.0;
          if (dx * dx + dy * dy <= 1.0) {
            final shade = (225 - 30 * (dx * dx) + 12 * sin(y * 0.15))
                .round()
                .clamp(160, 245);
            portrait.setPixelRgba(x, y, shade, (shade * 0.80).round(), (shade * 0.68).round(), 255);
          }
        }
      }

      // Eyes (white sclera + dark pupils)
      for (final eyeX in [132, 168]) {
        img.fillCircle(
          portrait,
          x: eyeX,
          y: 80,
          radius: 7,
          color: img.ColorRgba8(245, 245, 245, 255),
        );
        img.fillCircle(
          portrait,
          x: eyeX,
          y: 80,
          radius: 3,
          color: img.ColorRgba8(15, 18, 22, 255),
        );
      }

      // Lips
      img.fillRect(
        portrait,
        x1: 138,
        y1: 112,
        x2: 162,
        y2: 119,
        color: img.ColorRgba8(195, 75, 82, 255),
      );

      // Torso / clothing below face
      img.fillRect(
        portrait,
        x1: 95,
        y1: 145,
        x2: 205,
        y2: 360,
        color: img.ColorRgba8(48, 86, 156, 255),
      );

      final bytes = _encodePng(portrait);

      // 1. Ultra 160w full portrait preserves 3:4 aspect ratio -> 160x213
      final fullSize = ImageConverterService.computeGridDimensions(
        w,
        h,
        targetWidth: 160,
      );
      expect(fullSize.width.round(), 160);
      expect(fullSize.height.round(), 213);

      // 2. Face crop dedicates high resolution (128 wide) and full palette to face
      final faceArt = await ImageConverterService.convertImageToArtwork(
        bytes: bytes,
        title: 'Face Focus',
        targetResolution: 128,
        maxColors: 36,
        autoTrimBorders: false,
        cropRect: const Rect.fromLTRB(0.30, 0.08, 0.70, 0.36),
        forceKind: ImageKind.photo,
      );

      expect(faceArt.width, 128);
      expect(faceArt.height, inInclusiveRange(110, 130));
      // Verify both dark pupil/background tones AND bright skin/sclera tones survived
      final luminances = faceArt.colors
          .map((c) => 0.299 * c.color.r + 0.587 * c.color.g + 0.114 * c.color.b)
          .toList();
      expect(luminances.reduce(min), lessThan(0.25));
      expect(luminances.reduce(max), greaterThan(0.70));

      // Verify warm skin/lip hue survived in palette
      final hasReddishLip = faceArt.colors.any(
        (c) => c.color.r > 0.60 && c.color.r - c.color.g > 0.25,
      );
      expect(hasReddishLip, isTrue);

      // 3. Photo Max 280w + 80c preserves aspect ratio and round-trips compact Base64 JSON
      final maxSize = ImageConverterService.computeGridDimensions(
        w,
        h,
        targetWidth: 280,
      );
      expect(maxSize.width.round(), 280);
      expect(maxSize.height.round(), 373);

      final maxArt = await ImageConverterService.convertImageToArtwork(
        bytes: bytes,
        title: 'Photo Max',
        targetResolution: 280,
        maxColors: 80,
        autoTrimBorders: false,
        forceKind: ImageKind.photo,
      );
      expect(maxArt.width, 280);
      expect(maxArt.height, 373);
      expect(maxArt.colors.length, lessThanOrEqualTo(80));
      maxArt.tryFillCell(10, 10, maxArt.targetColorAt(10, 10));
      final json = maxArt.toJson();
      expect(json.containsKey('gridB64'), isTrue);
      expect(json.containsKey('filledB64'), isTrue);
      final restored = Artwork.fromJson(json);
      expect(restored.width, maxArt.width);
      expect(restored.height, maxArt.height);
      expect(restored.isCellFilled(10, 10), isTrue);
      expect(restored.coloredPixelsCount, 1);
      expect(restored.totalPaintablePixels, maxArt.totalPaintablePixels);

      // 4. Direct photo upload mode: auto full resolution (280w) + 96 colors
      final richPhoto = img.Image(width: 240, height: 320, numChannels: 4);
      _fillPhotoRegion(richPhoto, left: 0, top: 0, right: 240, bottom: 320);
      final directArt = await ImageConverterService.convertImageToArtwork(
        bytes: _encodePng(richPhoto),
        title: 'My Photo Art',
        targetResolution: ImageConverterService.maxGridWidth,
        maxColors: 96,
        autoTrimBorders: true,
      );
      expect(directArt.width, 280);
      expect(directArt.height, 373);
      expect(directArt.colors.length, greaterThan(60));
      expect(directArt.colors.length, lessThanOrEqualTo(96));
    });
  });
}
