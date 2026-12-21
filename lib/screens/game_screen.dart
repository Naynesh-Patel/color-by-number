import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:confetti/confetti.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/artwork.dart';
import '../painters/artwork_thumbnail_painter.dart';
import '../painters/pixel_art_painter.dart';
import '../services/game_storage_service.dart';
import '../widgets/before_after_grid_slider.dart';

enum GameToolMode { paint, fill, pan }

class GameScreen extends StatefulWidget {
  final Artwork artwork;

  const GameScreen({
    super.key,
    required this.artwork,
  });

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> with TickerProviderStateMixin {
  late TransformationController _transformationController;
  late AnimationController _pulseController;
  late AnimationController _wrongTapController;
  late ConfettiController _confettiController;

  int _selectedColorId = 1;
  int _coins = 150;
  final Set<String> _hintCells = {};
  bool _isFinished = false;
  bool _showCompletionCompare = false;
  GameToolMode _currentMode = GameToolMode.paint;
  int _paintRevision = 0;

  // Viewport tracking for constrained:false InteractiveViewer
  late double _baseCellSize;
  Size _viewportSize = Size.zero;
  bool _hasInitializedViewport = false;

  // Multi-touch & smooth stroke tracking
  final Set<int> _activePointers = {};
  bool _trackingSingleStroke = false;
  bool _wasMultiTouch = false;
  bool _strokeMoved = false;
  Offset? _strokeStartLocal;
  Offset? _lastStrokeLocal;
  Point<int>? _lastPaintedCell;

  // Debounced storage persistence so rapid drags on 260x340 grids stay 60fps
  Timer? _saveDebounceTimer;
  bool _hasPendingSave = false;

  // Cached 1px-per-cell raster overview image for 60fps zoomed-out rendering
  ui.Image? _overviewImage;
  int _overviewBuildToken = 0;

  // Wrong-color tap feedback
  Point<int>? _wrongTapCell;
  String? _feedbackMessage;
  int? _feedbackTargetColorId;
  Timer? _feedbackTimer;

  @override
  void initState() {
    super.initState();
    _transformationController = TransformationController();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);

    _wrongTapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() {
            _wrongTapCell = null;
          });
        }
      });

    _confettiController =
        ConfettiController(duration: const Duration(seconds: 3));

    _initForArtwork();
    _loadState();
  }

  @override
  void didUpdateWidget(covariant GameScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artwork.id != widget.artwork.id ||
        oldWidget.artwork != widget.artwork) {
      _flushPendingSave(oldWidget.artwork);
      _resetLocalSessionState();
      _initForArtwork();
    }
  }

  void _initForArtwork() {
    final maxDim = max(widget.artwork.width, widget.artwork.height);
    if (maxDim <= 32) {
      _baseCellSize = 26.0;
    } else if (maxDim <= 64) {
      _baseCellSize = 22.0;
    } else if (maxDim <= 128) {
      _baseCellSize = 18.0;
    } else if (maxDim <= 200) {
      _baseCellSize = 14.0;
    } else {
      _baseCellSize = 12.0;
    }
    _isFinished = widget.artwork.isCompleted;
    _selectFirstIncompleteColor();
    _scheduleOverviewRebuild();
  }

  void _disposeOverviewImage() {
    _overviewBuildToken++;
    _overviewImage?.dispose();
    _overviewImage = null;
  }

  void _openCompletionCompare() {
    if (widget.artwork.isCustom) return;
    setState(() {
      _showCompletionCompare = true;
    });
  }

  void _scheduleOverviewRebuild() {
    final artwork = widget.artwork;
    final total = artwork.width * artwork.height;
    if (total <= 2500) {
      return;
    }

    final token = ++_overviewBuildToken;
    final selectedId = _selectedColorId;
    final width = artwork.width;
    final height = artwork.height;
    final rgba = Uint8List(total * 4);

    final Map<int, int> colorRgba = {
      for (final c in artwork.colors) c.id: c.color.toARGB32(),
    };

    int offset = 0;
    for (int y = 0; y < height; y++) {
      final row = artwork.cells[y];
      for (int x = 0; x < width; x++) {
        final cell = row[x];
        final id = cell.targetColorIndex;
        if (id == 0) {
          offset += 4;
          continue;
        }
        if (cell.isFilled) {
          final argb = colorRgba[id] ?? 0xFF888888;
          rgba[offset++] = (argb >> 16) & 0xFF;
          rgba[offset++] = (argb >> 8) & 0xFF;
          rgba[offset++] = argb & 0xFF;
          rgba[offset++] = 0xFF;
        } else if (id == selectedId) {
          // Bright highlight yellow for active selected color on overview
          rgba[offset++] = 0xFF;
          rgba[offset++] = 0xEB;
          rgba[offset++] = 0x3B;
          rgba[offset++] = 0xFF;
        } else {
          rgba[offset++] = 0xF3;
          rgba[offset++] = 0xF4;
          rgba[offset++] = 0xF8;
          rgba[offset++] = 0xFF;
        }
      }
    }

    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      (decodedImage) {
        if (!mounted || token != _overviewBuildToken) {
          decodedImage.dispose();
          return;
        }
        final prev = _overviewImage;
        setState(() {
          _overviewImage = decodedImage;
        });
        prev?.dispose();
      },
    );
  }

  void _resetLocalSessionState() {
    _disposeOverviewImage();
    _feedbackTimer?.cancel();
    _saveDebounceTimer?.cancel();
    _hasPendingSave = false;
    _hintCells.clear();
    _showCompletionCompare = false;
    _wrongTapCell = null;
    _feedbackMessage = null;
    _feedbackTargetColorId = null;
    _activePointers.clear();
    _trackingSingleStroke = false;
    _wasMultiTouch = false;
    _strokeMoved = false;
    _strokeStartLocal = null;
    _lastStrokeLocal = null;
    _lastPaintedCell = null;
    _hasInitializedViewport = false;
    _paintRevision++;
  }

  void _scheduleSave() {
    _hasPendingSave = true;
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      _flushPendingSave(widget.artwork);
    });
  }

  void _flushPendingSave(Artwork artwork) {
    _saveDebounceTimer?.cancel();
    if (!_hasPendingSave) return;
    _hasPendingSave = false;
    GameStorageService.saveArtworkProgress(artwork);
  }

  double _computeFitScale(Size viewport) {
    final canvasW = widget.artwork.width * _baseCellSize;
    final canvasH = widget.artwork.height * _baseCellSize;
    if (canvasW <= 0 || canvasH <= 0 || viewport.isEmpty) return 1.0;
    final scaleX = (viewport.width - 24) / canvasW;
    final scaleY = (viewport.height - 24) / canvasH;
    return min(scaleX, scaleY).clamp(0.04, 2.2);
  }

  double _currentScale() {
    final s = PixelArtPainter.extract2DScale(_transformationController.value);
    return s > 0.001 ? s : 1.0;
  }

  void _fitCanvasToViewport(Size viewport) {
    if (viewport.isEmpty) return;
    final fitScale = _computeFitScale(viewport);
    final canvasW = widget.artwork.width * _baseCellSize * fitScale;
    final canvasH = widget.artwork.height * _baseCellSize * fitScale;
    final tx = (viewport.width - canvasW) / 2;
    final ty = (viewport.height - canvasH) / 2;

    _transformationController.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0.0, 1.0)
      ..scaleByDouble(fitScale, fitScale, fitScale, 1.0);
  }

  void _zoomByFactor(double factor) {
    if (_viewportSize.isEmpty) return;
    final fitScale = _computeFitScale(_viewportSize);
    final minScale = min(0.35, fitScale * 0.85);
    final maxScale = max(6.5, 64.0 / _baseCellSize);

    final curScale = _currentScale();
    final nextScale = (curScale * factor).clamp(minScale, maxScale);
    if ((nextScale - curScale).abs() < 0.001) return;

    final center = Offset(_viewportSize.width / 2, _viewportSize.height / 2);
    final m = _transformationController.value;
    final tx = m.storage[12];
    final ty = m.storage[13];

    // Keep the viewport center anchored while zooming.
    final sceneX = (center.dx - tx) / curScale;
    final sceneY = (center.dy - ty) / curScale;
    final newTx = center.dx - sceneX * nextScale;
    final newTy = center.dy - sceneY * nextScale;

    _transformationController.value = Matrix4.identity()
      ..translateByDouble(newTx, newTy, 0.0, 1.0)
      ..scaleByDouble(nextScale, nextScale, nextScale, 1.0);
  }

  Future<void> _loadState() async {
    final coins = await GameStorageService.getCoins();
    if (!mounted) return;
    setState(() {
      _coins = coins;
    });
  }

  void _selectFirstIncompleteColor() {
    for (final c in widget.artwork.colors) {
      if (!widget.artwork.isColorCompleted(c.id)) {
        _selectedColorId = c.id;
        return;
      }
    }
    if (widget.artwork.colors.isNotEmpty) {
      _selectedColorId = widget.artwork.colors.first.id;
    }
  }

  @override
  void dispose() {
    _disposeOverviewImage();
    _flushPendingSave(widget.artwork);
    _feedbackTimer?.cancel();
    _saveDebounceTimer?.cancel();
    _transformationController.dispose();
    _pulseController.dispose();
    _wrongTapController.dispose();
    _confettiController.dispose();
    super.dispose();
  }

  Point<int>? _localOffsetToCell(Offset localOffset) {
    final x = (localOffset.dx / _baseCellSize).floor();
    final y = (localOffset.dy / _baseCellSize).floor();
    if (!widget.artwork.inBounds(x, y)) return null;
    return Point(x, y);
  }

  void _paintStrokeSegment(Offset from, Offset to) {
    if (_isFinished || _currentMode != GameToolMode.paint) return;

    final dist = (to - from).distance;
    final steps = max(1, (dist / (_baseCellSize * 0.35)).ceil());
    int newlyFilled = 0;

    for (int i = 0; i <= steps; i++) {
      final t = steps == 0 ? 0.0 : i / steps;
      final sample = Offset.lerp(from, to, t)!;
      final cell = _localOffsetToCell(sample);
      if (cell == null || cell == _lastPaintedCell) continue;
      _lastPaintedCell = cell;

      if (widget.artwork.tryFillCell(cell.x, cell.y, _selectedColorId)) {
        _hintCells.remove('${cell.x},${cell.y}');
        newlyFilled++;
      }
    }

    if (newlyFilled > 0) {
      _afterCellsFilled();
    }
  }

  void _handleTapPaint(Offset localOffset) {
    if (_isFinished) return;
    final cell = _localOffsetToCell(localOffset);
    if (cell == null) return;

    final targetId = widget.artwork.targetColorAt(cell.x, cell.y);
    if (targetId == 0 || widget.artwork.isCellFilled(cell.x, cell.y)) return;

    if (targetId == _selectedColorId) {
      if (widget.artwork.tryFillCell(cell.x, cell.y, _selectedColorId)) {
        _hintCells.remove('${cell.x},${cell.y}');
        _clearWrongTapFeedback();
        _afterCellsFilled();
      }
    } else {
      _triggerWrongColorFeedback(cell, targetId);
    }
  }

  void _handleTapFillRegion(Offset localOffset) {
    if (_isFinished) return;
    final cell = _localOffsetToCell(localOffset);
    if (cell == null) return;

    final targetId = widget.artwork.targetColorAt(cell.x, cell.y);
    if (targetId == 0 || widget.artwork.isCellFilled(cell.x, cell.y)) return;

    if (targetId == _selectedColorId) {
      final filledPoints = widget.artwork.floodFillRegion(
        cell.x,
        cell.y,
        _selectedColorId,
      );
      if (filledPoints.isNotEmpty) {
        for (final p in filledPoints) {
          _hintCells.remove('${p.x},${p.y}');
        }
        _clearWrongTapFeedback();
        _afterCellsFilled(heavyHaptic: filledPoints.length > 4);
      }
    } else {
      _triggerWrongColorFeedback(cell, targetId);
    }
  }

  void _afterCellsFilled({bool heavyHaptic = false}) {
    setState(() {
      _paintRevision++;
    });

    if (heavyHaptic) {
      HapticFeedback.mediumImpact();
    } else {
      HapticFeedback.lightImpact();
    }

    _scheduleSave();

    if (widget.artwork.isColorCompleted(_selectedColorId)) {
      _onColorCompleted();
    }
    _scheduleOverviewRebuild();

    if (widget.artwork.isCompleted && !_isFinished) {
      _onArtworkCompleted();
    }
  }

  void _triggerWrongColorFeedback(Point<int> cell, int actualColorId) {
    _feedbackTimer?.cancel();
    setState(() {
      _wrongTapCell = cell;
      _feedbackTargetColorId = actualColorId;
      _feedbackMessage =
          'That cell is #$actualColorId (selected #$_selectedColorId)';
    });
    _wrongTapController.forward(from: 0.0);
    HapticFeedback.heavyImpact();

    _feedbackTimer = Timer(const Duration(milliseconds: 1800), () {
      if (!mounted) return;
      setState(() {
        _feedbackMessage = null;
        _feedbackTargetColorId = null;
      });
    });
  }

  void _clearWrongTapFeedback() {
    if (_feedbackMessage == null && _wrongTapCell == null) return;
    _feedbackTimer?.cancel();
    setState(() {
      _wrongTapCell = null;
      _feedbackMessage = null;
      _feedbackTargetColorId = null;
    });
  }

  void _onColorCompleted() {
    for (final c in widget.artwork.colors) {
      if (!widget.artwork.isColorCompleted(c.id)) {
        setState(() {
          _selectedColorId = c.id;
        });
        break;
      }
    }
  }

  Future<void> _onArtworkCompleted() async {
    _flushPendingSave(widget.artwork);
    setState(() {
      _isFinished = true;
    });
    _confettiController.play();
    await GameStorageService.addCoins(50);
    final updatedCoins = await GameStorageService.getCoins();
    if (!mounted) return;
    setState(() {
      _coins = updatedCoins;
    });

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Center(
          child: Text(
            '🎉 Fantastic! 🎉',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 24),
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'You completed this masterpiece!',
              style: TextStyle(fontSize: 16, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.amber.shade100,
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.monetization_on, color: Colors.amber, size: 24),
                  SizedBox(width: 8),
                  Text(
                    '+50 Coins Earned!',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: Colors.brown,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          IntrinsicWidth(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6C5CE7),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.pop(context, true);
                  },
                  child: const Text(
                    'Back to Gallery',
                    style: TextStyle(fontSize: 16),
                  ),
                ),
                const SizedBox(height: 10),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6C5CE7),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _openCompletionCompare();
                  },
                  child: const Text(
                    'Cancel',
                    style: TextStyle(fontSize: 16),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _resetProgress() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Restart Artwork?'),
        content: const Text(
          'Do you want to reset all colors and paint again from start?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              Navigator.pop(ctx);
              _saveDebounceTimer?.cancel();
              _hasPendingSave = false;
              setState(() {
                widget.artwork.resetProgress();
                _isFinished = false;
                _showCompletionCompare = false;
                _hintCells.clear();
                _wrongTapCell = null;
                _feedbackMessage = null;
                _feedbackTargetColorId = null;
                _paintRevision++;
                _selectFirstIncompleteColor();
              });
              _scheduleOverviewRebuild();
              _fitCanvasToViewport(_viewportSize);
              GameStorageService.saveArtworkProgress(widget.artwork);
            },
            child: const Text('Reset'),
          ),
        ],
      ),
    );
  }

  void _useHint() {
    if (_isFinished) return;

    if (widget.artwork.isColorCompleted(_selectedColorId)) {
      _onColorCompleted();
      _scheduleOverviewRebuild();
    }

    final List<Point<int>> remaining = [];
    for (int y = 0; y < widget.artwork.height; y++) {
      for (int x = 0; x < widget.artwork.width; x++) {
        if (widget.artwork.targetColorAt(x, y) == _selectedColorId &&
            !widget.artwork.isCellFilled(x, y)) {
          remaining.add(Point(x, y));
        }
      }
    }

    if (remaining.isEmpty) return;

    final target = remaining[Random().nextInt(remaining.length)];
    setState(() {
      _hintCells.add('${target.x},${target.y}');
      _paintRevision++;
    });

    HapticFeedback.mediumImpact();

    if (!_viewportSize.isEmpty) {
      final targetX = target.x * _baseCellSize + _baseCellSize / 2;
      final targetY = target.y * _baseCellSize + _baseCellSize / 2;
      final maxScale = max(6.5, 64.0 / _baseCellSize);
      final desiredScale = max(
        _currentScale(),
        (32.0 / _baseCellSize).clamp(1.2, maxScale),
      ).clamp(0.1, maxScale);
      final tx = _viewportSize.width / 2 - targetX * desiredScale;
      final ty = _viewportSize.height / 2 - targetY * desiredScale;

      _transformationController.value = Matrix4.identity()
        ..translateByDouble(tx, ty, 0.0, 1.0)
        ..scaleByDouble(desiredScale, desiredScale, desiredScale, 1.0);
    }
  }

  void _useMagicWand() {
    if (_isFinished) return;

    if (widget.artwork.isColorCompleted(_selectedColorId)) {
      _onColorCompleted();
      _scheduleOverviewRebuild();
    }

    int filled = 0;
    for (int y = 0; y < widget.artwork.height; y++) {
      for (int x = 0; x < widget.artwork.width; x++) {
        if (widget.artwork.tryFillCell(x, y, _selectedColorId)) {
          _hintCells.remove('$x,$y');
          filled++;
          if (filled >= 6) break;
        }
      }
      if (filled >= 6) break;
    }

    if (filled > 0) {
      _afterCellsFilled(heavyHaptic: true);
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    final wasMulti = _activePointers.length >= 2;
    _activePointers.add(event.pointer);
    final isNowMulti = _activePointers.length >= 2;

    if (isNowMulti) {
      _wasMultiTouch = true;
      _trackingSingleStroke = false;
      if (!wasMulti) {
        setState(() {});
      }
      return;
    }

    if (_currentMode != GameToolMode.pan) {
      _trackingSingleStroke = true;
      _wasMultiTouch = false;
      _strokeMoved = false;
      _strokeStartLocal = event.localPosition;
      _lastStrokeLocal = event.localPosition;
      _lastPaintedCell = null;
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!_trackingSingleStroke ||
        _wasMultiTouch ||
        _activePointers.length != 1 ||
        _strokeStartLocal == null) {
      return;
    }

    if (_currentMode == GameToolMode.paint) {
      if (!_strokeMoved &&
          (event.localPosition - _strokeStartLocal!).distance > 3.5) {
        _strokeMoved = true;
        _paintStrokeSegment(_strokeStartLocal!, event.localPosition);
        _lastStrokeLocal = event.localPosition;
      } else if (_strokeMoved && _lastStrokeLocal != null) {
        _paintStrokeSegment(_lastStrokeLocal!, event.localPosition);
        _lastStrokeLocal = event.localPosition;
      }
    } else if (_currentMode == GameToolMode.fill) {
      if ((event.localPosition - _strokeStartLocal!).distance > 8.0) {
        _strokeMoved = true;
      }
    }
  }

  void _handlePointerUpOrCancel(PointerEvent event, {required bool isCancel}) {
    final wasMulti = _activePointers.length >= 2;
    _activePointers.remove(event.pointer);

    if (!isCancel &&
        _trackingSingleStroke &&
        !_wasMultiTouch &&
        !_strokeMoved) {
      if (_currentMode == GameToolMode.paint) {
        _handleTapPaint(event.localPosition);
      } else if (_currentMode == GameToolMode.fill) {
        _handleTapFillRegion(event.localPosition);
      }
    }

    if (_activePointers.isEmpty) {
      _trackingSingleStroke = false;
      _wasMultiTouch = false;
      _strokeMoved = false;
      _strokeStartLocal = null;
      _lastStrokeLocal = null;
      _lastPaintedCell = null;
      if (wasMulti) {
        setState(() {});
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canvasWidth = widget.artwork.width * _baseCellSize;
    final canvasHeight = widget.artwork.height * _baseCellSize;

    return Scaffold(
      backgroundColor: const Color(0xFFF8F9FD),
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                _buildHeader(context),

                // Canvas Area or Post-Completion Before/After Split View (non-custom only)
                Expanded(
                  child: (_isFinished &&
                          _showCompletionCompare &&
                          !widget.artwork.isCustom)
                      ? _buildCompletionCompareView()
                      : LayoutBuilder(
                    builder: (context, constraints) {
                      final viewport = Size(
                        constraints.maxWidth,
                        constraints.maxHeight,
                      );
                      if (!_hasInitializedViewport && !viewport.isEmpty) {
                        _viewportSize = viewport;
                        _hasInitializedViewport = true;
                        _fitCanvasToViewport(viewport);
                      } else {
                        _viewportSize = viewport;
                      }

                      final fitScale = _computeFitScale(viewport);
                      final minScale = min(0.35, fitScale * 0.85);
                      final maxScale = max(6.5, 64.0 / _baseCellSize);
                      final panEnabled = _currentMode == GameToolMode.pan ||
                          _activePointers.length >= 2;

                      return Stack(
                        children: [
                          InteractiveViewer(
                            constrained: false,
                            transformationController: _transformationController,
                            minScale: minScale,
                            maxScale: maxScale,
                            panEnabled: panEnabled,
                            scaleEnabled: true,
                            boundaryMargin: EdgeInsets.symmetric(
                              horizontal: max(220.0, viewport.width * 0.65),
                              vertical: max(220.0, viewport.height * 0.65),
                            ),
                            child: Listener(
                              behavior: HitTestBehavior.opaque,
                              onPointerDown: _handlePointerDown,
                              onPointerMove: _handlePointerMove,
                              onPointerUp: (e) =>
                                  _handlePointerUpOrCancel(e, isCancel: false),
                              onPointerCancel: (e) =>
                                  _handlePointerUpOrCancel(e, isCancel: true),
                              child: Container(
                                width: canvasWidth,
                                height: canvasHeight,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(8),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.08),
                                      blurRadius: 16,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: RepaintBoundary(
                                    child: CustomPaint(
                                      size: Size(canvasWidth, canvasHeight),
                                      painter: PixelArtPainter(
                                        artwork: widget.artwork,
                                        activeColorId: _selectedColorId,
                                        cellSize: _baseCellSize,
                                        transformationController:
                                            _transformationController,
                                        viewportSize: _viewportSize,
                                        pulseAnimation: _pulseController,
                                        wrongTapAnimation: _wrongTapController,
                                        hintCells: _hintCells,
                                        wrongTapCell: _wrongTapCell,
                                        paintRevision: _paintRevision,
                                        overviewImage: _overviewImage,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          // Floating wrong-color tap feedback pill
                          if (_feedbackMessage != null)
                            Positioned(
                              top: 12,
                              left: 16,
                              right: 16,
                              child: Center(
                                child: Material(
                                  elevation: 4,
                                  borderRadius: BorderRadius.circular(24),
                                  color: const Color(0xFF2D3436),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.info_outline,
                                          color: Colors.amberAccent,
                                          size: 18,
                                        ),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            _feedbackMessage!,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        if (_feedbackTargetColorId != null) ...[
                                          const SizedBox(width: 8),
                                          InkWell(
                                            onTap: () {
                                              setState(() {
                                                _selectedColorId =
                                                    _feedbackTargetColorId!;
                                                _feedbackMessage = null;
                                                _feedbackTargetColorId = null;
                                                _wrongTapCell = null;
                                              });
                                              _scheduleOverviewRebuild();
                                            },
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF6C5CE7),
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                              ),
                                              child: Text(
                                                'Use #$_feedbackTargetColorId',
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),

                          // Quick zoom & fit controls for fine portrait details
                          Positioned(
                            right: 12,
                            bottom: 12,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FloatingActionButton.small(
                                  heroTag: 'zoom_in_btn',
                                  tooltip: 'Zoom In',
                                  backgroundColor: Colors.white,
                                  foregroundColor: const Color(0xFF2D3436),
                                  elevation: 2,
                                  onPressed: () => _zoomByFactor(1.45),
                                  child: const Icon(Icons.add, size: 20),
                                ),
                                const SizedBox(height: 6),
                                FloatingActionButton.small(
                                  heroTag: 'zoom_out_btn',
                                  tooltip: 'Zoom Out',
                                  backgroundColor: Colors.white,
                                  foregroundColor: const Color(0xFF2D3436),
                                  elevation: 2,
                                  onPressed: () => _zoomByFactor(1 / 1.45),
                                  child: const Icon(Icons.remove, size: 20),
                                ),
                                const SizedBox(height: 6),
                                FloatingActionButton.small(
                                  heroTag: 'fit_canvas_btn',
                                  tooltip: 'Fit Artwork to Screen',
                                  backgroundColor: Colors.white,
                                  foregroundColor: const Color(0xFF2D3436),
                                  elevation: 2,
                                  onPressed: () =>
                                      _fitCanvasToViewport(_viewportSize),
                                  child: const Icon(
                                    Icons.center_focus_strong,
                                    size: 20,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_isFinished &&
                              !_showCompletionCompare &&
                              !widget.artwork.isCustom)
                            Positioned(
                              left: 14,
                              bottom: 14,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF6C5CE7),
                                  foregroundColor: Colors.white,
                                  elevation: 3,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                ),
                                onPressed: _openCompletionCompare,
                                icon: const Icon(Icons.compare_rounded, size: 18),
                                label: const Text(
                                  'Slide Compare',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),

                _buildColorPaletteBar(),
              ],
            ),
          ),

          Align(
            alignment: Alignment.topCenter,
            child: ConfettiWidget(
              confettiController: _confettiController,
              blastDirectionality: BlastDirectionality.explosive,
              shouldLoop: false,
              colors: const [
                Colors.green,
                Colors.blue,
                Colors.pink,
                Colors.orange,
                Colors.purple,
                Colors.amber,
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final progress = widget.artwork.progress;
    final percentage = widget.artwork.isCompleted
        ? 100
        : (progress * 100).floor().clamp(0, 99);

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                icon: const Icon(Icons.arrow_back_ios_new, color: Colors.black87, size: 20),
                onPressed: () {
                  _flushPendingSave(widget.artwork);
                  Navigator.pop(context, true);
                },
              ),
              Expanded(
                child: Text(
                  widget.artwork.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: Color(0xFF2D3436),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                tooltip: 'Reset Colors',
                icon: const Icon(Icons.refresh, color: Colors.grey, size: 22),
                onPressed: _resetProgress,
              ),
              IconButton(
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                tooltip: 'Fill Selected Color',
                icon: const Icon(Icons.auto_fix_high, color: Color(0xFF00B894), size: 22),
                onPressed: _useMagicWand,
              ),
              IconButton(
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                tooltip: 'Find Missing Pixel',
                icon: const Icon(Icons.search, color: Color(0xFF0984E3), size: 22),
                onPressed: _useHint,
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.monetization_on, color: Colors.amber, size: 16),
                    const SizedBox(width: 4),
                    Text(
                      '$_coins',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        color: Colors.brown,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '$percentage%',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        color: Color(0xFF6C5CE7),
                      ),
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: progress,
                        backgroundColor: Colors.grey.shade200,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          Color(0xFF6C5CE7),
                        ),
                        minHeight: 6,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * 0.56,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: _buildModeToggle(),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildModeToggle() {
    Widget segment(GameToolMode mode, IconData icon, String label) {
      final isSelected = _currentMode == mode;
      return InkWell(
        onTap: () => setState(() => _currentMode = mode),
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: isSelected ? const Color(0xFFEDE9FE) : Colors.transparent,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: isSelected
                    ? const Color(0xFF6C5CE7)
                    : const Color(0xFF2D3436),
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isSelected
                      ? const Color(0xFF6C5CE7)
                      : const Color(0xFF2D3436),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.grey.shade400),
      ),
      padding: const EdgeInsets.all(2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          segment(GameToolMode.paint, Icons.edit, 'Paint'),
          segment(GameToolMode.fill, Icons.format_color_fill, 'Fill'),
        ],
      ),
    );
  }

  Widget _buildColorPaletteBar() {
    return Container(
      height: 96,
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(24),
          topRight: Radius.circular(24),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: widget.artwork.colors.length,
        itemBuilder: (context, index) {
          final pixelColor = widget.artwork.colors[index];
          final isSelected = pixelColor.id == _selectedColorId;
          final remaining = widget.artwork.getRemainingCountForColor(pixelColor.id);
          final isDone = remaining == 0;

          return GestureDetector(
            onTap: () {
              setState(() {
                _selectedColorId = pixelColor.id;
              });
              _scheduleOverviewRebuild();
              HapticFeedback.selectionClick();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: isSelected ? 52 : 44,
                    height: isSelected ? 52 : 44,
                    decoration: BoxDecoration(
                      color: pixelColor.color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isSelected
                            ? const Color(0xFF2D3436)
                            : Colors.black12,
                        width: isSelected ? 3 : 1,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: pixelColor.color.withValues(alpha: 0.4),
                          blurRadius: isSelected ? 8 : 3,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Center(
                      child: isDone
                          ? Icon(
                              Icons.check,
                              color: ThemeData.estimateBrightnessForColor(
                                        pixelColor.color,
                                      ) ==
                                      Brightness.dark
                                  ? Colors.white
                                  : Colors.black87,
                              size: 22,
                            )
                          : Text(
                              '${pixelColor.id}',
                              style: TextStyle(
                                color: ThemeData.estimateBrightnessForColor(
                                          pixelColor.color,
                                        ) ==
                                        Brightness.dark
                                    ? Colors.white
                                    : Colors.black87,
                                fontWeight: FontWeight.bold,
                                fontSize: isSelected ? 18 : 14,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isDone ? 'Done' : '$remaining',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight:
                          isSelected ? FontWeight.bold : FontWeight.normal,
                      color: isDone ? Colors.green : Colors.grey.shade600,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCompletionBeforeWidget() {
    return Container(
      color: Colors.white,
      child: CustomPaint(
        painter: ArtworkThumbnailPainter(
          artwork: widget.artwork,
          showUncolored: true,
        ),
      ),
    );
  }

  Widget _buildCompletionAfterWidget() {
    return Container(
      color: Colors.white,
      child: CustomPaint(
        painter: ArtworkThumbnailPainter(
          artwork: widget.artwork,
          showFullColor: true,
          drawGridLines: true,
        ),
      ),
    );
  }

  Widget _buildCompletionCompareView() {
    final aspect = widget.artwork.width > 0 && widget.artwork.height > 0
        ? widget.artwork.width / widget.artwork.height
        : 1.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        children: [
          Row(
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF6C5CE7),
                  side: BorderSide(color: Colors.grey.shade300),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  visualDensity: VisualDensity.compact,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => setState(() => _showCompletionCompare = false),
                icon: const Icon(Icons.grid_view_rounded, size: 16),
                label: const Text(
                  'View Pixels',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.grey.shade200),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.compare_arrows_rounded,
                        size: 16,
                        color: Color(0xFF6C5CE7),
                      ),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Drag Slider to Fill Color',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF2D3436),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: aspect,
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.10),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: BeforeAfterGridSlider(
                    key: ValueKey('complete_split_${widget.artwork.id}'),
                    initialSplit: 0.5,
                    autoSweepOnMount: false,
                    loopSweep: false,
                    beforeLabel: 'Empty',
                    afterLabel: 'Colored',
                    beforeWidget: _buildCompletionBeforeWidget(),
                    afterWidget: _buildCompletionAfterWidget(),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
