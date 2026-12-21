import 'package:flutter/material.dart';
import '../models/artwork.dart';

class ArtworkThumbnailPainter extends CustomPainter {
  final Artwork artwork;
  final bool showFullColor;
  final bool showUncolored;
  final bool drawGridLines;
  final int revision;

  ArtworkThumbnailPainter({
    required this.artwork,
    this.showFullColor = false,
    this.showUncolored = false,
    this.drawGridLines = false,
    this.revision = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cellW = size.width / artwork.width;
    final cellH = size.height / artwork.height;
    final drawCellBorders = showUncolored ? cellW >= 2.2 : cellW >= 3.5;

    final Map<int, Paint> fillPaints = {
      for (final c in artwork.colors)
        c.id: (Paint()
          ..color = c.color
          ..style = PaintingStyle.fill
          ..isAntiAlias = false),
    };
    final Paint fallbackPaint = Paint()
      ..color = Colors.grey
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;

    final Paint emptyPaint = Paint()
      ..color = const Color(0xFFE6E9F2)
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;
    final Paint emptyAltPaint = Paint()
      ..color = const Color(0xFFF3F5FA)
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;
    final Paint borderPaint = Paint()
      ..color = const Color(0xFFCDD3E2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = cellW >= 4.0 ? 0.5 : 0.35;
    final Paint coloredGridPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.45;

    for (int y = 0; y < artwork.height; y++) {
      final top = y * cellH;
      final bottom = (y + 1) * cellH;
      final row = artwork.cells[y];

      for (int x = 0; x < artwork.width; x++) {
        final cell = row[x];
        final colorId = cell.targetColorIndex;
        if (colorId == 0) continue;

        final rect = Rect.fromLTRB(x * cellW, top, (x + 1) * cellW, bottom);
        final isColored = !showUncolored && (cell.isFilled || showFullColor);

        if (isColored) {
          canvas.drawRect(rect, fillPaints[colorId] ?? fallbackPaint);
          if (drawGridLines && cellW >= 2.2) {
            canvas.drawRect(rect, coloredGridPaint);
          }
        } else {
          final useAlt = showUncolored && !drawCellBorders && ((x + y) & 1) == 1;
          canvas.drawRect(rect, useAlt ? emptyAltPaint : emptyPaint);
          if (drawCellBorders) {
            canvas.drawRect(rect, borderPaint);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant ArtworkThumbnailPainter oldDelegate) {
    return oldDelegate.artwork != artwork ||
        oldDelegate.showFullColor != showFullColor ||
        oldDelegate.showUncolored != showUncolored ||
        oldDelegate.drawGridLines != drawGridLines ||
        oldDelegate.revision != revision;
  }
}
