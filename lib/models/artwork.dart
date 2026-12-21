import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';

class PixelColor {
  final int id; // 1-based index (1, 2, 3...)
  final Color color;
  final String name;

  const PixelColor({
    required this.id,
    required this.color,
    this.name = '',
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'color': color.toARGB32(),
    'name': name,
  };

  factory PixelColor.fromJson(Map<String, dynamic> json) {
    return PixelColor(
      id: json['id'] as int,
      color: Color(json['color'] as int),
      name: json['name'] as String? ?? '',
    );
  }
}

/// Represents a single cell in the Color-by-Number grid with its target
/// palette color index (0 = empty/transparent) and fill state.
class ArtworkCell {
  final int targetColorIndex;
  bool isFilled;

  ArtworkCell({
    required this.targetColorIndex,
    bool? isFilled,
  }) : isFilled = targetColorIndex == 0 ? true : (isFilled ?? false);
}

class Artwork {
  final String id;
  final String title;
  final String category;
  final int width;
  final int height;
  final List<PixelColor> colors;
  final List<List<ArtworkCell>> cells;
  final bool isCustom;
  final String? previewAsset;
  final Uint8List? originalImageBytes;

  // O(1) cached counters kept strictly in sync with [cells]
  int _totalPaintable = 0;
  int _coloredPaintable = 0;
  final Map<int, int> _totalByColor = {};
  final Map<int, int> _remainingByColor = {};

  Artwork({
    required this.id,
    required this.title,
    required this.category,
    required this.width,
    required this.height,
    required this.colors,
    List<List<int>>? grid,
    List<List<bool>>? coloredGrid,
    List<List<ArtworkCell>>? cells,
    this.isCustom = false,
    this.previewAsset,
    this.originalImageBytes,
  }) : cells = cells ?? _buildCells(width, height, grid, coloredGrid) {
    _rebuildCounters();
  }

  static List<List<ArtworkCell>> _buildCells(
    int width,
    int height,
    List<List<int>>? grid,
    List<List<bool>>? coloredGrid,
  ) {
    if (grid == null) {
      return List.generate(
        height,
        (_) => List.generate(
          width,
          (_) => ArtworkCell(targetColorIndex: 0, isFilled: true),
        ),
      );
    }

    return List.generate(height, (y) {
      final row = y < grid.length ? grid[y] : const <int>[];
      final boolRow = (coloredGrid != null && y < coloredGrid.length)
          ? coloredGrid[y]
          : null;
      return List.generate(width, (x) {
        final target = x < row.length ? row[x] : 0;
        final filled = target == 0
            ? true
            : (boolRow != null && x < boolRow.length ? boolRow[x] : false);
        return ArtworkCell(targetColorIndex: target, isFilled: filled);
      });
    });
  }

  void _rebuildCounters() {
    _totalPaintable = 0;
    _coloredPaintable = 0;
    _totalByColor.clear();
    _remainingByColor.clear();

    for (final c in colors) {
      _totalByColor[c.id] = 0;
      _remainingByColor[c.id] = 0;
    }

    for (int y = 0; y < height; y++) {
      final row = cells[y];
      for (int x = 0; x < width; x++) {
        final cell = row[x];
        final id = cell.targetColorIndex;
        if (id <= 0) continue;
        _totalPaintable++;
        _totalByColor[id] = (_totalByColor[id] ?? 0) + 1;
        if (cell.isFilled) {
          _coloredPaintable++;
        } else {
          _remainingByColor[id] = (_remainingByColor[id] ?? 0) + 1;
        }
      }
    }
  }

  /// Compatibility getter exposing target color indices per cell.
  List<List<int>> get grid => List.generate(
    height,
    (y) => List.generate(width, (x) => cells[y][x].targetColorIndex),
  );

  /// Compatibility getter exposing fill states per cell.
  List<List<bool>> get coloredGrid => List.generate(
    height,
    (y) => List.generate(width, (x) => cells[y][x].isFilled),
  );

  bool inBounds(int x, int y) => x >= 0 && x < width && y >= 0 && y < height;

  int targetColorAt(int x, int y) => cells[y][x].targetColorIndex;

  bool isCellFilled(int x, int y) => cells[y][x].isFilled;

