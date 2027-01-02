import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Сравнение изображений «До / После» с перетаскиваемым разделителем.
///
/// Поддерживает мышь и касания (горизонтальное перетаскивание и тап по
/// области), управление с клавиатуры (стрелки ←/→ с шагом
/// [keyboardStep], Home/End) и семантику слайдера для скринридеров.
///
/// Изображения задаются либо байтами ([beforeBytes]/[afterBytes]), либо
/// готовыми [ImageProvider] ([beforeImage]/[afterImage]).
class BeforeAfterView extends StatefulWidget {
  const BeforeAfterView({
    super.key,
    this.beforeBytes,
    this.afterBytes,
    this.beforeImage,
    this.afterImage,
    this.beforeLabel = 'До',
    this.afterLabel = 'После',
    this.initialSplit = 0.5,
    this.onChanged,
    this.height = 240,
  }) : assert(
         beforeBytes != null || beforeImage != null,
         'Нужно задать beforeBytes или beforeImage',
       ),
       assert(
         afterBytes != null || afterImage != null,
         'Нужно задать afterBytes или afterImage',
       ),
       assert(height > 0, 'Высота должна быть положительной');

  final Uint8List? beforeBytes;
  final Uint8List? afterBytes;
  final ImageProvider? beforeImage;
  final ImageProvider? afterImage;
  final String? beforeLabel;
  final String? afterLabel;

  /// Начальная позиция разделителя в долях ширины (0…1).
  final double initialSplit;

  /// Вызывается при изменении позиции разделителя (0…1).
  final ValueChanged<double>? onChanged;

  final double height;

  /// Шаг изменения разделителя стрелками клавиатуры.
  static const double keyboardStep = 0.02;

  @override
  State<BeforeAfterView> createState() => _BeforeAfterViewState();
}

class _BeforeAfterViewState extends State<BeforeAfterView> {
  late double _split;
  late final FocusNode _focusNode;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _split = _clampSplit(widget.initialSplit);
    _focusNode = FocusNode(debugLabel: 'BeforeAfterView');
  }

  @override
  void didUpdateWidget(covariant BeforeAfterView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSplit != widget.initialSplit) {
      _split = _clampSplit(widget.initialSplit);
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  static double _clampSplit(double value) {
    if (!value.isFinite) return 0.5;
    return value.clamp(0.0, 1.0).toDouble();
  }

  void _setSplit(double value, {bool notify = true}) {
    final next = _clampSplit(value);
    if ((next - _split).abs() < 0.0005) return;
    setState(() => _split = next);
    if (notify) widget.onChanged?.call(next);
  }

  void _updateFromDx(double dx, double width) {
    if (!width.isFinite || width <= 0) return;
    _setSplit(dx / width);
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _setSplit(_split - BeforeAfterView.keyboardStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _setSplit(_split + BeforeAfterView.keyboardStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      _setSplit(0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      _setSplit(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  ImageProvider get _beforeProvider => widget.beforeBytes != null
      ? MemoryImage(widget.beforeBytes!)
      : widget.beforeImage!;

  ImageProvider get _afterProvider => widget.afterBytes != null
      ? MemoryImage(widget.afterBytes!)
      : widget.afterImage!;

  @override
  Widget build(BuildContext context) {
    final percent = (_split * 100).round();
    final percentText = '$percent%';
    final nextText =
        '${((_split + BeforeAfterView.keyboardStep).clamp(0.0, 1.0) * 100).round()}%';
    final prevText =
        '${((_split - BeforeAfterView.keyboardStep).clamp(0.0, 1.0) * 100).round()}%';
    return Semantics(
      container: true,
      role: SemanticsRole.slider,
      slider: true,
      label: 'Сравнение «До / После»',
      hint: 'Перетащите разделитель или используйте стрелки влево и вправо',
      value: percentText,
      minValue: '0',
      maxValue: '100',
      increasedValue: nextText,
      decreasedValue: prevText,
      onIncrease: () => _setSplit(_split + BeforeAfterView.keyboardStep),
      onDecrease: () => _setSplit(_split - BeforeAfterView.keyboardStep),
      excludeSemantics: true,
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKeyEvent,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 0.0;
            final dividerX = width * _split;
            return GestureDetector(
              key: const ValueKey<String>('before-after-view'),
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) {
                _focusNode.requestFocus();
                _updateFromDx(details.localPosition.dx, width);
              },
              onHorizontalDragStart: (details) {
                _focusNode.requestFocus();
                _updateFromDx(details.localPosition.dx, width);
              },
              onHorizontalDragUpdate: (details) =>
                  _updateFromDx(details.localPosition.dx, width),
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: Container(
                  height: widget.height,
                  width: double.infinity,
                  foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _focused
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.outlineVariant,
                      width: _focused ? 2 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        _imageLayer(
                          _afterProvider,
                          const ValueKey<String>('before-after-after'),
                        ),
                        ClipRect(
                          clipper: _LeftSplitClipper(_split),
                          child: _imageLayer(
                            _beforeProvider,
                            const ValueKey<String>('before-after-before'),
                          ),
                        ),
                        if (widget.afterLabel != null &&
                            widget.afterLabel!.isNotEmpty)
                          Positioned(
                            right: 8,
                            top: 8,
                            child: _label(widget.afterLabel!),
                          ),
                        if (widget.beforeLabel != null &&
                            widget.beforeLabel!.isNotEmpty)
                          Positioned(
                            left: 8,
                            top: 8,
                            child: _label(widget.beforeLabel!),
                          ),
                        Positioned(
                          left: _clampOffset(dividerX - 2, width, 4),
                          top: 0,
                          bottom: 0,
                          width: 4,
                          child: IgnorePointer(
                            child: Container(
                              key: const ValueKey<String>(
                                'before-after-divider',
                              ),
                              color: Colors.white,
                              foregroundDecoration: BoxDecoration(
                                border: Border.symmetric(
                                  vertical: BorderSide(
                                    color: Colors.black.withValues(alpha: 0.25),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: _clampOffset(dividerX - 18, width, 36),
                          top: widget.height / 2 - 18,
                          child: IgnorePointer(
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.black.withValues(alpha: 0.2),
                                ),
                                boxShadow: <BoxShadow>[
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.2),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: const Icon(
                                Icons.compare_arrows,
                                size: 20,
                                color: Colors.black87,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  static double _clampOffset(double value, double extent, double size) {
    if (!extent.isFinite || extent <= size) return 0;
    return value.clamp(0.0, extent - size).toDouble();
  }

  Widget _imageLayer(ImageProvider provider, Key key) {
    return ExcludeSemantics(
      child: Image(
        key: key,
        image: provider,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (context, error, stackTrace) => ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Center(
            child: Icon(
              Icons.broken_image_outlined,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _label(String text) {
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.62),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _LeftSplitClipper extends CustomClipper<Rect> {
  const _LeftSplitClipper(this.split);

  final double split;

  @override
  Rect getClip(Size size) {
    return Rect.fromLTWH(0, 0, size.width * split, size.height);
  }

  @override
  bool shouldReclip(covariant _LeftSplitClipper oldClipper) {
    return oldClipper.split != split;
  }
}
