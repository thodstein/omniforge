import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// Общие компоненты дизайн-системы OmniForge.
///
/// Все цвета берутся из [ColorScheme] и [OmniTokens]; размеры и радиусы — из
/// [OmniSpace]. Компоненты не знают о конкретных фичах и используются
/// экранами рабочей области, инструментов, задач и настроек.

/// Заголовок экрана или рабочей области: название, подзаголовок и действия.
///
/// На широких экранах действия располагаются справа от заголовка, на узких —
/// переносятся под него.
class WorkspaceHeader extends StatelessWidget {
  const WorkspaceHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          style: theme.textTheme.headlineSmall,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
          const SizedBox(height: OmniSpace.xs),
          Text(
            subtitle!,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    if (actions.isEmpty) return heading;
    return LayoutBuilder(
      builder: (context, constraints) {
        final actionRow = Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: actions,
        );
        if (constraints.maxWidth >= 720) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(child: heading),
              const SizedBox(width: OmniSpace.lg),
              actionRow,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            heading,
            const SizedBox(height: OmniSpace.md),
            actionRow,
          ],
        );
      },
    );
  }
}

/// Тон поверхности для [SurfacePanel].
enum SurfaceTone {
  /// Основная карточка на холсте (как `Card` темы).
  raised,

  /// Приглушённая панель внутри карточки/секции.
  subtle,

  /// Акцентная панель (основной цвет).
  accent,

  /// Панель предупреждения/сигнала (янтарный токен).
  warning,

  /// Панель подтверждённого состояния (бирюзовый токен).
  confirmed,
}

/// Панель-контейнер дизайн-системы: скругление 20, тонкая рамка, без тени.
class SurfacePanel extends StatelessWidget {
  const SurfacePanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(OmniSpace.lg),
    this.tone = SurfaceTone.raised,
    this.onTap,
    this.semanticLabel,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final SurfaceTone tone;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.omniTokens;
    final Color background;
    final Color border;
    switch (tone) {
      case SurfaceTone.raised:
        background = scheme.surfaceContainerLow;
        border = scheme.outlineVariant;
      case SurfaceTone.subtle:
        background = scheme.surfaceContainer;
        border = scheme.outlineVariant;
      case SurfaceTone.accent:
        background = scheme.primaryContainer;
        border = scheme.primary.withValues(alpha: 0.35);
      case SurfaceTone.warning:
        background = tokens.warningContainer;
        border = tokens.warning.withValues(alpha: 0.4);
      case SurfaceTone.confirmed:
        background = tokens.confirmedContainer;
        border = tokens.confirmed.withValues(alpha: 0.4);
    }
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
      side: BorderSide(color: border),
    );
    final content = Padding(padding: padding, child: child);
    Widget panel = Material(
      color: background,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
    if (semanticLabel != null) {
      panel = Semantics(
        label: semanticLabel,
        button: onTap != null,
        child: panel,
      );
    }
    return panel;
  }
}

/// Тон [StatusPill].
enum PillTone { neutral, primary, confirmed, signal, warning, error }

/// Небольшой статусный бейдж (не кнопка): статус задания, целевой формат,
/// счётчик или метка «Только Android».
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    this.icon,
    this.tone = PillTone.neutral,
  });

  final String label;
  final IconData? icon;
  final PillTone tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.omniTokens;
    final Color background;
    final Color foreground;
    switch (tone) {
      case PillTone.neutral:
        background = scheme.surfaceContainerHighest;
        foreground = scheme.onSurfaceVariant;
      case PillTone.primary:
        background = scheme.primaryContainer;
        foreground = scheme.onPrimaryContainer;
      case PillTone.confirmed:
        background = tokens.confirmedContainer;
        foreground = tokens.confirmed;
      case PillTone.signal:
        background = tokens.signalContainer;
        foreground = tokens.onSignalContainer;
      case PillTone.warning:
        background = tokens.warningContainer;
        foreground = tokens.warning;
      case PillTone.error:
        background = scheme.errorContainer;
        foreground = scheme.onErrorContainer;
    }
    final textStyle = Theme.of(context).textTheme.labelSmall
        ?.copyWith(color: foreground, fontWeight: FontWeight.w700);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 13, color: foreground),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            ),
          ),
        ],
      ),
    );
  }
}

/// Тон [IconTile].
enum IconTileTone { primary, confirmed, signal, neutral, error }

/// Плитка с иконкой в скруглённом контейнере (без градиентов и теней).
class IconTile extends StatelessWidget {
  const IconTile({
    super.key,
    required this.icon,
    this.size = 44,
    this.tone = IconTileTone.primary,
    this.iconSize,
    this.semanticLabel,
  });

