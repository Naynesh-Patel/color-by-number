import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../models/artwork.dart';

class PixelArtPainter extends CustomPainter {
  final Artwork artwork;
  final int activeColorId;
  final double cellSize;
  final double fallbackScale;
  final TransformationController? transformationController;
  final Size viewportSize;
  final Animation<double>? pulseAnimation;
  final Animation<double>? wrongTapAnimation;
  final Set<String> hintCells;
  final Point<int>? wrongTapCell;
  final int paintRevision;
  final ui.Image? overviewImage;

  static String? _cachedKey;
  static Map<int, TextPainter> _cachedTextPainters = {};

  PixelArtPainter({
    required this.artwork,
    required this.activeColorId,
    required this.cellSize,
    this.fallbackScale = 1.0,
    this.transformationController,
    this.viewportSize = Size.zero,
    this.pulseAnimation,
    this.wrongTapAnimation,
    this.hintCells = const {},
    this.wrongTapCell,
    this.paintRevision = 0,
    this.overviewImage,
  }) : super(
          repaint: Listenable.merge([
            ?pulseAnimation,
            ?wrongTapAnimation,
            ?transformationController,
          ]),
        );

  Map<int, TextPainter> _getTextPainters(int textAlphaBucket) {
    final key =
        '${artwork.id}_${artwork.colors.length}_${cellSize.toStringAsFixed(2)}_$textAlphaBucket';
    if (_cachedKey == key) {
      return _cachedTextPainters;
    }

    final Map<int, TextPainter> painters = {};
    final textColor = const Color(0xFF3E424E).withAlpha(textAlphaBucket);

    for (final c in artwork.colors) {
      final label = '${c.id}';
      final fontSize = label.length >= 2 ? cellSize * 0.36 : cellSize * 0.46;
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: textColor,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            height: 1.0,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout();
      painters[c.id] = tp;
    }

    _cachedKey = key;
    _cachedTextPainters = painters;
    return painters;
  }

  /// Extracts the true 2D XY scale from [matrix], ignoring Z scale (which
  /// stays `1.0` if a matrix only scaled X/Y and breaks `getMaxScaleOnAxis()`).
  static double extract2DScale(Matrix4 matrix) {
    final sx = matrix.storage[0];
    final sy = matrix.storage[1];
    final scale = sqrt(sx * sx + sy * sy);
    return scale.isFinite ? scale : 1.0;
  }

