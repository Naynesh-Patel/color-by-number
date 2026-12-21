import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../models/artwork.dart';
import '../painters/artwork_thumbnail_painter.dart';
import '../services/image_converter_service.dart';
import '../widgets/before_after_grid_slider.dart';

class ImagePrepareScreen extends StatefulWidget {
  final Uint8List imageBytes;
  final ImageAnalysisResult initialAnalysis;

  const ImagePrepareScreen({
    super.key,
    required this.imageBytes,
    required this.initialAnalysis,
  });

  @override
  State<ImagePrepareScreen> createState() => _ImagePrepareScreenState();
}

enum _CropHandle { none, move, topLeft, topRight, bottomLeft, bottomRight }

class _ImagePrepareScreenState extends State<ImagePrepareScreen> {
  late ImageAnalysisResult _analysis;
  late ImageKind _selectedKind;
  late int _resolution;
  late int _maxColors;
  bool _autoTrimBorders = true;
  bool _isBusy = false;
  bool _showGridPreview = false;
  Artwork? _previewArtwork;
  Uint8List? _previewCroppedPhotoBytes;

  // Normalized crop rectangle in 0.0..1.0 coordinates of the displayed (trimmed) image.
  Rect _cropRect = const Rect.fromLTRB(0, 0, 1, 1);

  final TextEditingController _titleController =
      TextEditingController(text: 'My Photo Art');

  // Interactive drag tracking
  _CropHandle _activeHandle = _CropHandle.none;
  Offset? _dragStartGlobal;
  Rect? _dragStartCrop;