  final IconData icon;
  final double size;
  final IconTileTone tone;
  final double? iconSize;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.omniTokens;
    final Color background;
    final Color foreground;
    switch (tone) {
      case IconTileTone.primary:
        background = scheme.primaryContainer;
        foreground = scheme.onPrimaryContainer;
      case IconTileTone.confirmed:
        background = tokens.confirmedContainer;
        foreground = tokens.confirmed;
      case IconTileTone.signal:
        background = tokens.signalContainer;
        foreground = tokens.onSignalContainer;
      case IconTileTone.neutral:
        background = scheme.surfaceContainerHighest;
        foreground = scheme.onSurfaceVariant;
      case IconTileTone.error:
        background = scheme.errorContainer;
        foreground = scheme.onErrorContainer;
    }
    final tile = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(icon, size: iconSize ?? size * 0.52, color: foreground),
    );
    if (semanticLabel == null) return tile;
    return Semantics(label: semanticLabel, child: tile);
  }
}

/// Заголовок секции внутри панели: иконка, название, пояснение и действие.
class SectionTitle extends StatelessWidget {
  const SectionTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final info = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (icon != null) ...<Widget>[
          IconTile(icon: icon!, size: 36),
          const SizedBox(width: OmniSpace.md),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title, style: theme.textTheme.titleMedium),
              if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
    if (trailing == null) return info;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 560) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              info,
              const SizedBox(height: OmniSpace.xs),
              trailing!,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(child: info),
            const SizedBox(width: OmniSpace.sm),
            trailing!,
          ],
        );
      },
    );
  }
}

/// Компактная подсказка пустого состояния внутри секции/панели.
class EmptyHint extends StatelessWidget {
  const EmptyHint({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.md,
        vertical: OmniSpace.lg,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              IconTile(icon: icon, size: 48, tone: IconTileTone.neutral),
              const SizedBox(height: OmniSpace.md),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall,
              ),
              if (message != null && message!.isNotEmpty) ...<Widget>[
                const SizedBox(height: OmniSpace.xs),
                Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (action != null) ...<Widget>[
                const SizedBox(height: OmniSpace.md),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Метрика-плитка: подпись и значение.
///
/// Содержит ровно два текстовых узла (подпись и значение), чтобы внешние
/// проверки и семантика читали пару «подпись — значение» однозначно.
class MetricTile extends StatelessWidget {
  const MetricTile({
    super.key,
    required this.label,
    required this.value,
    this.icon,
  });

  final String label;
  final String value;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(minWidth: 80),
        padding: const EdgeInsets.symmetric(
          horizontal: OmniSpace.md,
          vertical: OmniSpace.sm,
        ),
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: 14, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
          ],
        ),
      ),
    );
  }
}

/// Плитка-действие: иконка, заголовок, описание и переход.
///
/// Используется для быстрых ссылок и карточек-ссылок; минимальная высота
/// сенсорной цели — 48 dp.
class ActionTile extends StatelessWidget {
  const ActionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.tone = IconTileTone.primary,
    this.selected = false,
    this.trailing,
    this.semanticLabel,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final IconTileTone tone;
  final bool selected;
  final Widget? trailing;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final surface = Material(
      color: selected ? scheme.primaryContainer : scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
        side: BorderSide(
          color: selected ? scheme.primary : scheme.outlineVariant,
          width: selected ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.md,
              vertical: OmniSpace.sm,
            ),
            child: Row(
              children: <Widget>[
                IconTile(icon: icon, size: 38, tone: tone),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: selected
                              ? scheme.onPrimaryContainer
                              : scheme.onSurface,
                        ),
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: selected
                                ? scheme.onPrimaryContainer
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: OmniSpace.xs),
                trailing ??
                    Icon(
                      Icons.chevron_right,
                      color: selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
              ],
            ),
          ),
        ),
      ),
    );
    if (semanticLabel == null) return surface;
    return Semantics(label: semanticLabel, button: true, child: surface);
  }
}

/// Фирменная марка OmniForge, собранная из контейнеров и иконки (без ассетов).
class OmniBrandMark extends StatelessWidget {
  const OmniBrandMark({super.key, this.size = 40});

  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = context.omniTokens;
    return Semantics(
      label: 'OmniForge',
      excludeSemantics: true,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: scheme.primary,
          borderRadius: BorderRadius.circular(size * 0.3),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Icon(
              Icons.precision_manufacturing_outlined,
              size: size * 0.56,
              color: scheme.onPrimary,
            ),
            Positioned(
              right: size * 0.15,
              top: size * 0.15,
              child: Container(
                width: size * 0.22,
                height: size * 0.22,
                decoration: BoxDecoration(
                  color: tokens.signal,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Подсказка сочетания клавиш (например, «Ctrl+K»).
class KeyboardHint extends StatelessWidget {
  const KeyboardHint({super.key, required this.label, this.onDark = false});

  final String label;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final background = onDark
        ? Colors.white.withValues(alpha: 0.16)
        : scheme.surfaceContainerHighest;
    final foreground = onDark ? Colors.white : scheme.onSurfaceVariant;
    final border = onDark
        ? Colors.white.withValues(alpha: 0.32)
        : scheme.outlineVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