  void setCellFilled(int x, int y, bool value) {
    if (!inBounds(x, y)) return;
    final cell = cells[y][x];
    if (cell.targetColorIndex <= 0) {
      cell.isFilled = true;
      return;
    }
    if (cell.isFilled == value) return;
    cell.isFilled = value;
    final id = cell.targetColorIndex;
    if (value) {
      _coloredPaintable++;
      _remainingByColor[id] = max(0, (_remainingByColor[id] ?? 0) - 1);
    } else {
      _coloredPaintable = max(0, _coloredPaintable - 1);
      _remainingByColor[id] = (_remainingByColor[id] ?? 0) + 1;
    }
  }

  /// Attempts to fill a single cell if it matches [selectedColorId] and is not
  /// yet filled. Returns `true` if the cell state changed.
  bool tryFillCell(int x, int y, int selectedColorId) {
    if (!inBounds(x, y)) return false;
    final cell = cells[y][x];
    if (cell.targetColorIndex <= 0 || cell.isFilled) return false;
    if (cell.targetColorIndex != selectedColorId) return false;
    cell.isFilled = true;
    _coloredPaintable++;
    _remainingByColor[selectedColorId] =
        max(0, (_remainingByColor[selectedColorId] ?? 0) - 1);
    return true;
  }

  /// Flood-fills a 4-connected region starting at ([startX], [startY]) only
  /// across unfilled cells whose [ArtworkCell.targetColorIndex] matches
  /// [selectedColorId], preventing any bleeding across color boundaries.
  List<Point<int>> floodFillRegion(
    int startX,
    int startY,
    int selectedColorId,
  ) {
    if (!inBounds(startX, startY)) return const [];
    final startCell = cells[startY][startX];
    if (startCell.targetColorIndex <= 0 ||
        startCell.isFilled ||
        startCell.targetColorIndex != selectedColorId) {
      return const [];
    }

    final List<Point<int>> filledPoints = [];
    final List<Point<int>> queue = [Point(startX, startY)];
    startCell.isFilled = true;

    int head = 0;
    while (head < queue.length) {
      final p = queue[head++];
      filledPoints.add(p);

      final px = p.x;
      final py = p.y;
      if (px + 1 < width) {
        final n = cells[py][px + 1];
        if (!n.isFilled && n.targetColorIndex == selectedColorId) {
          n.isFilled = true;
          queue.add(Point(px + 1, py));
        }
      }
      if (px - 1 >= 0) {
        final n = cells[py][px - 1];
        if (!n.isFilled && n.targetColorIndex == selectedColorId) {
          n.isFilled = true;
          queue.add(Point(px - 1, py));
        }
      }
      if (py + 1 < height) {
        final n = cells[py + 1][px];
        if (!n.isFilled && n.targetColorIndex == selectedColorId) {
          n.isFilled = true;
          queue.add(Point(px, py + 1));
        }
      }
      if (py - 1 >= 0) {
        final n = cells[py - 1][px];
        if (!n.isFilled && n.targetColorIndex == selectedColorId) {
          n.isFilled = true;
          queue.add(Point(px, py - 1));
        }
      }
    }

    final count = filledPoints.length;
    _coloredPaintable += count;
    _remainingByColor[selectedColorId] =
        max(0, (_remainingByColor[selectedColorId] ?? 0) - count);
    return filledPoints;
  }

  int get totalPaintablePixels => _totalPaintable;

  int get coloredPixelsCount => _coloredPaintable;

  int get remainingPaintablePixels => _totalPaintable - _coloredPaintable;

  double get progress {
    if (_totalPaintable == 0) return 1.0;
    return _coloredPaintable / _totalPaintable;
  }

  bool get isCompleted => _coloredPaintable >= _totalPaintable;

  int getRemainingCountForColor(int colorId) => _remainingByColor[colorId] ?? 0;

  int getTotalCountForColor(int colorId) => _totalByColor[colorId] ?? 0;

  bool isColorCompleted(int colorId) => getRemainingCountForColor(colorId) == 0;

  void resetProgress() {
    for (int y = 0; y < height; y++) {
      final row = cells[y];
      for (int x = 0; x < width; x++) {
        final cell = row[x];
        cell.isFilled = cell.targetColorIndex == 0;
      }
    }
    _coloredPaintable = 0;
    _remainingByColor
      ..clear()
      ..addAll(_totalByColor);
  }

  /// Encodes fill state of every cell as a compact bit-packed Base64 string
  /// (36x smaller than JSON booleans, preventing web localStorage overflow).
  String exportProgressB64() {
    final total = width * height;
    final packed = Uint8List((total + 7) >> 3);
    int idx = 0;
    for (int y = 0; y < height; y++) {
      final row = cells[y];
      for (int x = 0; x < width; x++) {
        if (row[x].isFilled) {
          packed[idx >> 3] |= 1 << (idx & 7);
        }
        idx++;
      }
    }
    return base64Encode(packed);
  }

