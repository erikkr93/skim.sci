import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/skim_theme.dart';

enum SwipeDirection { include, exclude, defer }

class SwipeCardController {
  void Function(SwipeDirection direction)? _triggerSwipe;

  void _attach(void Function(SwipeDirection direction) handler) {
    _triggerSwipe = handler;
  }

  void _detach() {
    _triggerSwipe = null;
  }

  void swipe(SwipeDirection direction) {
    _triggerSwipe?.call(direction);
  }
}

/// Smooth draggable card stack supporting right (Include), left (Exclude),
/// and up (Defer) gestures with animated return and fly-out.
class SwipeCardDeck<T> extends StatefulWidget {
  const SwipeCardDeck({
    super.key,
    required this.items,
    required this.itemId,
    required this.cardBuilder,
    required this.onSwiped,
    this.controller,
    this.maxVisibleCards = 3,
  });

  final List<T> items;
  final String Function(T item) itemId;
  final Widget Function(BuildContext context, T item, bool isTopCard)
      cardBuilder;
  final void Function(T item, SwipeDirection direction) onSwiped;
  final SwipeCardController? controller;
  final int maxVisibleCards;

  @override
  State<SwipeCardDeck<T>> createState() => _SwipeCardDeckState<T>();
}

class _SwipeCardDeckState<T> extends State<SwipeCardDeck<T>>
    with SingleTickerProviderStateMixin {
  Offset _dragOffset = Offset.zero;
  Offset _animStart = Offset.zero;
  Offset _animEnd = Offset.zero;
  SwipeDirection? _pendingSwipeDirection;
  String? _animatingItemId;

  late final AnimationController _animController;
  late final Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    );
    _animation = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOutCubic,
    )..addListener(_onAnimTick);
    _animController.addStatusListener(_onAnimStatus);
    widget.controller?._attach(_programmaticSwipe);
  }

  @override
  void didUpdateWidget(covariant SwipeCardDeck<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach();
      widget.controller?._attach(_programmaticSwipe);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach();
    _animController.removeStatusListener(_onAnimStatus);
    _animation.removeListener(_onAnimTick);
    _animController.dispose();
    super.dispose();
  }

  void _onAnimTick() {
    setState(() {
      _dragOffset = Offset.lerp(_animStart, _animEnd, _animation.value) ??
          Offset.zero;
    });
  }

  void _onAnimStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final dir = _pendingSwipeDirection;
    final swipedId = _animatingItemId;
    _pendingSwipeDirection = null;
    _animatingItemId = null;

    if (dir != null && swipedId != null) {
      T? matched;
      for (final item in widget.items) {
        if (widget.itemId(item) == swipedId) {
          matched = item;
          break;
        }
      }
      setState(() => _dragOffset = Offset.zero);
      if (matched != null) {
        widget.onSwiped(matched, dir);
      }
    } else {
      setState(() => _dragOffset = Offset.zero);
    }
  }

  void _programmaticSwipe(SwipeDirection direction) {
    if (_animController.isAnimating || widget.items.isEmpty) return;
    _animateOut(direction);
  }

  void _animateOut(SwipeDirection direction) {
    if (widget.items.isEmpty) return;
    final size = MediaQuery.sizeOf(context);
    _animStart = _dragOffset;
    _animEnd = switch (direction) {
      SwipeDirection.include => Offset(size.width * 1.15, _dragOffset.dy),
      SwipeDirection.exclude => Offset(-size.width * 1.15, _dragOffset.dy),
      SwipeDirection.defer => Offset(_dragOffset.dx, -size.height * 0.95),
    };
    _pendingSwipeDirection = direction;
    _animatingItemId = widget.itemId(widget.items.first);
    _animController.forward(from: 0);
  }

  void _animateBack() {
    _animStart = _dragOffset;
    _animEnd = Offset.zero;
    _pendingSwipeDirection = null;
    _animatingItemId = null;
    _animController.forward(from: 0);
  }

  SwipeDirection? _detectSwipeDirection(Offset offset, Offset velocity) {
    const distanceThreshold = 110.0;
    const upDistanceThreshold = 95.0;
    const velocityThreshold = 650.0;

    final absDx = offset.dx.abs();
    final absDy = offset.dy.abs();

    if (offset.dy < -upDistanceThreshold && absDy > absDx * 0.85) {
      return SwipeDirection.defer;
    }
    if (offset.dx > distanceThreshold) return SwipeDirection.include;
    if (offset.dx < -distanceThreshold) return SwipeDirection.exclude;

    if (velocity.dy < -velocityThreshold &&
        velocity.dy.abs() > velocity.dx.abs()) {
      return SwipeDirection.defer;
    }
    if (velocity.dx > velocityThreshold &&
        velocity.dx.abs() > velocity.dy.abs()) {
      return SwipeDirection.include;
    }
    if (velocity.dx < -velocityThreshold &&
        velocity.dx.abs() > velocity.dy.abs()) {
      return SwipeDirection.exclude;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) {
      return const SizedBox.shrink();
    }

    final visibleCount = math.min(widget.maxVisibleCards, widget.items.length);
    final stackChildren = <Widget>[];

    // Paint back-to-front so index 0 is on top.
    for (int i = visibleCount - 1; i >= 0; i--) {
      final item = widget.items[i];
      final id = widget.itemId(item);
      final isTop = i == 0;

      if (!isTop) {
        final dragProgress = (_dragOffset.distance / 140.0).clamp(0.0, 1.0);
        final effectiveIndex = i - dragProgress;
        final scale = (1.0 - effectiveIndex * 0.04).clamp(0.88, 1.0);
        final translateY = effectiveIndex * 10.0;

        stackChildren.add(
          Positioned.fill(
            key: ValueKey<String>('card_$id'),
            child: IgnorePointer(
              child: Transform.translate(
                offset: Offset(0, translateY),
                child: Transform.scale(
                  scale: scale,
                  child: Opacity(
                    opacity: (1.0 - effectiveIndex * 0.14).clamp(0.5, 1.0),
                    child: widget.cardBuilder(context, item, false),
                  ),
                ),
              ),
            ),
          ),
        );
      } else {
        final angle = (_dragOffset.dx / 900.0).clamp(-0.22, 0.22);
        stackChildren.add(
          Positioned.fill(
            key: ValueKey<String>('card_$id'),
            child: GestureDetector(
              onPanUpdate: (DragUpdateDetails details) {
                if (_animController.isAnimating) return;
                setState(() {
                  _dragOffset += details.delta;
                });
              },
              onPanEnd: (DragEndDetails details) {
                if (_animController.isAnimating) return;
                final direction = _detectSwipeDirection(
                  _dragOffset,
                  details.velocity.pixelsPerSecond,
                );
                if (direction != null) {
                  _animateOut(direction);
                } else {
                  _animateBack();
                }
              },
              onPanCancel: () {
                if (_animController.isAnimating) return;
                _animateBack();
              },
              child: Transform.translate(
                offset: _dragOffset,
                child: Transform.rotate(
                  angle: angle,
                  child: Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: widget.cardBuilder(context, item, true),
                      ),
                      _buildSwipeStamp(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    return Stack(
      clipBehavior: Clip.none,
      children: stackChildren,
    );
  }

  Widget _buildSwipeStamp() {
    final dx = _dragOffset.dx;
    final dy = _dragOffset.dy;

    final includeStrength = (dx / 120.0).clamp(0.0, 1.0);
    final excludeStrength = (-dx / 120.0).clamp(0.0, 1.0);
    final deferStrength =
        (dy < 0 && dy.abs() > dx.abs() * 0.8) ? (-dy / 105.0).clamp(0.0, 1.0) : 0.0;

    if (includeStrength < 0.08 &&
        excludeStrength < 0.08 &&
        deferStrength < 0.08) {
      return const SizedBox.shrink();
    }

    final String label;
    final Color color;
    final double opacity;
    final Alignment alignment;

    if (deferStrength >= includeStrength && deferStrength >= excludeStrength) {
      label = 'DEFER';
      color = SkimTheme.deferAmber;
      opacity = deferStrength;
      alignment = const Alignment(0, 0.72);
    } else if (includeStrength >= excludeStrength) {
      label = 'INCLUDE';
      color = SkimTheme.includeGreen;
      opacity = includeStrength;
      alignment = const Alignment(-0.78, -0.78);
    } else {
      label = 'EXCLUDE';
      color = SkimTheme.excludeRed;
      opacity = excludeStrength;
      alignment = const Alignment(0.78, -0.78);
    }

    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: alignment,
          child: Opacity(
            opacity: opacity,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: color, width: 2.5),
              ),
              child: Text(
                label,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                  letterSpacing: 1.4,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