  /// Computes the visible scene rect in canvas coordinates for viewport culling.
  Rect computeVisibleRect(int width, int height) {
    final maxW = width * cellSize;
    final maxH = height * cellSize;
    if (transformationController == null || viewportSize.isEmpty) {
      return Rect.fromLTWH(0, 0, maxW, maxH);
    }

    final matrix = transformationController!.value;
    final scale = extract2DScale(matrix);
    if (scale <= 0.0001) {
      return Rect.fromLTWH(0, 0, maxW, maxH);
    }

    final tx = matrix.storage[12];
    final ty = matrix.storage[13];

    final margin = cellSize * 2.0;
    final left = ((-tx) / scale - margin).clamp(0.0, maxW);
    final top = ((-ty) / scale - margin).clamp(0.0, maxH);
    final right = ((viewportSize.width - tx) / scale + margin).clamp(0.0, maxW);
    final bottom = ((viewportSize.height - ty) / scale + margin).clamp(0.0, maxH);
    return Rect.fromLTRB(left, top, right, bottom);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final width = artwork.width;
    final height = artwork.height;
    final currentScale = transformationController != null
        ? extract2DScale(transformationController!.value).clamp(0.02, 12.0)
        : fallbackScale;
    final effectiveCellPx = cellSize * currentScale;
    final pulse = pulseAnimation?.value ?? 0.0;

    final visible = computeVisibleRect(width, height);
    final startX = (visible.left / cellSize).floor().clamp(0, width - 1);
    final startY = (visible.top / cellSize).floor().clamp(0, height - 1);
    final endX = (visible.right / cellSize).ceil().clamp(startX + 1, width);
    final endY = (visible.bottom / cellSize).ceil().clamp(startY + 1, height);

    final useFastOverview =
        overviewImage != null && effectiveCellPx < 6.0 && (width * height > 2500);

    if (useFastOverview) {
      final src = Rect.fromLTWH(
        0,
        0,
        overviewImage!.width.toDouble(),
        overviewImage!.height.toDouble(),
      );
      final dst = Rect.fromLTWH(0, 0, width * cellSize, height * cellSize);
      canvas.drawImageRect(
        overviewImage!,
        src,
        dst,
        Paint()
          ..filterQuality = FilterQuality.none
          ..isAntiAlias = false,
      );

      // Optional subtle line-based grid overlay when cells are >= 3px on screen
      // (only width + height drawLine calls, fast even on 260x340 grids).
      if (effectiveCellPx >= 3.0) {
        final gridAlpha =
            (((effectiveCellPx - 3.0) / 3.5).clamp(0.0, 1.0) * 90).round();
        final linePaint = Paint()
          ..color = const Color(0xFF8C93A6).withAlpha(gridAlpha)
          ..strokeWidth = (0.45 / currentScale).clamp(0.15, 0.7);
        final topY = startY * cellSize;
        final botY = endY * cellSize;
        final leftX = startX * cellSize;
        final rightX = endX * cellSize;
        for (int x = startX; x <= endX; x++) {
          final px = x * cellSize;
          canvas.drawLine(Offset(px, topY), Offset(px, botY), linePaint);
        }
        for (int y = startY; y <= endY; y++) {
          final py = y * cellSize;
          canvas.drawLine(Offset(leftX, py), Offset(rightX, py), linePaint);
        }
      }
    } else {
      final Paint emptyPaint = Paint()
        ..color = const Color(0xFFF3F4F8)
        ..style = PaintingStyle.fill
        ..isAntiAlias = false;

      final bool showGridLines = effectiveCellPx >= 2.8;
      final int gridAlpha = !showGridLines
          ? 0
          : (((effectiveCellPx - 2.8) / 5.2).clamp(0.0, 1.0) * 215).round();
      final Paint borderPaint = Paint()
        ..color = const Color(0xFFCBD0DE).withAlpha(gridAlpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (0.65 / currentScale).clamp(0.2, 0.9);

      final Paint highlightFillPaint = Paint()
        ..color = const Color(0xFFFFF176).withValues(alpha: 0.45 + 0.30 * pulse)
        ..style = PaintingStyle.fill
        ..isAntiAlias = false;

      final Paint activeBorderPaint = Paint()
        ..color = const Color(0xFFFFA000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (1.3 / currentScale).clamp(0.35, 1.6);

      final bool showNumbers = effectiveCellPx >= 6.5;
      final int rawTextAlpha = !showNumbers
          ? 0
          : (((effectiveCellPx - 6.5) / 4.5).clamp(0.0, 1.0) * 238).round();
      final int textAlphaBucket = !showNumbers
          ? 0
          : (((rawTextAlpha + 15) ~/ 16) * 16).clamp(16, 255);
      final Map<int, TextPainter> textPainters =
          showNumbers ? _getTextPainters(textAlphaBucket) : const {};

      final Map<int, Paint> fillPaintMap = {
        for (final c in artwork.colors)
          c.id: (Paint()
            ..color = c.color
            ..style = PaintingStyle.fill
            ..isAntiAlias = false),
      };
      final Paint fallbackFillPaint = Paint()
        ..color = Colors.grey
        ..style = PaintingStyle.fill
        ..isAntiAlias = false;

      // Pass 1: Visible unfilled cells (background, active highlight, fading grid & numbers)
      for (int y = startY; y < endY; y++) {
        final top = y * cellSize;
        final bottom = (y + 1) * cellSize;
        final row = artwork.cells[y];

        for (int x = startX; x < endX; x++) {
          final cell = row[x];
          final colorId = cell.targetColorIndex;
          if (colorId == 0 || cell.isFilled) continue;

          final left = x * cellSize;
          final right = (x + 1) * cellSize;
          final rect = Rect.fromLTRB(left, top, right, bottom);

          final isSelectedColor = colorId == activeColorId;
          canvas.drawRect(rect, emptyPaint);
          if (isSelectedColor) {
            canvas.drawRect(rect, highlightFillPaint);
            if (effectiveCellPx >= 3.5) {
              canvas.drawRect(rect, activeBorderPaint);
            }
          } else if (showGridLines) {
            canvas.drawRect(rect, borderPaint);
          }

          if (showNumbers) {
            final tp = textPainters[colorId];
            if (tp != null) {
              final offset = Offset(
                left + (cellSize - tp.width) / 2,
                top + (cellSize - tp.height) / 2,
              );
              tp.paint(canvas, offset);
            }
          }
        }
      }

      // Pass 2: Visible filled cells drawn solidly with isAntiAlias = false on exact
      // shared boundaries so adjacent cells have zero gaps, never bleed into
      // unfilled neighbors, and cleanly hide numbers/grid lines once colored.
      for (int y = startY; y < endY; y++) {
        final top = y * cellSize;
        final bottom = (y + 1) * cellSize;
        final row = artwork.cells[y];

        for (int x = startX; x < endX; x++) {
          final cell = row[x];
          final colorId = cell.targetColorIndex;
          if (colorId == 0 || !cell.isFilled) continue;

          final left = x * cellSize;
          final right = (x + 1) * cellSize;
          final rect = Rect.fromLTRB(left, top, right, bottom);
          canvas.drawRect(rect, fillPaintMap[colorId] ?? fallbackFillPaint);
        }
      }
    }

    // Pass 3: Hint markers (only on unfilled cells) & wrong-tap highlight
    if (hintCells.isNotEmpty) {
      final Paint hintGlowPaint = Paint()
        ..color = const Color(0xFFFF1744)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (2.6 / currentScale).clamp(0.9, 3.2);
      for (final key in hintCells) {
        final parts = key.split(',');
        if (parts.length != 2) continue;
        final hx = int.tryParse(parts[0]);
        final hy = int.tryParse(parts[1]);
        if (hx == null || hy == null || !artwork.inBounds(hx, hy)) continue;
        if (hx < startX || hx >= endX || hy < startY || hy >= endY) continue;
        final cell = artwork.cells[hy][hx];
        if (cell.targetColorIndex == 0 || cell.isFilled) continue;

        final rect = Rect.fromLTRB(
          hx * cellSize,
          hy * cellSize,
          (hx + 1) * cellSize,
          (hy + 1) * cellSize,
        );
        canvas.drawRect(rect.inflate(0.8), hintGlowPaint);
      }
    }

    final wrongIntensity = wrongTapCell != null && wrongTapAnimation != null
        ? (1.0 - wrongTapAnimation!.value).clamp(0.0, 1.0)
        : 0.0;
    if (wrongTapCell != null &&
        wrongIntensity > 0.0 &&
        artwork.inBounds(wrongTapCell!.x, wrongTapCell!.y)) {
      final rect = Rect.fromLTRB(
        wrongTapCell!.x * cellSize,
        wrongTapCell!.y * cellSize,
        (wrongTapCell!.x + 1) * cellSize,
        (wrongTapCell!.y + 1) * cellSize,
      );
      final wrongFill = Paint()
        ..color = Colors.redAccent.withValues(alpha: 0.42 * wrongIntensity)
        ..style = PaintingStyle.fill;
      final wrongStroke = Paint()
        ..color = Colors.red.withValues(alpha: 0.95 * wrongIntensity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (2.4 / currentScale).clamp(0.9, 3.2);
      canvas.drawRect(rect, wrongFill);
      canvas.drawRect(rect, wrongStroke);
    }
  }

  @override
  bool shouldRepaint(covariant PixelArtPainter oldDelegate) {
    return oldDelegate.artwork != artwork ||
        oldDelegate.paintRevision != paintRevision ||
        oldDelegate.activeColorId != activeColorId ||
        oldDelegate.cellSize != cellSize ||
        oldDelegate.viewportSize != viewportSize ||
        oldDelegate.transformationController != transformationController ||
        oldDelegate.overviewImage != overviewImage ||
        oldDelegate.hintCells.length != hintCells.length ||
        oldDelegate.wrongTapCell != wrongTapCell;
  }
}