  @override
  void initState() {
    super.initState();
    _analysis = widget.initialAnalysis;
    _selectedKind = ImageKind.photo;
    _resolution = 280;
    _maxColors = 80;
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  void _invalidatePreview() {
    _previewArtwork = null;
    _previewCroppedPhotoBytes = null;
    _showGridPreview = false;
  }

  Size _computePreviewGridSize() {
    final cropW = (_analysis.croppedWidth * _cropRect.width).round().clamp(1, 10000);
    final cropH = (_analysis.croppedHeight * _cropRect.height).round().clamp(1, 10000);
    return ImageConverterService.computeGridDimensions(
      cropW,
      cropH,
      targetWidth: _resolution,
    );
  }

  void _resetToFullFrame() {
    setState(() {
      _invalidatePreview();
      _cropRect = const Rect.fromLTRB(0, 0, 1, 1);
    });
  }

  void _applyPreset(ImageKind kind, int resolution, int colors) {
    setState(() {
      _invalidatePreview();
      _selectedKind = kind;
      _resolution = resolution;
      _maxColors = colors;
    });
  }

  Future<void> _toggleAutoTrim(bool value) async {
    setState(() {
      _autoTrimBorders = value;
      _isBusy = true;
      _invalidatePreview();
    });
    try {
      final updated = await ImageConverterService.analyzeImage(
        widget.imageBytes,
        autoTrimBorders: value,
      );
      if (!mounted) return;
      setState(() {
        _analysis = updated;
        _cropRect = const Rect.fromLTRB(0, 0, 1, 1);
        _selectedKind = ImageKind.photo;
        _resolution = 280;
        _maxColors = 80;
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update image: $e')),
      );
    }
  }

  Future<void> _toggleGridPreview() async {
    if (_showGridPreview) {
      setState(() => _showGridPreview = false);
      return;
    }

    setState(() => _isBusy = true);
    try {
      final art = await ImageConverterService.convertImageToArtwork(
        bytes: widget.imageBytes,
        title: _titleController.text,
        targetResolution: _resolution,
        maxColors: _maxColors,
        autoTrimBorders: _autoTrimBorders,
        cropRect: _cropRect,
        forceKind: _selectedKind,
      );
      final croppedPhotoBytes = ImageConverterService.extractCroppedPreviewBytes(
        _analysis.previewPngBytes,
        _cropRect,
      );
      if (!mounted) return;
      setState(() {
        _previewArtwork = art;
        _previewCroppedPhotoBytes = croppedPhotoBytes;
        _showGridPreview = true;
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Preview failed: $e')),
      );
    }
  }

  Future<void> _generateAndStart() async {
    setState(() => _isBusy = true);
    try {
      // Always generate fresh from raw bytes so previous preview/state never lingers.
      final art = await ImageConverterService.convertImageToArtwork(
        bytes: widget.imageBytes,
        title: _titleController.text,
        targetResolution: _resolution,
        maxColors: _maxColors,
        autoTrimBorders: _autoTrimBorders,
        cropRect: _cropRect,
        forceKind: _selectedKind,
      );
      if (!mounted) return;
      Navigator.pop(context, art);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isBusy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error generating artwork: $e')),
      );
    }
  }

  Rect _fitImageRect(BoxConstraints constraints) {
    final maxW = constraints.maxWidth;
    final maxH = constraints.maxHeight;
    final imgAspect = _analysis.croppedWidth / max(1, _analysis.croppedHeight);
    double w = maxW;
    double h = w / imgAspect;
    if (h > maxH) {
      h = maxH;
      w = h * imgAspect;
    }
    final left = (maxW - w) / 2;
    final top = (maxH - h) / 2;
    return Rect.fromLTWH(left, top, w, h);
  }

  _CropHandle _hitTestHandle(Offset localInImage, Rect cropPx) {
    const cornerRadius = 26.0;
    if ((localInImage - cropPx.topLeft).distance <= cornerRadius) {
      return _CropHandle.topLeft;
    }
    if ((localInImage - cropPx.topRight).distance <= cornerRadius) {
      return _CropHandle.topRight;
    }
    if ((localInImage - cropPx.bottomLeft).distance <= cornerRadius) {
      return _CropHandle.bottomLeft;
    }
    if ((localInImage - cropPx.bottomRight).distance <= cornerRadius) {
      return _CropHandle.bottomRight;
    }
    if (cropPx.contains(localInImage)) {
      return _CropHandle.move;
    }
    return _CropHandle.none;
  }

  void _onCropPanStart(DragStartDetails details, Rect imgRect) {
    if (_showGridPreview || _isBusy) return;
    final localInImage = details.localPosition - imgRect.topLeft;
    final cropPx = Rect.fromLTRB(
      _cropRect.left * imgRect.width,
      _cropRect.top * imgRect.height,
      _cropRect.right * imgRect.width,
      _cropRect.bottom * imgRect.height,
    );
    _activeHandle = _hitTestHandle(localInImage, cropPx);
    _dragStartGlobal = details.globalPosition;
    _dragStartCrop = _cropRect;
  }

  void _onCropPanUpdate(DragUpdateDetails details, Rect imgRect) {
    if (_activeHandle == _CropHandle.none ||
        _dragStartGlobal == null ||
        _dragStartCrop == null ||
        imgRect.width <= 0 ||
        imgRect.height <= 0) {
      return;
    }

    final delta = details.globalPosition - _dragStartGlobal!;
    final dx = delta.dx / imgRect.width;
    final dy = delta.dy / imgRect.height;
    const minSize = 0.15;

    final start = _dragStartCrop!;
    double left = start.left;
    double top = start.top;
    double right = start.right;
    double bottom = start.bottom;

    switch (_activeHandle) {
      case _CropHandle.move:
        final w = start.width;
        final h = start.height;
        left = (start.left + dx).clamp(0.0, 1.0 - w);
        top = (start.top + dy).clamp(0.0, 1.0 - h);
        right = left + w;
        bottom = top + h;
        break;
      case _CropHandle.topLeft:
        left = (start.left + dx).clamp(0.0, start.right - minSize);
        top = (start.top + dy).clamp(0.0, start.bottom - minSize);
        break;
      case _CropHandle.topRight:
        right = (start.right + dx).clamp(start.left + minSize, 1.0);
        top = (start.top + dy).clamp(0.0, start.bottom - minSize);
        break;
      case _CropHandle.bottomLeft:
        left = (start.left + dx).clamp(0.0, start.right - minSize);
        bottom = (start.bottom + dy).clamp(start.top + minSize, 1.0);
        break;
      case _CropHandle.bottomRight:
        right = (start.right + dx).clamp(start.left + minSize, 1.0);
        bottom = (start.bottom + dy).clamp(start.top + minSize, 1.0);
        break;
      case _CropHandle.none:
        return;
    }

    setState(() {
      _invalidatePreview();
      _cropRect = Rect.fromLTRB(left, top, right, bottom);
    });
  }

  void _onCropPanEnd(DragEndDetails details) {
    _activeHandle = _CropHandle.none;
    _dragStartGlobal = null;
    _dragStartCrop = null;
  }

  @override
  Widget build(BuildContext context) {
    final gridSize = _computePreviewGridSize();
    final gridW = gridSize.width.round();
    final gridH = gridSize.height.round();
    final isCropped = _cropRect.left > 0.005 ||
        _cropRect.top > 0.005 ||
        _cropRect.right < 0.995 ||
        _cropRect.bottom < 0.995;

    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FC),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Frame & Detail Settings',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 18,
            color: Color(0xFF2D3436),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: _isBusy ? null : _toggleGridPreview,
            icon: Icon(
              _showGridPreview ? Icons.crop : Icons.grid_on,
              size: 18,
            ),
            label: Text(_showGridPreview ? 'Crop' : 'Preview'),
          ),
        ],
      ),
      body: Column(
        children: [
          // Top interactive crop or quantized grid preview area
          Expanded(
            flex: 5,
            child: Container(
              width: double.infinity,
              color: const Color(0xFF1F222A),
              padding: const EdgeInsets.all(14),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (_showGridPreview && _previewArtwork != null)
                    AspectRatio(
                      aspectRatio:
                          _previewArtwork!.width / max(1, _previewArtwork!.height),
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.3),
                              blurRadius: 12,
                            ),
                          ],
                        ),
                        child: BeforeAfterGridSlider(
                          key: ValueKey(
                            'upload_split_${_previewArtwork!.id}_${_resolution}_$_maxColors',
                          ),
                          initialSplit: 0.5,
                          autoSweepOnMount: false,
                          beforeLabel: 'Original',
                          afterLabel: 'Grid',
                          beforeWidget: _previewCroppedPhotoBytes != null
                              ? Image.memory(
                                  _previewCroppedPhotoBytes!,
                                  fit: BoxFit.fill,
                                  gaplessPlayback: true,
                                )
                              : CustomPaint(
                                  painter: ArtworkThumbnailPainter(
                                    artwork: _previewArtwork!,
                                    showFullColor: false,
                                  ),
                                ),
                          afterWidget: CustomPaint(
                            painter: ArtworkThumbnailPainter(
                              artwork: _previewArtwork!,
                              showFullColor: true,
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final imgRect = _fitImageRect(constraints);
                        final cropPx = Rect.fromLTRB(
                          imgRect.left + _cropRect.left * imgRect.width,
                          imgRect.top + _cropRect.top * imgRect.height,
                          imgRect.left + _cropRect.right * imgRect.width,
                          imgRect.top + _cropRect.bottom * imgRect.height,
                        );

                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onPanStart: (d) => _onCropPanStart(d, imgRect),
                          onPanUpdate: (d) => _onCropPanUpdate(d, imgRect),
                          onPanEnd: _onCropPanEnd,
                          child: Stack(
                            children: [
                              Positioned.fromRect(
                                rect: imgRect,
                                child: Image.memory(
                                  _analysis.previewPngBytes,
                                  fit: BoxFit.fill,
                                  gaplessPlayback: true,
                                ),
                              ),
                              Positioned.fill(
                                child: CustomPaint(
                                  painter: _CropOverlayPainter(
                                    imageRect: imgRect,
                                    cropRectPx: cropPx,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  Positioned(
                    left: 8,
                    top: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        _showGridPreview
                            ? 'Result preview: ${_previewArtwork!.width}×${_previewArtwork!.height} · ${_previewArtwork!.colors.length} colors'
                            : (_analysis.wasBorderTrimmed
                                ? 'Margins trimmed · Drag corners to crop face/subject'
                                : 'Drag corners or box to focus on subject/face'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                  if (_isBusy)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.8,
                      ),
                    ),
                ],
              ),
            ),
          ),

          // Bottom controls panel
          Expanded(
            flex: 5,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Frame reset chip (crop box on image remains draggable anytime)
                  Row(
                    children: [
                      const Text(
                        'Frame:',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(width: 8),
                      _frameChip('Full', !isCropped),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      'Auto-trim borders & screenshot bars',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    value: _autoTrimBorders,
                    activeTrackColor: const Color(0xFF6C5CE7),
                    onChanged: _isBusy ? null : _toggleAutoTrim,
                  ),
                  const SizedBox(height: 4),

                  // Title field
                  TextField(
                    controller: _titleController,
                    decoration: const InputDecoration(
                      labelText: 'Artwork Title',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Default Photo Max 280w preset
                  _presetChip(
                    'Photo Max 280w',
                    selected: _resolution == 280 && _maxColors == 80,
                    onTap: () => _applyPreset(ImageKind.photo, 280, 80),
                  ),
                  const SizedBox(height: 12),

                  // Grid width slider
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Grid Resolution',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      Text(
                        '$gridW × $gridH cells',
                        style: const TextStyle(
                          color: Color(0xFF6C5CE7),
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    min: 24,
                    max: 280,
                    divisions: 64,
                    value: _resolution.toDouble().clamp(24, 280),
                    onChanged: _isBusy
                        ? null
                        : (v) {
                            setState(() {
                              _invalidatePreview();
                              _resolution = v.round();
                            });
                          },
                  ),

                  // Palette colors slider
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Max Palette Colors',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      Text(
                        '$_maxColors colors',
                        style: const TextStyle(
                          color: Color(0xFF6C5CE7),
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    min: 6,
                    max: 96,
                    divisions: 45,
                    value: _maxColors.toDouble().clamp(6, 96),
                    onChanged: _isBusy
                        ? null
                        : (v) {
                            setState(() {
                              _invalidatePreview();
                              _maxColors = v.round();
                            });
                          },
                  ),
                  const SizedBox(height: 8),

                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF6C5CE7),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _isBusy ? null : _generateAndStart,
                      icon: const Icon(Icons.brush),
                      label: const Text(
                        'Start Coloring',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _frameChip(String label, bool selected) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ActionChip(
        label: Text(label, style: const TextStyle(fontSize: 11)),
        backgroundColor:
            selected ? const Color(0xFF6C5CE7).withValues(alpha: 0.14) : null,
        visualDensity: VisualDensity.compact,
        onPressed: _isBusy ? null : _resetToFullFrame,
      ),
    );
  }

  Widget _presetChip(
    String label, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          color: selected ? Colors.white : const Color(0xFF2D3436),
        ),
      ),
      selected: selected,
      selectedColor: const Color(0xFF6C5CE7),
      visualDensity: VisualDensity.compact,
      onSelected: _isBusy ? null : (_) => onTap(),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  final Rect imageRect;
  final Rect cropRectPx;

  _CropOverlayPainter({
    required this.imageRect,
    required this.cropRectPx,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Dim outside crop rectangle
    final dimPath = Path()
      ..addRect(imageRect)
      ..addRect(cropRectPx)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(
      dimPath,
      Paint()..color = Colors.black.withValues(alpha: 0.55),
    );

    // Outer white crop frame
    canvas.drawRect(
      cropRectPx,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );

    // Subtle rule-of-thirds guides
    final guidePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 0.8;
    for (int i = 1; i <= 2; i++) {
      final x = cropRectPx.left + cropRectPx.width * (i / 3);
      final y = cropRectPx.top + cropRectPx.height * (i / 3);
      canvas.drawLine(
        Offset(x, cropRectPx.top),
        Offset(x, cropRectPx.bottom),
        guidePaint,
      );
      canvas.drawLine(
        Offset(cropRectPx.left, y),
        Offset(cropRectPx.right, y),
        guidePaint,
      );
    }

    // Crisp corner handles
    final handlePaint = Paint()
      ..color = const Color(0xFF6C5CE7)
      ..style = PaintingStyle.fill;
    final handleBorder = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    final corners = [
      cropRectPx.topLeft,
      cropRectPx.topRight,
      cropRectPx.bottomLeft,
      cropRectPx.bottomRight,
    ];
    for (final c in corners) {
      canvas.drawCircle(c, 9, handlePaint);
      canvas.drawCircle(c, 9, handleBorder);
    }
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) {
    return oldDelegate.imageRect != imageRect ||
        oldDelegate.cropRectPx != cropRectPx;
  }
}