  /// Restores fill states from a bit-packed Base64 string created by
  /// [exportProgressB64], keeping transparent cells filled and refreshing counters.
  void importProgressB64(String b64) {
    final packed = base64Decode(b64);
    final maxBits = packed.length * 8;
    int idx = 0;
    for (int y = 0; y < height; y++) {
      final row = cells[y];
      for (int x = 0; x < width; x++) {
        final cell = row[x];
        if (cell.targetColorIndex == 0) {
          cell.isFilled = true;
        } else if (idx < maxBits) {
          cell.isFilled = ((packed[idx >> 3] >> (idx & 7)) & 1) == 1;
        }
        idx++;
      }
    }
    _rebuildCounters();
  }

  Map<String, dynamic> toJson() {
    final canPackBytes = colors.length <= 255;
    if (canPackBytes) {
      final gridBytes = Uint8List(width * height);
      int idx = 0;
      for (int y = 0; y < height; y++) {
        final row = cells[y];
        for (int x = 0; x < width; x++) {
          gridBytes[idx++] = row[x].targetColorIndex.clamp(0, 255);
        }
      }
      return {
        'id': id,
        'title': title,
        'category': category,
        'width': width,
        'height': height,
        'colors': colors.map((c) => c.toJson()).toList(),
        'gridB64': base64Encode(gridBytes),
        'filledB64': exportProgressB64(),
        'isCustom': isCustom,
        if (previewAsset != null) 'previewAsset': previewAsset,
        if (originalImageBytes != null)
          'originalImageB64': base64Encode(originalImageBytes!),
      };
    }

    return {
      'id': id,
      'title': title,
      'category': category,
      'width': width,
      'height': height,
      'colors': colors.map((c) => c.toJson()).toList(),
      'grid': grid,
      'coloredGrid': coloredGrid,
      'isCustom': isCustom,
      if (previewAsset != null) 'previewAsset': previewAsset,
      if (originalImageBytes != null)
        'originalImageB64': base64Encode(originalImageBytes!),
    };
  }

  factory Artwork.fromJson(Map<String, dynamic> json) {
    final width = json['width'] as int;
    final height = json['height'] as int;
    final colorsRaw = (json['colors'] as List)
        .map((c) => PixelColor.fromJson(c as Map<String, dynamic>))
        .toList();

    Uint8List? decodedOriginal;
    if (json['originalImageB64'] is String) {
      try {
        decodedOriginal = base64Decode(json['originalImageB64'] as String);
      } catch (_) {}
    }

    if (json['gridB64'] is String) {
      final gridBytes = base64Decode(json['gridB64'] as String);
      if (width <= 0 || height <= 0 || gridBytes.length != width * height) {
        throw FormatException(
          'gridB64 length ${gridBytes.length} does not match ${width}x$height',
        );
      }
      final gridRaw = List.generate(height, (y) {
        final base = y * width;
        return List.generate(width, (x) => gridBytes[base + x]);
      });
      final art = Artwork(
        id: json['id'] as String,
        title: json['title'] as String,
        category: json['category'] as String,
        width: width,
        height: height,
        colors: colorsRaw,
        grid: gridRaw,
        isCustom: json['isCustom'] as bool? ?? false,
        previewAsset: json['previewAsset'] as String?,
        originalImageBytes: decodedOriginal,
      );
      if (json['filledB64'] is String) {
        art.importProgressB64(json['filledB64'] as String);
      }
      return art;
    }

    final gridRaw = (json['grid'] as List)
        .map((row) => (row as List).map((c) => c as int).toList())
        .toList();
    final coloredRaw = json['coloredGrid'] is List
        ? (json['coloredGrid'] as List)
            .map((row) => (row as List).map((c) => c as bool).toList())
            .toList()
        : null;

    return Artwork(
      id: json['id'] as String,
      title: json['title'] as String,
      category: json['category'] as String,
      width: width,
      height: height,
      colors: colorsRaw,
      grid: gridRaw,
      coloredGrid: coloredRaw,
      isCustom: json['isCustom'] as bool? ?? false,
      previewAsset: json['previewAsset'] as String?,
      originalImageBytes: decodedOriginal,
    );
  }
}
