import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import '../models/artwork.dart';

enum ImageKind { photo, icon }

class ImageAnalysisResult {
  final ImageKind kind;
  final int originalWidth;
  final int originalHeight;
  final int croppedWidth;
  final int croppedHeight;
  final bool wasBorderTrimmed;
  final int recommendedResolution;
  final int recommendedColors;
  final Uint8List previewPngBytes;

  const ImageAnalysisResult({
    required this.kind,
    required this.originalWidth,
    required this.originalHeight,
    required this.croppedWidth,
    required this.croppedHeight,
    required this.wasBorderTrimmed,
    required this.recommendedResolution,
    required this.recommendedColors,
    required this.previewPngBytes,
  });
}

class _LabColor {
  final double l;
  final double a;
  final double b;

  const _LabColor(this.l, this.a, this.b);

  double distSq(_LabColor other) {
    final dl = l - other.l;
    final da = a - other.a;
    final db = b - other.b;
    return dl * dl + da * da + db * db;
  }
}

class ImageConverterService {
  /// Cap before manual cropping so users cropping tightly into a face on a
  /// high-res full-body photo preserve genuine source pixels.
  static const int _maxPreCropDim = 1800;

  /// Cap after cropping for fast, crisp sampling up to 260+ cell grids.
  static const int _maxProcessingDim = 1200;

  /// Maximum allowed grid width and height to keep crisp photo fidelity and smooth 60fps play.
  static const int maxGridWidth = 280;
  static const int maxGridHeight = 380;

