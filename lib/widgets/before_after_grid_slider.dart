import 'package:flutter/material.dart';

/// Reusable Before/After split-slider comparison widget.
///
/// Renders [beforeWidget] on the left side of the divider and [afterWidget]
/// clipped on the right side using [ClipRect] + a custom [Clipper<Rect>],
/// wrapping both children in [RepaintBoundary] so dragging never triggers
/// expensive image conversion or mutates `isFilled` state.
class BeforeAfterGridSlider extends StatefulWidget {
  final Widget beforeWidget;
  final Widget afterWidget;
  final double initialSplit;
  final bool autoSweepOnMount;
  final bool loopSweep;
  final bool interactive;
  final double handleSize;
  final String? beforeLabel;
  final String? afterLabel;
  final BorderRadius? borderRadius;
  final ValueChanged<double>? onSplitChanged;

  const BeforeAfterGridSlider({
    super.key,
    required this.beforeWidget,
    required this.afterWidget,
    this.initialSplit = 0.5,
    this.autoSweepOnMount = false,
    this.loopSweep = false,
    this.interactive = true,
    this.handleSize = 34.0,
    this.beforeLabel,
    this.afterLabel,
    this.borderRadius,
    this.onSplitChanged,
  });

  @override
  State<BeforeAfterGridSlider> createState() => _BeforeAfterGridSliderState();
}

class _BeforeAfterGridSliderState extends State<BeforeAfterGridSlider>
    with SingleTickerProviderStateMixin {
  late double _split;
  AnimationController? _sweepController;
  Animation<double>? _sweepAnimation;

  @override
  void initState() {
    super.initState();
    _split = widget.initialSplit.clamp(0.0, 1.0);
    if (widget.interactive && widget.autoSweepOnMount) {
      _startAutoSweep();
    }
  }

  void _startAutoSweep() {
    final center = widget.initialSplit.clamp(0.15, 0.85);
    final right = widget.loopSweep ? 0.88 : (center + 0.18).clamp(0.15, 0.90);
    final left = widget.loopSweep ? 0.12 : (center - 0.18).clamp(0.10, 0.85);

    _sweepController = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.loopSweep ? 2600 : 1400),
    );
    _sweepAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: center, end: right)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 28,
      ),
      TweenSequenceItem(
        tween: Tween(begin: right, end: left)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 44,
      ),
      TweenSequenceItem(
        tween: Tween(begin: left, end: center)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 28,
      ),
    ]).animate(_sweepController!)
      ..addListener(() {
        if (!mounted) return;
        setState(() {
          _split = _sweepAnimation!.value;
        });
      });

    if (widget.loopSweep) {
      _sweepController!.repeat();
    } else {
      _sweepController!.forward();
    }
  }

  void _cancelAutoSweep() {
    if (_sweepController != null && _sweepController!.isAnimating) {
      _sweepController!.stop();
    }
  }

  @override
  void didUpdateWidget(covariant BeforeAfterGridSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSplit != widget.initialSplit) {
      _cancelAutoSweep();
      _split = widget.initialSplit.clamp(0.0, 1.0);
    }
  }

  @override
  void dispose() {
    _sweepController?.dispose();
    super.dispose();
  }

  void _updateSplitFromLocalX(double localX, double totalWidth) {
    if (totalWidth <= 0) return;
    _cancelAutoSweep();
    final next = (localX / totalWidth).clamp(0.02, 0.98);
    if ((next - _split).abs() < 0.001) return;
    setState(() {
      _split = next;
    });
    widget.onSplitChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.borderRadius ?? BorderRadius.circular(12);

    return ClipRRect(
      borderRadius: radius,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          final dividerX = (_split * width).clamp(0.0, width);

          final stack = Stack(
            fit: StackFit.expand,
            children: [
              // Left/base side: original/real image or numbered grid
              RepaintBoundary(child: widget.beforeWidget),

              // Right side: clipped generated pixel/colored grid
              ClipRect(
                clipper: _RightSplitClipper(_split),
                child: RepaintBoundary(child: widget.afterWidget),
              ),

              // Optional subtle labels
              if (widget.beforeLabel != null && _split > 0.18)
                Positioned(
                  left: 8,
                  bottom: 8,
                  child: _SplitTag(text: widget.beforeLabel!),
                ),
              if (widget.afterLabel != null && _split < 0.82)
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: _SplitTag(text: widget.afterLabel!),
                ),

              // Crisp vertical divider line
              if (width > 0 && height > 0)
                Positioned(
                  left: (dividerX - 1.0).clamp(0.0, width - 2.0),
                  top: 0,
                  bottom: 0,
                  width: 2.0,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.35),
                          blurRadius: 4,
                        ),
                      ],
                    ),
                  ),
                ),

              // Draggable handle centered on divider
              if (width > 0 && height > 0)
                Positioned(
                  left: (dividerX - widget.handleSize / 2)
                      .clamp(0.0, (width - widget.handleSize).clamp(0.0, width)),
                  top: (height - widget.handleSize) / 2,
                  width: widget.handleSize,
                  height: widget.handleSize,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFF6C5CE7),
                        width: widget.handleSize >= 26 ? 2.0 : 1.4,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.28),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.compare_arrows_rounded,
                      size: widget.handleSize * 0.56,
                      color: const Color(0xFF6C5CE7),
                    ),
                  ),
                ),
            ],
          );

          if (!widget.interactive) {
            return stack;
          }

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragDown: (_) => _cancelAutoSweep(),
            onHorizontalDragStart: (d) =>
                _updateSplitFromLocalX(d.localPosition.dx, width),
            onHorizontalDragUpdate: (d) =>
                _updateSplitFromLocalX(d.localPosition.dx, width),
            onTapDown: (d) =>
                _updateSplitFromLocalX(d.localPosition.dx, width),
            child: stack,
          );
        },
      ),
    );
  }
}

class _RightSplitClipper extends CustomClipper<Rect> {
  final double split;

  const _RightSplitClipper(this.split);

  @override
  Rect getClip(Size size) {
    final left = (split.clamp(0.0, 1.0)) * size.width;
    return Rect.fromLTRB(left, 0.0, size.width, size.height);
  }

  @override
  bool shouldReclip(covariant _RightSplitClipper oldClipper) {
    return oldClipper.split != split;
  }
}

class _SplitTag extends StatelessWidget {
  final String text;

  const _SplitTag({required this.text});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.62),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
