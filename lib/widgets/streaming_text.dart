import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Reveals text smoothly word-by-word with a soft fade wave while preserving
/// exact whitespace and line breaks.
///
/// Uses a single `Text.rich` tree so layout stays stable and 60fps-light on
/// both Android and Linux desktop.
class StreamingText extends StatefulWidget {
  const StreamingText({
    super.key,
    required this.text,
    this.style,
    this.animate = true,
    this.onComplete,
  });

  final String text;
  final TextStyle? style;
  final bool animate;
  final VoidCallback? onComplete;

  @override
  State<StreamingText> createState() => _StreamingTextState();
}

class _StreamingTextState extends State<StreamingText> {
  static final RegExp _tokenPattern = RegExp(r'(\s+|\S+)');
  static const int _waveWindow = 4;

  late List<_TextToken> _tokens;
  late int _wordCount;
  Timer? _timer;
  double _progress = 0.0; // measured in revealed words (including soft tail)
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    _tokenize();
    if (!widget.animate || _wordCount == 0) {
      _progress = _wordCount.toDouble() + _waveWindow;
      _completed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onComplete?.call();
      });
    } else {
      _startStreaming();
    }
  }

  @override
  void didUpdateWidget(covariant StreamingText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _timer?.cancel();
      _tokenize();
      _completed = false;
      if (!widget.animate || _wordCount == 0) {
        _progress = _wordCount.toDouble() + _waveWindow;
        _completed = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onComplete?.call();
        });
      } else {
        _progress = 0.0;
        _startStreaming();
      }
    } else if (!widget.animate && !_completed) {
      _finishImmediately();
    }
  }

  void _tokenize() {
    _tokens = [];
    var wordIndex = 0;
    for (final match in _tokenPattern.allMatches(widget.text)) {
      final chunk = match.group(0)!;
      final isWhitespace = chunk.trim().isEmpty;
      _tokens.add(
        _TextToken(
          text: chunk,
          wordIndex: isWhitespace ? -1 : wordIndex++,
        ),
      );
    }
    _wordCount = wordIndex;
  }

  void _startStreaming() {
    // ~26ms/word normally; speed up for long DETAIL replies so total <= ~1.5s.
    final stepMs = _wordCount > 40
        ? (1500.0 / _wordCount).clamp(10.0, 26.0)
        : 26.0;
    final tickDuration = Duration(milliseconds: stepMs.round());

    _timer = Timer.periodic(tickDuration, (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final next = _progress + 1.0;
      if (next >= _wordCount + _waveWindow) {
        timer.cancel();
        setState(() {
          _progress = _wordCount.toDouble() + _waveWindow;
          _completed = true;
        });
        widget.onComplete?.call();
      } else {
        setState(() => _progress = next);
      }
    });
  }

  void _finishImmediately() {
    if (_completed) return;
    _timer?.cancel();
    setState(() {
      _progress = _wordCount.toDouble() + _waveWindow;
      _completed = true;
    });
    widget.onComplete?.call();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle = widget.style ?? DefaultTextStyle.of(context).style;

    if (_completed) {
      return Text(widget.text, style: baseStyle);
    }

    final baseColor = baseStyle.color ?? Colors.white;
    final spans = <TextSpan>[];

    for (final token in _tokens) {
      if (token.wordIndex == -1) {
        spans.add(TextSpan(text: token.text));
        continue;
      }

      final delta = _progress - token.wordIndex;
      if (delta <= 0) {
        spans.add(
          TextSpan(
            text: token.text,
            style: baseStyle.copyWith(color: baseColor.withValues(alpha: 0.0)),
          ),
        );
      } else if (delta < _waveWindow) {
        final alpha = (delta / _waveWindow).clamp(0.0, 1.0);
        spans.add(
          TextSpan(
            text: token.text,
            style: baseStyle.copyWith(
              color: baseColor.withValues(alpha: baseColor.a * alpha),
            ),
          ),
        );
      } else {
        spans.add(TextSpan(text: token.text));
      }
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finishImmediately,
      child: Text.rich(
        TextSpan(style: baseStyle, children: spans),
      ),
    );
  }
}

class _TextToken {
  const _TextToken({required this.text, required this.wordIndex});

  final String text;
  final int wordIndex;
}

/// Minimal three-dot gently pulsing indicator for online/slang fetches.
class ThreeDotPulse extends StatefulWidget {
  const ThreeDotPulse({
    super.key,
    this.color,
    this.dotSize = 7.0,
  });

  final Color? color;
  final double dotSize;

  @override
  State<ThreeDotPulse> createState() => _ThreeDotPulseState();
}

class _ThreeDotPulseState extends State<ThreeDotPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dotColor = widget.color ?? Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (index) {
            final phase = (_controller.value + index * 0.22) % 1.0;
            final wave = 0.5 + 0.5 * math.sin(phase * math.pi * 2);
            final scale = 0.72 + 0.34 * wave;
            final alpha = 0.35 + 0.65 * wave;

            return Padding(
              padding: EdgeInsets.only(right: index < 2 ? 5.0 : 0.0),
              child: Transform.scale(
                scale: scale,
                child: Container(
                  width: widget.dotSize,
                  height: widget.dotSize,
                  decoration: BoxDecoration(
                    color: dotColor.withValues(alpha: alpha),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}