  // Precomputed 256-entry sRGB -> linear LUT to avoid pow() inside inner loops.
  static final Float64List _srgbLinearLut = Float64List.fromList(
    List.generate(256, (i) {
      final c = i / 255.0;
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4).toDouble();
    }),
  );

  /// Computes exact aspect-preserving grid dimensions targeting [targetWidth]
  /// cells across (up to [maxGridWidth] x [maxGridHeight]).
  static Size computeGridDimensions(
    int srcW,
    int srcH, {
    required int targetWidth,
  }) {
    final safeW = max(1, srcW);
    final safeH = max(1, srcH);
    final aspect = safeW / safeH;

    int w = targetWidth.clamp(16, maxGridWidth);
    int h = (w / aspect).round();
    if (h > maxGridHeight) {
      h = maxGridHeight;
      w = (h * aspect).round().clamp(16, maxGridWidth);
    } else if (h < 16) {
      h = 16;
      w = (h * aspect).round().clamp(16, maxGridWidth);
    }

    return Size(w.toDouble(), h.toDouble());
  }

  /// Decodes bytes, fixes EXIF orientation, optionally trims borders/bars,
  /// classifies photo vs. icon, and returns preview PNG bytes suitable for
  /// interactive subject/face cropping.
  static Future<ImageAnalysisResult> analyzeImage(
    Uint8List bytes, {
    bool autoTrimBorders = true,
  }) async {
    var decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw Exception('Failed to decode image');
    }
    decoded = img.bakeOrientation(decoded);

    final origW = decoded.width;
    final origH = decoded.height;

    decoded = _downsampleIfNeeded(decoded, 960);
    final beforeTrimW = decoded.width;
    final beforeTrimH = decoded.height;

    if (autoTrimBorders) {
      decoded = smartTrimBorders(decoded);
    }

    final wasTrimmed =
        decoded.width < beforeTrimW || decoded.height < beforeTrimH;
    final kind = classifyImage(decoded);

    final recResolution = kind == ImageKind.photo ? 280 : 40;
    final recColors = kind == ImageKind.photo ? 80 : 12;

    final previewImg = _downsampleIfNeeded(decoded, 640);
    final previewBytes = Uint8List.fromList(img.encodePng(previewImg));

    return ImageAnalysisResult(
      kind: kind,
      originalWidth: origW,
      originalHeight: origH,
      croppedWidth: decoded.width,
      croppedHeight: decoded.height,
      wasBorderTrimmed: wasTrimmed,
      recommendedResolution: recResolution,
      recommendedColors: recColors,
      previewPngBytes: previewBytes,
    );
  }

  /// Applies a normalized [cropRect] (`0.0..1.0` left/top/right/bottom) to
  /// [image], preserving at least a 16x16 region.
  static img.Image applyNormalizedCrop(img.Image image, Rect? cropRect) {
    if (cropRect == null) return image;
    final leftNorm = cropRect.left.clamp(0.0, 0.98);
    final topNorm = cropRect.top.clamp(0.0, 0.98);
    final rightNorm = cropRect.right.clamp(leftNorm + 0.02, 1.0);
    final bottomNorm = cropRect.bottom.clamp(topNorm + 0.02, 1.0);

    // Skip copy when effectively full frame
    if (leftNorm <= 0.002 &&
        topNorm <= 0.002 &&
        rightNorm >= 0.998 &&
        bottomNorm >= 0.998) {
      return image;
    }

    final x = (leftNorm * image.width).floor().clamp(0, image.width - 1);
    final y = (topNorm * image.height).floor().clamp(0, image.height - 1);
    final maxW = image.width - x;
    final maxH = image.height - y;
    final w = ((rightNorm - leftNorm) * image.width)
        .round()
        .clamp(min<int>(16, maxW), maxW);
    final h = ((bottomNorm - topNorm) * image.height)
        .round()
        .clamp(min<int>(16, maxH), maxH);

    return img.copyCrop(image, x: x, y: y, width: w, height: h);
  }

  /// Crops a preview PNG byte buffer using normalized [cropRect] so upload
  /// before/after split comparisons align cleanly with the generated grid.
  static Uint8List extractCroppedPreviewBytes(
    Uint8List previewPngBytes,
    Rect? cropRect,
  ) {
    if (cropRect == null ||
        (cropRect.left <= 0.002 &&
            cropRect.top <= 0.002 &&
            cropRect.right >= 0.998 &&
            cropRect.bottom >= 0.998)) {
      return previewPngBytes;
    }
    final decoded = img.decodePng(previewPngBytes);
    if (decoded == null) return previewPngBytes;
    final cropped = applyNormalizedCrop(decoded, cropRect);
    return Uint8List.fromList(img.encodePng(cropped));
  }

  /// Converts raw image bytes into a playable Color by Number [Artwork].
  ///
  /// - Automatically trims transparent padding, black/white/uniform bars, and
  ///   phone screenshot UI chrome when [autoTrimBorders] is `true`.
  /// - Optionally applies a normalized [cropRect] BEFORE downsampling so tight
  ///   subject/face crops preserve full native resolution.
  /// - Supports high-detail grids (e.g., 120-160 cells wide) while maintaining
  ///   exact aspect ratio.
  /// - Enhances shadow clarity, micro-contrast, and skin/midtone palette
  ///   allocation for photos while protecting crisp edges and 1-cell eye details.
  static Future<Artwork> convertImageToArtwork({
    required Uint8List bytes,
    required String title,
    int? targetResolution,
    int? maxColors,
    @Deprecated('Use targetResolution instead') int? targetWidth,
    @Deprecated('Use maxColors instead') int? colorCount,
    bool autoTrimBorders = true,
    Rect? cropRect,
    ImageKind? forceKind,
  }) async {
    var decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw Exception('Failed to decode image');
    }
    decoded = img.bakeOrientation(decoded);

    // Preserve generous pre-crop resolution so tight face crops stay crisp.
    decoded = _downsampleIfNeeded(decoded, _maxPreCropDim);

    if (autoTrimBorders) {
      decoded = smartTrimBorders(decoded);
    }

    if (cropRect != null) {
      decoded = applyNormalizedCrop(decoded, cropRect);
    }

    // Cap the working cropped image for fast, high-oversampling grid generation.
    decoded = _downsampleIfNeeded(decoded, _maxProcessingDim);

    // Keep a compact copy of the real trimmed/cropped original image so
    // post-completion before/after comparison always shows the real photo.
    final origPreview = _downsampleIfNeeded(decoded, 560);
    bool hasAlpha = false;
    if (origPreview.numChannels >= 4) {
      for (final p in origPreview) {
        if (p.a.toInt() < 250) {
          hasAlpha = true;
          break;
        }
      }
    }
    final Uint8List originalImageBytes = Uint8List.fromList(
      hasAlpha
          ? img.encodePng(origPreview)
          : img.encodeJpg(origPreview, quality: 85),
    );

    final detectedKind = forceKind ?? classifyImage(decoded);
    final isPhoto = detectedKind == ImageKind.photo;
    final requestedWidth = targetResolution ??
        targetWidth ??
        (isPhoto ? 180 : 40);
    final effectiveMaxColors = (maxColors ??
            colorCount ??
            (isPhoto ? 48 : 12))
        .clamp(2, 96);

    final srcW = decoded.width;
    final srcH = decoded.height;
    final gridSize = computeGridDimensions(
      srcW,
      srcH,
      targetWidth: requestedWidth,
    );
    final width = gridSize.width.round();
    final height = gridSize.height.round();

    // For photos: proper area-averaged resize directly to (width, height) keeps
    // colors, facial shading, highlights, and lighting true to the original image.
    // For icons: keep full working image for crisp majority-vote sampling.
    final img.Image? photoGridImg = isPhoto
        ? _enhancePhotoClarity(
            img.copyResize(
              decoded,
              width: width,
              height: height,
              interpolation: img.Interpolation.average,
            ),
          )
        : null;
    final working = photoGridImg ?? decoded;

    // Sample opaque pixels directly for palette extraction.
    final sampledPixels = _sampleOpaquePixels(
      working,
      maxSamples: isPhoto ? 24000 : 18000,
    );
    if (sampledPixels.isEmpty) {
      throw Exception('Image appears to be empty or completely transparent');
    }

    final actualK = min(effectiveMaxColors, sampledPixels.length);
    final palette = _quantizePaletteOkLab(
      sampledPixels,
      actualK,
      isPhoto: isPhoto,
    );

    // Sort palette by luminance so swatches flow naturally from dark to light.
    palette.sort((a, b) {
      final lumA = 0.299 * a[0] + 0.587 * a[1] + 0.114 * a[2];
      final lumB = 0.299 * b[0] + 0.587 * b[1] + 0.114 * b[2];
      return lumA.compareTo(lumB);
    });

    final paletteLab = palette
        .map((rgb) => _rgbToOkLab(rgb[0], rgb[1], rgb[2]))
        .toList(growable: false);

    // 6-bit-per-channel lazy lookup table speeds up cell assignment ~10x.
    final nearestCache = Int16List(64 * 64 * 64)..fillRange(0, 64 * 64 * 64, -1);

    int lookupNearest(int r, int g, int b) {
      final key = ((r >> 2) << 12) | ((g >> 2) << 6) | (b >> 2);
      final cached = nearestCache[key];
      if (cached >= 0) return cached;
      final idx = _findClosestLabIndex(_rgbToOkLab(r, g, b), paletteLab);
      nearestCache[key] = idx;
      return idx;
    }

    final List<List<int>> grid = List.generate(
      height,
      (_) => List<int>.filled(width, 0),
    );

    if (photoGridImg != null) {
      // Exact true-to-original per-cell mapping on area-averaged photo pixels.
      for (int y = 0; y < height; y++) {
        final row = grid[y];
        for (int x = 0; x < width; x++) {
          final p = photoGridImg.getPixel(x, y);
          if (p.a.toInt() <= 30) {
            row[x] = 0;
            continue;
          }
          row[x] = lookupNearest(p.r.toInt(), p.g.toInt(), p.b.toInt()) + 1;
        }
      }
    } else {
      // Crisp majority-vote sampling for flat icons/logos.
      final cellW = srcW / width;
      final cellH = srcH / height;

      for (int y = 0; y < height; y++) {
        final startY = (y * cellH).floor().clamp(0, srcH - 1);
        final endY = max(startY + 1, ((y + 1) * cellH).ceil().clamp(1, srcH));
        final stepY = max(1, (endY - startY) ~/ 6);

        for (int x = 0; x < width; x++) {
          final startX = (x * cellW).floor().clamp(0, srcW - 1);
          final endX = max(startX + 1, ((x + 1) * cellW).ceil().clamp(1, srcW));
          final stepX = max(1, (endX - startX) ~/ 6);

          int totalInBlock = 0;
          int opaqueInBlock = 0;
          final Map<int, int> voteCounts = {};
          int sumR = 0, sumG = 0, sumB = 0;

          for (int sy = startY; sy < endY; sy += stepY) {
            for (int sx = startX; sx < endX; sx += stepX) {
              totalInBlock++;
              final p = working.getPixel(sx, sy);
              if (p.a.toInt() <= 30) continue;

              opaqueInBlock++;
              final r = p.r.toInt();
              final g = p.g.toInt();
              final b = p.b.toInt();
              sumR += r;
              sumG += g;
              sumB += b;

              final pIdx = lookupNearest(r, g, b);
              voteCounts[pIdx] = (voteCounts[pIdx] ?? 0) + 1;
            }
          }

          if (totalInBlock == 0 ||
              opaqueInBlock / totalInBlock < 0.35 ||
              voteCounts.isEmpty) {
            grid[y][x] = 0;
            continue;
          }

          final avgR = (sumR / opaqueInBlock).round();
          final avgG = (sumG / opaqueInBlock).round();
          final avgB = (sumB / opaqueInBlock).round();
          final avgLab = _rgbToOkLab(avgR, avgG, avgB);

          int bestIdx = voteCounts.keys.first;
          int bestVotes = -1;
          double bestAvgDist = double.infinity;

          for (final entry in voteCounts.entries) {
            final dist = paletteLab[entry.key].distSq(avgLab);
            if (entry.value > bestVotes ||
                (entry.value == bestVotes && dist < bestAvgDist)) {
              bestVotes = entry.value;
              bestAvgDist = dist;
              bestIdx = entry.key;
            }
          }

          grid[y][x] = bestIdx + 1;
        }
      }
    }

    // Remove only nearly-indistinguishable 1-cell jitter while preserving eyes,
    // lashes, catchlights, fairy lights, and fine contours.
    _removeSpeckleNoise(
      grid,
      width,
      height,
      paletteLab,
      maxDistSq: isPhoto ? 0.015 : 0.04,
    );

    // Prune unused palette colors and re-index contiguously 1..M.
    final usedCounts = <int, int>{};
    for (int y = 0; y < height; y++) {
      final row = grid[y];
      for (int x = 0; x < width; x++) {
        final id = row[x];
        if (id > 0) {
          usedCounts[id] = (usedCounts[id] ?? 0) + 1;
        }
      }
    }

    final List<PixelColor> finalColors = [];
    final Map<int, int> idRemap = {};
    for (int i = 0; i < palette.length; i++) {
      final oldId = i + 1;
      if ((usedCounts[oldId] ?? 0) > 0) {
        final newId = finalColors.length + 1;
        idRemap[oldId] = newId;
        final rgb = palette[i];
        finalColors.add(
          PixelColor(
            id: newId,
            color: Color.fromARGB(255, rgb[0], rgb[1], rgb[2]),
            name: 'Color $newId',
          ),
        );
      }
    }

    for (int y = 0; y < height; y++) {
      final row = grid[y];
      for (int x = 0; x < width; x++) {
        final oldId = row[x];
        if (oldId > 0) {
          row[x] = idRemap[oldId] ?? 0;
        }
      }
    }

    if (finalColors.isEmpty) {
      throw Exception('No paintable regions could be extracted from image');
    }

    final trimmedTitle = title.trim();
    return Artwork(
      id: 'custom_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(99999)}',
      title: trimmedTitle.isEmpty ? 'My Photo Art' : trimmedTitle,
      category: 'Custom',
      width: width,
      height: height,
      colors: finalColors,
      grid: grid,
      isCustom: true,
      originalImageBytes: originalImageBytes,
    );
  }

  /// Downsamples an image proportionally so its largest dimension is at most
  /// [maxDim]. Returns the original image if already within bounds.
  static img.Image _downsampleIfNeeded(img.Image image, int maxDim) {
    final largest = max(image.width, image.height);
    if (largest <= maxDim) return image;
    final scale = maxDim / largest;
    final newW = max(1, (image.width * scale).round());
    final newH = max(1, (image.height * scale).round());
    return img.copyResize(
      image,
      width: newW,
      height: newH,
      interpolation: img.Interpolation.average,
    );
  }

  /// Classifies an already-trimmed image as a detailed [ImageKind.photo] vs.
  /// a simpler [ImageKind.icon] (logo, cartoon, pixel art, flat UI graphic).
  static ImageKind classifyImage(img.Image image) {
    final w = image.width;
    final h = image.height;
    final stepX = max(1, w ~/ 96);
    final stepY = max(1, h ~/ 96);

    final Set<int> unique5Bit = {};
    int totalSampled = 0;
    int transparentCount = 0;
    int flatPairs = 0;
    int totalPairs = 0;

    for (int y = 0; y < h; y += stepY) {
      int? prevR, prevG, prevB, prevA;
      for (int x = 0; x < w; x += stepX) {
        final p = image.getPixel(x, y);
        final a = p.a.toInt();
        totalSampled++;
        if (a <= 30) {
          transparentCount++;
          prevA = a;
          continue;
        }
        final r = p.r.toInt();
        final g = p.g.toInt();
        final b = p.b.toInt();

        final key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
        unique5Bit.add(key);

        if (prevA != null && prevA > 30) {
          totalPairs++;
          final diff = max(
            (r - prevR!).abs(),
            max((g - prevG!).abs(), (b - prevB!).abs()),
          );
          if (diff <= 6) {
            flatPairs++;
          }
        }
        prevR = r;
        prevG = g;
        prevB = b;
        prevA = a;
      }
    }

    if (totalSampled == 0) return ImageKind.icon;
    final flatRatio = totalPairs > 0 ? flatPairs / totalPairs : 0.0;
    final hasTransparency = transparentCount / totalSampled > 0.05;

    if (unique5Bit.length <= 160) return ImageKind.icon;
    if (flatRatio >= 0.72 && unique5Bit.length <= 320) return ImageKind.icon;
    if (hasTransparency && unique5Bit.length <= 260) return ImageKind.icon;
    return ImageKind.photo;
  }

  /// Trims transparent outer padding, solid black/white/uniform letterbox &
  /// pillarbox bars, and phone screenshot UI chrome bands (status/nav bars)
  /// without accidentally cropping photo skies or colored icon backgrounds.
  static img.Image smartTrimBorders(img.Image image) {
    final afterAlpha = _trimTransparentPadding(image);
    final trimmedAlpha =
        afterAlpha.width < image.width || afterAlpha.height < image.height;
    var current = afterAlpha;

    for (int pass = 0; pass < 2; pass++) {
      final trimmed = _trimUniformAndChromeMargins(
        current,
        allowColoredPairTrim: !trimmedAlpha,
      );
      if (trimmed.width == current.width && trimmed.height == current.height) {
        break;
      }
      current = trimmed;
    }

    return current;
  }

  static img.Image _trimTransparentPadding(img.Image image) {
    final w = image.width;
    final h = image.height;
    if (w < 8 || h < 8) return image;

    bool hasEdgeTransparency = false;
    for (int x = 0; x < w && !hasEdgeTransparency; x++) {
      if (image.getPixel(x, 0).a.toInt() <= 30 ||
          image.getPixel(x, h - 1).a.toInt() <= 30) {
        hasEdgeTransparency = true;
      }
    }
    for (int y = 0; y < h && !hasEdgeTransparency; y++) {
      if (image.getPixel(0, y).a.toInt() <= 30 ||
          image.getPixel(w - 1, y).a.toInt() <= 30) {
        hasEdgeTransparency = true;
      }
    }
    if (!hasEdgeTransparency) return image;

    int minX = w, minY = h, maxX = -1, maxY = -1;
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (image.getPixel(x, y).a.toInt() > 30) {
          if (x < minX) minX = x;
          if (y < minY) minY = y;
          if (x > maxX) maxX = x;
          if (y > maxY) maxY = y;
        }
      }
    }

    if (maxX < minX || maxY < minY) return image;
    final cropW = maxX - minX + 1;
    final cropH = maxY - minY + 1;
    if (cropW < 8 || cropH < 8) return image;
    if (cropW == w && cropH == h) return image;

    return img.copyCrop(image, x: minX, y: minY, width: cropW, height: cropH);
  }

  static img.Image _trimUniformAndChromeMargins(
    img.Image image, {
    bool allowColoredPairTrim = true,
  }) {
    final w = image.width;
    final h = image.height;
    if (w < 24 || h < 24) return image;

    final topEdge = _sampleHorizontalEdgeColor(image, 0);
    final bottomEdge = _sampleHorizontalEdgeColor(image, h - 1);
    final leftEdge = _sampleVerticalEdgeColor(image, 0);
    final rightEdge = _sampleVerticalEdgeColor(image, w - 1);

    final topNeutral = _isNeutralColor(topEdge);
    final bottomNeutral = _isNeutralColor(bottomEdge);
    final leftNeutral = _isNeutralColor(leftEdge);
    final rightNeutral = _isNeutralColor(rightEdge);

    final horizontalPairMatches = _colorDistSq(topEdge, bottomEdge) <= 36 * 36;
    final verticalPairMatches = _colorDistSq(leftEdge, rightEdge) <= 36 * 36;
    final allFourSameColored = !topNeutral &&
        horizontalPairMatches &&
        verticalPairMatches &&
        _colorDistSq(topEdge, leftEdge) <= 36 * 36;

    final allowColoredHorizontal =
        allowColoredPairTrim && horizontalPairMatches && !allFourSameColored;
    final allowColoredVertical =
        allowColoredPairTrim && verticalPairMatches && !allFourSameColored;

    int top = _findHorizontalTrim(
      image,
      fromTop: true,
      edgeColor: topEdge,
      allowTrim: topNeutral || allowColoredHorizontal,
      allowChromeJump: topNeutral,
    );
    int bottom = _findHorizontalTrim(
      image,
      fromTop: false,
      edgeColor: bottomEdge,
      allowTrim: bottomNeutral || allowColoredHorizontal,
      allowChromeJump: bottomNeutral,
    );
    int left = _findVerticalTrim(
      image,
      fromLeft: true,
      edgeColor: leftEdge,
      allowTrim: leftNeutral || allowColoredVertical,
      allowChromeJump: leftNeutral,
    );
    int right = _findVerticalTrim(
      image,
      fromLeft: false,
      edgeColor: rightEdge,
      allowTrim: rightNeutral || allowColoredVertical,
      allowChromeJump: rightNeutral,
    );

    final minKeepW = max(16, (w * 0.20).round());
    final minKeepH = max(16, (h * 0.20).round());

    if (w - left - right < minKeepW) {
      left = 0;
      right = 0;
    }
    if (h - top - bottom < minKeepH) {
      top = 0;
      bottom = 0;
    }

    if (top == 0 && bottom == 0 && left == 0 && right == 0) {
      return image;
    }

    if (top > 0 && top + bottom + minKeepH < h) {
      if (_rowMatchRatio(image, top, topEdge, tolerance: 36) >= 0.78) {
        top++;
      }
    }
    if (bottom > 0 && top + bottom + minKeepH < h) {
      final bIdx = h - 1 - bottom;
      if (_rowMatchRatio(image, bIdx, bottomEdge, tolerance: 36) >= 0.78) {
        bottom++;
      }
    }
    if (left > 0 && left + right + minKeepW < w) {
      if (_colMatchRatio(image, left, leftEdge, tolerance: 36) >= 0.78) {
        left++;
      }
    }
    if (right > 0 && left + right + minKeepW < w) {
      final rIdx = w - 1 - right;
      if (_colMatchRatio(image, rIdx, rightEdge, tolerance: 36) >= 0.78) {
        right++;
      }
    }

    final cropW = w - left - right;
    final cropH = h - top - bottom;
    if (cropW < minKeepW || cropH < minKeepH) {
      return image;
    }

    return img.copyCrop(image, x: left, y: top, width: cropW, height: cropH);
  }

  static int _findHorizontalTrim(
    img.Image image, {
    required bool fromTop,
    required List<int> edgeColor,
    required bool allowTrim,
    required bool allowChromeJump,
  }) {
    if (!allowTrim) return 0;
    final h = image.height;
    final tolerance = _isNeutralColor(edgeColor) ? 24 : 14;

    int uniformTrim = 0;
    final maxLimit = (h * 0.45).round();
    for (int offset = 0; offset < maxLimit; offset++) {
      final y = fromTop ? offset : (h - 1 - offset);
      final ratio = _rowMatchRatio(image, y, edgeColor, tolerance: tolerance);
      if (ratio >= 0.96) {
        uniformTrim = offset + 1;
      } else {
        break;
      }
    }

    if (!allowChromeJump) return uniformTrim;

    final chromeLimit = min((h * 0.34).round(), maxLimit);
    if (uniformTrim >= chromeLimit) return uniformTrim;

    int bestJump = uniformTrim;
    int consecutiveUniform = 0;
    for (int offset = 0; offset < chromeLimit; offset++) {
      final y = fromTop ? offset : (h - 1 - offset);
      final ratio = _rowMatchRatio(image, y, edgeColor, tolerance: 26);

      if (ratio < 0.55) break;

      if (ratio >= 0.95) {
        consecutiveUniform++;
        if (consecutiveUniform >= 2 || (offset > uniformTrim && ratio >= 0.98)) {
          bestJump = offset + 1;
        }
      } else {
        consecutiveUniform = 0;
      }
    }

    return max(uniformTrim, bestJump);
  }

  static int _findVerticalTrim(
    img.Image image, {
    required bool fromLeft,
    required List<int> edgeColor,
    required bool allowTrim,
    required bool allowChromeJump,
  }) {
    if (!allowTrim) return 0;
    final w = image.width;
    final tolerance = _isNeutralColor(edgeColor) ? 24 : 14;

    int uniformTrim = 0;
    final maxLimit = (w * 0.45).round();
    for (int offset = 0; offset < maxLimit; offset++) {
      final x = fromLeft ? offset : (w - 1 - offset);
      final ratio = _colMatchRatio(image, x, edgeColor, tolerance: tolerance);
      if (ratio >= 0.96) {
        uniformTrim = offset + 1;
      } else {
        break;
      }
    }

    if (!allowChromeJump) return uniformTrim;

    final chromeLimit = min((w * 0.12).round(), maxLimit);
    if (uniformTrim >= chromeLimit) return uniformTrim;

    int bestJump = uniformTrim;
    int consecutiveUniform = 0;
    for (int offset = 0; offset < chromeLimit; offset++) {
      final x = fromLeft ? offset : (w - 1 - offset);
      final ratio = _colMatchRatio(image, x, edgeColor, tolerance: 26);
      if (ratio < 0.72) break;
      if (ratio >= 0.95) {
        consecutiveUniform++;
        if (consecutiveUniform >= 2) {
          bestJump = offset + 1;
        }
      } else {
        consecutiveUniform = 0;
      }
    }

    return max(uniformTrim, bestJump);
  }

  static List<int> _sampleHorizontalEdgeColor(img.Image image, int y) {
    final w = image.width;
    final step = max(1, w ~/ 48);
    final rs = <int>[], gs = <int>[], bs = <int>[];
    for (int x = 0; x < w; x += step) {
      final p = image.getPixel(x, y);
      if (p.a.toInt() > 30) {
        rs.add(p.r.toInt());
        gs.add(p.g.toInt());
        bs.add(p.b.toInt());
      }
    }
    if (rs.isEmpty) return [255, 255, 255];
    rs.sort();
    gs.sort();
    bs.sort();
    final mid = rs.length ~/ 2;
    return [rs[mid], gs[mid], bs[mid]];
  }

  static List<int> _sampleVerticalEdgeColor(img.Image image, int x) {
    final h = image.height;
    final step = max(1, h ~/ 48);
    final rs = <int>[], gs = <int>[], bs = <int>[];
    for (int y = 0; y < h; y += step) {
      final p = image.getPixel(x, y);
      if (p.a.toInt() > 30) {
        rs.add(p.r.toInt());
        gs.add(p.g.toInt());
        bs.add(p.b.toInt());
      }
    }
    if (rs.isEmpty) return [255, 255, 255];
    rs.sort();
    gs.sort();
    bs.sort();
    final mid = rs.length ~/ 2;
    return [rs[mid], gs[mid], bs[mid]];
  }

  static double _rowMatchRatio(
    img.Image image,
    int y,
    List<int> targetRgb, {
    required int tolerance,
  }) {
    final w = image.width;
    final step = max(1, w ~/ 120);
    int total = 0;
    int matched = 0;
    for (int x = 0; x < w; x += step) {
      total++;
      final p = image.getPixel(x, y);
      if (p.a.toInt() <= 30) {
        matched++;
        continue;
      }
      final maxDelta = max(
        (p.r.toInt() - targetRgb[0]).abs(),
        max(
          (p.g.toInt() - targetRgb[1]).abs(),
          (p.b.toInt() - targetRgb[2]).abs(),
        ),
      );
      if (maxDelta <= tolerance) {
        matched++;
      }
    }
    return total == 0 ? 0.0 : matched / total;
  }

  static double _colMatchRatio(
    img.Image image,
    int x,
    List<int> targetRgb, {
    required int tolerance,
  }) {
    final h = image.height;
    final step = max(1, h ~/ 120);
    int total = 0;
    int matched = 0;
    for (int y = 0; y < h; y += step) {
      total++;
      final p = image.getPixel(x, y);
      if (p.a.toInt() <= 30) {
        matched++;
        continue;
      }
      final maxDelta = max(
        (p.r.toInt() - targetRgb[0]).abs(),
        max(
          (p.g.toInt() - targetRgb[1]).abs(),
          (p.b.toInt() - targetRgb[2]).abs(),
        ),
      );
      if (maxDelta <= tolerance) {
        matched++;
      }
    }
    return total == 0 ? 0.0 : matched / total;
  }

  static bool _isNeutralColor(List<int> rgb) {
    final maxC = max(rgb[0], max(rgb[1], rgb[2]));
    final minC = min(rgb[0], min(rgb[1], rgb[2]));
    return (maxC - minC) <= 28;
  }

  static int _colorDistSq(List<int> a, List<int> b) {
    final dr = a[0] - b[0];
    final dg = a[1] - b[1];
    final db = a[2] - b[2];
    return dr * dr + dg * dg + db * db;
  }

  /// Enhances shadow separation, midtone contrast, subtle saturation, and
  /// facial micro-sharpness so dark backgrounds/shadows do not wash out faces,
  /// skin, hair, or clothing tones.
  static img.Image _enhancePhotoClarity(img.Image source) {
    final w = source.width;
    final h = source.height;
    final hist = List<int>.filled(256, 0);
    int opaqueCount = 0;
    int darkCount = 0;
    double lumSum = 0.0;

    final stepX = max(1, w ~/ 128);
    final stepY = max(1, h ~/ 128);

    for (int y = 0; y < h; y += stepY) {
      for (int x = 0; x < w; x += stepX) {
        final p = source.getPixel(x, y);
        if (p.a.toInt() <= 30) continue;
        final lum = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b)
            .round()
            .clamp(0, 255);
        hist[lum]++;
        lumSum += lum;
        if (lum < 65) darkCount++;
        opaqueCount++;
      }
    }

    if (opaqueCount == 0) return source;

    final meanLum = lumSum / opaqueCount;
    final darkFraction = darkCount / opaqueCount;

    int pLow = 0;
    int pHigh = 255;
    int acc = 0;
    final lowTarget = (opaqueCount * 0.02).round();
    final highTarget = (opaqueCount * 0.98).round();

    bool foundLow = false;
    for (int i = 0; i < 256; i++) {
      acc += hist[i];
      if (!foundLow && acc >= lowTarget) {
        pLow = i;
        foundLow = true;
      }
      if (acc >= highTarget) {
        pHigh = i;
        break;
      }
    }

    final needsStretch = (pHigh - pLow) > 25 && (pLow > 18 || pHigh < 232);
    final span = max(1, pHigh - pLow).toDouble();

    // Preserve true original colors for well-exposed photos; only lift shadows
    // gently when an image is genuinely dark or heavily backlit.
    final isDarkPhoto = meanLum < 88 || darkFraction > 0.42;
    final double shadowGamma;
    if (meanLum < 72 || darkFraction > 0.55) {
      shadowGamma = 0.78;
    } else if (isDarkPhoto) {
      shadowGamma = 0.88;
    } else {
      shadowGamma = 1.0;
    }
    final saturationBoost = isDarkPhoto ? 1.04 : 1.015;

    final gainLut = Float64List(256);
    gainLut[0] = 1.0;
    for (int i = 1; i < 256; i++) {
      if (shadowGamma >= 0.999) {
        gainLut[i] = 1.0;
        continue;
      }
      final lum = i / 255.0;
      final gammaLum = pow(lum, shadowGamma).toDouble();
      final blend = lum >= 0.70 ? 0.15 : 0.60 * (1.0 - lum * 0.55);
      final targetLum = lum + (gammaLum - lum) * blend;
      gainLut[i] = (targetLum / lum).clamp(1.0, 1.55);
    }

    final tone = source.clone();
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final p = tone.getPixel(x, y);
        final a = p.a.toInt();
        if (a <= 30) continue;

        double r = p.r.toDouble();
        double g = p.g.toDouble();
        double b = p.b.toDouble();

        if (needsStretch) {
          final sr = ((r - pLow) / span * 255.0).clamp(0.0, 255.0);
          final sg = ((g - pLow) / span * 255.0).clamp(0.0, 255.0);
          final sb = ((b - pLow) / span * 255.0).clamp(0.0, 255.0);
          r = r * 0.75 + sr * 0.25;
          g = g * 0.75 + sg * 0.25;
          b = b * 0.75 + sb * 0.25;
        }

        final lumIdx = (0.299 * r + 0.587 * g + 0.114 * b).round().clamp(0, 255);
        final gain = gainLut[lumIdx];
        if (gain > 1.001) {
          r = (r * gain).clamp(0.0, 255.0);
          g = (g * gain).clamp(0.0, 255.0);
          b = (b * gain).clamp(0.0, 255.0);
        }

        final newLum = 0.299 * r + 0.587 * g + 0.114 * b;
        r = (newLum + (r - newLum) * saturationBoost).clamp(0.0, 255.0);
        g = (newLum + (g - newLum) * saturationBoost).clamp(0.0, 255.0);
        b = (newLum + (b - newLum) * saturationBoost).clamp(0.0, 255.0);

        tone.setPixelRgba(x, y, r.round(), g.round(), b.round(), a);
      }
    }

    // Very gentle clarity sharpening to keep eyes, lips, and edges true without halos.
    return _applySubtleClaritySharpen(tone, amount: 0.16);
  }

  static img.Image _applySubtleClaritySharpen(
    img.Image source, {
    required double amount,
  }) {
    final w = source.width;
    final h = source.height;
    if (w < 8 || h < 8) return source;

    final out = source.clone();
    for (int y = 1; y < h - 1; y++) {
      for (int x = 1; x < w - 1; x++) {
        final c = source.getPixel(x, y);
        final a = c.a.toInt();
        if (a <= 30) continue;

        final n = source.getPixel(x, y - 1);
        final s = source.getPixel(x, y + 1);
        final e = source.getPixel(x + 1, y);
        final west = source.getPixel(x - 1, y);

        final avgR = (n.r + s.r + e.r + west.r) * 0.25;
        final avgG = (n.g + s.g + e.g + west.g) * 0.25;
        final avgB = (n.b + s.b + e.b + west.b) * 0.25;

        // Clamp delta so we enhance edges without creating ringing halos.
        final dr = ((c.r - avgR) * amount).clamp(-18.0, 18.0);
        final dg = ((c.g - avgG) * amount).clamp(-18.0, 18.0);
        final db = ((c.b - avgB) * amount).clamp(-18.0, 18.0);

        final nr = (c.r + dr).round().clamp(0, 255);
        final ng = (c.g + dg).round().clamp(0, 255);
        final nb = (c.b + db).round().clamp(0, 255);
        out.setPixelRgba(x, y, nr, ng, nb, a);
      }
    }

    return out;
  }

  static List<List<int>> _sampleOpaquePixels(
    img.Image image, {
    int maxSamples = 18000,
  }) {
    final w = image.width;
    final h = image.height;
    final total = w * h;
    final stride = max(1, sqrt(total / maxSamples).ceil());

    final List<List<int>> pixels = [];
    for (int y = 0; y < h; y += stride) {
      for (int x = 0; x < w; x += stride) {
        final p = image.getPixel(x, y);
        if (p.a.toInt() > 30) {
          pixels.add([p.r.toInt(), p.g.toInt(), p.b.toInt()]);
        }
      }
    }

    if (pixels.isEmpty) {
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final p = image.getPixel(x, y);
          if (p.a.toInt() > 30) {
            pixels.add([p.r.toInt(), p.g.toInt(), p.b.toInt()]);
          }
        }
      }
    }

    return pixels;
  }

  static List<List<int>> _quantizePaletteOkLab(
    List<List<int>> rgbPixels,
    int k, {
    required bool isPhoto,
  }) {
    final Map<int, int> colorCounts = {};
    for (final p in rgbPixels) {
      final key = (p[0] << 16) | (p[1] << 8) | p[2];
      colorCounts[key] = (colorCounts[key] ?? 0) + 1;
    }

    if (colorCounts.length <= k) {
      return colorCounts.keys
          .map((key) => [(key >> 16) & 0xFF, (key >> 8) & 0xFF, key & 0xFF])
          .toList();
    }

    final uniqueLab = <_LabColor>[];
    final weights = <double>[];

    for (final entry in colorCounts.entries) {
      final r = (entry.key >> 16) & 0xFF;
      final g = (entry.key >> 8) & 0xFF;
      final b = entry.key & 0xFF;
      final lab = _rgbToOkLab(r, g, b);
      uniqueLab.add(lab);

      double w = entry.value.toDouble();
      if (isPhoto) {
        final chroma = sqrt(lab.a * lab.a + lab.b * lab.b);
        // Very gentle perceptual balance so colors match the original photo closely
        w *= (1.0 + 0.35 * chroma);
        final isSkinLike = lab.l >= 0.30 &&
            lab.l <= 0.90 &&
            lab.a >= 0.005 &&
            lab.a <= 0.14 &&
            lab.b >= 0.015 &&
            lab.b <= 0.18;
        if (isSkinLike) {
          w *= 1.15;
        }
        if (lab.l < 0.20) {
          w *= 0.88;
        }
      }
      weights.add(w);
    }

    // Deterministic weighted K-Means++ initialization
    final List<_LabColor> centroids = [];
    int firstIdx = 0;
    double bestFirstWeight = -1;
    for (int i = 0; i < uniqueLab.length; i++) {
      if (weights[i] > bestFirstWeight) {
        bestFirstWeight = weights[i];
        firstIdx = i;
      }
    }
    centroids.add(uniqueLab[firstIdx]);

    final minDistSq = List<double>.filled(uniqueLab.length, double.infinity);
    while (centroids.length < k) {
      final last = centroids.last;
      int nextIdx = 0;
      double bestScore = -1.0;

      for (int i = 0; i < uniqueLab.length; i++) {
        final d = uniqueLab[i].distSq(last);
        if (d < minDistSq[i]) {
          minDistSq[i] = d;
        }
        final score = minDistSq[i] * sqrt(weights[i]);
        if (score > bestScore) {
          bestScore = score;
          nextIdx = i;
        }
      }
      centroids.add(uniqueLab[nextIdx]);
    }

    const maxIterations = 16;
    for (int iter = 0; iter < maxIterations; iter++) {
      final sumL = List<double>.filled(k, 0.0);
      final sumA = List<double>.filled(k, 0.0);
      final sumB = List<double>.filled(k, 0.0);
      final sumW = List<double>.filled(k, 0.0);

      for (int i = 0; i < uniqueLab.length; i++) {
        final cIdx = _findClosestLabIndex(uniqueLab[i], centroids);
        final w = weights[i];
        sumL[cIdx] += uniqueLab[i].l * w;
        sumA[cIdx] += uniqueLab[i].a * w;
        sumB[cIdx] += uniqueLab[i].b * w;
        sumW[cIdx] += w;
      }

      bool changed = false;
      for (int c = 0; c < k; c++) {
        if (sumW[c] <= 0) continue;
        final next = _LabColor(
          sumL[c] / sumW[c],
          sumA[c] / sumW[c],
          sumB[c] / sumW[c],
        );
        if (next.distSq(centroids[c]) > 1e-7) {
          changed = true;
        }
        centroids[c] = next;
      }
      if (!changed) break;
    }

    // Deduplicate only visually indistinguishable centroids so rich photo palettes
    // retain smooth skin, white clothing, hair, and night-sky gradients.
    if (isPhoto && centroids.length > 6) {
      final maxPasses = max(4, centroids.length ~/ 3);
      for (int pass = 0; pass < maxPasses; pass++) {
        int mergeA = -1, mergeB = -1;
        double closestRatio = 1.0;

        for (int i = 0; i < centroids.length; i++) {
          for (int j = i + 1; j < centroids.length; j++) {
            final bothDark = centroids[i].l < 0.25 && centroids[j].l < 0.25;
            final thresholdSq = bothDark ? 0.00095 : 0.00048;
            final d = centroids[i].distSq(centroids[j]);
            if (d < thresholdSq && d / thresholdSq < closestRatio) {
              closestRatio = d / thresholdSq;
              mergeA = i;
              mergeB = j;
            }
          }
        }
        if (mergeA == -1) break;

        int worstPoint = -1;
        double worstErr = -1.0;
        for (int i = 0; i < uniqueLab.length; i++) {
          final cIdx = _findClosestLabIndex(uniqueLab[i], centroids);
          final err = uniqueLab[i].distSq(centroids[cIdx]) * sqrt(weights[i]);
          if (err > worstErr &&
              uniqueLab[i].distSq(centroids[mergeA]) > 0.0012) {
            worstErr = err;
            worstPoint = i;
          }
        }

        if (worstPoint != -1) {
          centroids[mergeB] = uniqueLab[worstPoint];
        } else {
          centroids.removeAt(mergeB);
        }
      }
    }

    final Set<int> seenRgb = {};
    final List<List<int>> result = [];
    for (final c in centroids) {
      final rgb = _okLabToRgb(c);
      final key = (rgb[0] << 16) | (rgb[1] << 8) | rgb[2];
      if (seenRgb.add(key)) {
        result.add(rgb);
      }
    }
    return result;
  }

  static int _findClosestLabIndex(_LabColor target, List<_LabColor> palette) {
    int bestIdx = 0;
    double minDist = double.infinity;
    for (int i = 0; i < palette.length; i++) {
      final d = target.distSq(palette[i]);
      if (d < minDist) {
        minDist = d;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  /// Removes isolated low-contrast 1-cell speckles using a snapshot copy while
  /// preserving high-contrast intentional features (pupils, catchlights, lines).
  static void _removeSpeckleNoise(
    List<List<int>> grid,
    int width,
    int height,
    List<_LabColor> paletteLab, {
    double maxDistSq = 0.04,
  }) {
    if (width < 3 || height < 3) return;
    final snapshot = List.generate(
      height,
      (y) => List<int>.from(grid[y]),
    );

    for (int y = 1; y < height - 1; y++) {
      for (int x = 1; x < width - 1; x++) {
        final val = snapshot[y][x];
        if (val == 0) continue;

        final neighbors = [
          snapshot[y - 1][x],
          snapshot[y + 1][x],
          snapshot[y][x - 1],
          snapshot[y][x + 1],
        ];

        final Map<int, int> counts = {};
        for (final n in neighbors) {
          if (n > 0) {
            counts[n] = (counts[n] ?? 0) + 1;
          }
        }
        if (counts.containsKey(val) || counts.isEmpty) continue;

        final best = counts.entries.reduce((a, b) => a.value > b.value ? a : b);
        if (best.value >= 3) {
          final cellLab = paletteLab[val - 1];
          final neighborLab = paletteLab[best.key - 1];
          if (cellLab.distSq(neighborLab) <= maxDistSq) {
            grid[y][x] = best.key;
          }
        }
      }
    }
  }

  // --- Perceptual OKLab <-> sRGB conversions ---

  static int _linearToSrgb(double c) {
    final clamped = c.clamp(0.0, 1.0);
    final s = clamped <= 0.0031308
        ? 12.92 * clamped
        : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055;
    return (s * 255.0).round().clamp(0, 255);
  }

  static double _cbrt(double x) {
    if (x == 0.0) return 0.0;
    return x > 0
        ? pow(x, 1.0 / 3.0).toDouble()
        : -pow(-x, 1.0 / 3.0).toDouble();
  }

  static _LabColor _rgbToOkLab(int r, int g, int b) {
    final lr = _srgbLinearLut[r.clamp(0, 255)];
    final lg = _srgbLinearLut[g.clamp(0, 255)];
    final lb = _srgbLinearLut[b.clamp(0, 255)];

    final l = _cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb);
    final m = _cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb);
    final s = _cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb);

    return _LabColor(
      0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
    );
  }

  static List<int> _okLabToRgb(_LabColor lab) {
    final l_ = lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b;
    final m_ = lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b;
    final s_ = lab.l - 0.0894841775 * lab.a - 1.2914855480 * lab.b;

    final l = l_ * l_ * l_;
    final m = m_ * m_ * m_;
    final s = s_ * s_ * s_;

    final lr = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s;
    final lg = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s;
    final lb = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s;

    return [_linearToSrgb(lr), _linearToSrgb(lg), _linearToSrgb(lb)];
  }
}
