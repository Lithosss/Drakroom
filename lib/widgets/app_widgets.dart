import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show ProgressiveBlur, ProgressiveBlurDirection;

import '../app/app_glyphs.dart';
import '../app/app_theme.dart';
import '../app/modal_routes.dart';
import '../app/motion.dart';
import 'depth_surface.dart';
import 'motion_widgets.dart';

/// Section label above a group (13/500 ink3), or the larger heading (17/600)
/// used where a section leads a page.
class AppSectionHead extends StatelessWidget {
  const AppSectionHead({
    super.key,
    required this.title,
    this.hint,
    this.trailing,
    this.large = false,
    this.padding,
    this.titleColor,
    this.hintColor,
  });

  final String title;

  /// Small count that trails the heading, e.g. "12 张".
  final String? hint;
  final Widget? trailing;
  final Color? titleColor;
  final Color? hintColor;
  final EdgeInsetsGeometry? padding;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final titleStyle = large
        ? AppText.heading.copyWith(color: titleColor)
        : const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            height: 1.3,
            color: AppColors.ink3,
          ).copyWith(color: titleColor);
    return Padding(
      padding:
          padding ?? EdgeInsets.fromLTRB(4, large ? 10 : 28, 4, large ? 8 : 10),
      child: Row(
        children: [
          // The heading and its count share one baseline.
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                ),
                if (hint != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      hint!,
                      maxLines: 1,
                      style: AppText.meta.copyWith(color: hintColor),
                    ),
                  ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A grouped list (§3.8): `raised`, radius 20, rows separated by hairlines
/// inset from 16.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.children,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
    this.color = AppColors.raised,
    this.dividerIndent = 0,
  });

  final List<Widget> children;
  final EdgeInsetsGeometry padding;
  final Color color;

  /// Start inset of the hairlines between rows, for rows that lead with an
  /// icon well: the line starts under the text, not under the icon.
  final double dividerIndent;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(
          Divider(
            height: 1,
            thickness: 1,
            indent: dividerIndent,
            color: AppColors.line,
          ),
        );
      }
      rows.add(children[i]);
    }
    return Container(
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
  }
}

/// Tappable row surface: a soft ink wash while pressed, no ripple.
class _RowTap extends StatefulWidget {
  const _RowTap({required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  State<_RowTap> createState() => _RowTapState();
}

class _RowTapState extends State<_RowTap> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    if (widget.onTap == null) return widget.child;
    return Semantics(
      button: true,
      child: Pressable(
        scale: 1,
        radius: AppRadius.sm,
        onPressedChange: (down) => setState(() => _down = down),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: _down ? Motion.tap : Motion.fast,
          color: _down ? AppColors.line : const Color(0x00000000),
          child: widget.child,
        ),
      ),
    );
  }
}

class InfoRow extends StatelessWidget {
  const InfoRow({
    super.key,
    required this.label,
    this.value,
    this.valueWidget,
    this.valueStyle,
    this.onTap,
  });

  final String label;
  final String? value;
  final Widget? valueWidget;
  final TextStyle? valueStyle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final textStyle =
        valueStyle ??
        const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: AppColors.ink,
          fontFeatures: AppText.tabular,
        );
    return _RowTap(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Text(
                label,
                style: const TextStyle(fontSize: 15, color: AppColors.ink2),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child:
                      valueWidget ??
                      Text(
                        value ?? '—',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: textStyle,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.trailing,
    this.onTap,
    this.minHeight = 56,
  });

  final String title;
  final String? subtitle;
  final Widget trailing;
  final VoidCallback? onTap;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    return _RowTap(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: AppText.rowTitle),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!, style: AppText.secondary),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              trailing,
            ],
          ),
        ),
      ),
    );
  }
}

enum PillTone { neutral, online, pending, error }

/// A short status word led by a dot: status colour never fills a surface.
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.text,
    this.tone = PillTone.neutral,
  });

  final String text;
  final PillTone tone;

  @override
  Widget build(BuildContext context) {
    final (dot, ink) = switch (tone) {
      PillTone.neutral => (DotTone.idle, AppColors.ink3),
      PillTone.online => (DotTone.live, AppColors.live),
      PillTone.pending => (DotTone.warn, AppColors.ink2),
      PillTone.error => (DotTone.danger, AppColors.danger),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PulseDot(tone: dot, size: 6),
        const SizedBox(width: 6),
        Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: ink,
            height: 1.2,
          ),
        ),
      ],
    );
  }
}

enum ButtonVariant { primary, secondary, ghost, danger }

/// The app's button (§3.8). Primary is paper on canvas; there is one per
/// view. Heights 52 / 44 / 32 carry radii 16 / 14 / 10.
class PrimaryButton extends StatefulWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.secondary = false,
    this.variant,
    this.busy = false,
    this.leading,
    this.height = 52,
    this.radius,
  });

  final String label;
  final VoidCallback? onPressed;

  /// Shorthand for [ButtonVariant.secondary].
  final bool secondary;
  final ButtonVariant? variant;
  final bool busy;
  final Widget? leading;
  final double height;

  /// Overrides the height-derived radius, e.g. inside the tab-bar capsule.
  final double? radius;

  @override
  State<PrimaryButton> createState() => _PrimaryButtonState();
}

class _PrimaryButtonState extends State<PrimaryButton> {
  bool _down = false;

  ButtonVariant get _variant =>
      widget.variant ??
      (widget.secondary ? ButtonVariant.secondary : ButtonVariant.primary);

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null && !widget.busy;
    final variant = _variant;
    final (Color fill, Color ink) = switch (variant) {
      _ when !enabled && !widget.busy => (
        variant == ButtonVariant.ghost
            ? const Color(0x00000000)
            : AppColors.raised2,
        AppColors.ink4,
      ),
      ButtonVariant.primary => (
        _down ? AppColors.paperPressed : AppColors.paper,
        AppColors.onPaper,
      ),
      ButtonVariant.secondary => (AppColors.raised2, AppColors.ink),
      ButtonVariant.ghost => (const Color(0x00000000), AppColors.ink2),
      ButtonVariant.danger => (AppColors.raised2, AppColors.danger),
    };
    final radius =
        widget.radius ??
        (widget.height >= 50
            ? AppRadius.button
            : widget.height >= 40
            ? AppRadius.md
            : AppRadius.sm);
    final textStyle =
        (widget.height >= 50
                ? AppText.button
                : widget.height >= 40
                ? AppText.buttonMedium
                : AppText.buttonSmall)
            .copyWith(color: ink);

    final leading = widget.busy
        ? SizedBox.square(
            key: const ValueKey('busy'),
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: ink),
          )
        : widget.leading == null
        ? null
        : IconTheme.merge(
            key: const ValueKey('leading'),
            data: IconThemeData(color: ink, size: 19),
            child: widget.leading!,
          );

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      onTap: enabled ? widget.onPressed : null,
      child: Pressable(
        radius: radius,
        onPressedChange: (down) => setState(() => _down = down),
        onTap: enabled ? widget.onPressed : null,
        child: AnimatedContainer(
          duration: Motion.fast,
          curve: Motion.swap,
          height: widget.height,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedSwitcher(
                duration: Motion.fast,
                child: leading == null
                    ? const SizedBox.shrink(key: ValueKey('none'))
                    : Padding(
                        key: leading.key,
                        padding: const EdgeInsets.only(right: 8),
                        child: leading,
                      ),
              ),
              Flexible(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textStyle,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Progressive blur band behind the tab header.
/// The blur eases from σ 24 to sharp together with the tint (canvas 84 % →
/// 76 % → clear), so content dissolves under the title instead of meeting a
/// hard blur edge. No colour matrix here: a uniform darkening would end in
/// an edge of its own.
class HeaderBackdrop extends StatelessWidget {
  const HeaderBackdrop({
    super.key,
    required this.solidHeight,
    this.fadeHeight = 24,
    this.overContent = true,
  });

  final bool overContent;
  final double solidHeight;
  final double fadeHeight;

  @override
  Widget build(BuildContext context) {
    final height = solidHeight + fadeHeight;
    final hold = (solidHeight / height).clamp(0.0, 1.0);
    final stops = <double>[0, hold];
    final top = overContent ? 0.84 : 1.0;
    final held = overContent ? 0.76 : 1.0;
    final colors = <Color>[
      AppColors.canvas.withValues(alpha: top),
      AppColors.canvas.withValues(alpha: held),
    ];
    for (var i = 1; i <= 4; i++) {
      final u = i / 4;
      final eased = u * u * (3 - 2 * u);
      stops.add(hold + (1 - hold) * u);
      colors.add(AppColors.canvas.withValues(alpha: held * (1 - eased)));
    }

    Widget band = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
          stops: stops,
        ),
      ),
    );
    if (overContent && DepthEffects.frost(context)) {
      band = Stack(
        fit: StackFit.expand,
        children: [
          const ProgressiveBlur(
            maxSigma: AppColors.blurSigma,
            direction: ProgressiveBlurDirection.topToBottom,
            falloff: 1.15,
          ),
          band,
        ],
      );
    }
    return IgnorePointer(
      child: SizedBox(height: height, width: double.infinity, child: band),
    );
  }
}

/// Compact text action ("恢复默认", "换日期", "查看全部"). [flat] is
/// borderless; otherwise it sits on a `raised2` fill.
class AppTextButton extends StatelessWidget {
  const AppTextButton({
    super.key,
    required this.label,
    this.onPressed,
    this.color = AppColors.ink,
    this.fontSize = 13,
    this.fontWeight = FontWeight.w600,
    this.height = 32,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
    this.tinted = false,
    this.flat = false,
    this.backgroundColor,
    this.child,
  });

  final String label;
  final VoidCallback? onPressed;
  final Color color;
  final double fontSize;
  final FontWeight fontWeight;
  final double height;
  final EdgeInsetsGeometry padding;

  /// A raised fill for key secondary actions.
  final bool tinted;
  final bool flat;
  final Color? backgroundColor;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final foreground = enabled ? color : AppColors.ink4;
    final background = flat
        ? const Color(0x00000000)
        : backgroundColor ?? (tinted ? AppColors.raised3 : AppColors.raised2);

    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: Pressable(
        onTap: onPressed,
        scale: 0.95,
        radius: AppRadius.sm,
        child: Container(
          height: height,
          padding: padding,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: DefaultTextStyle.merge(
              style: TextStyle(color: foreground),
              child: IconTheme.merge(
                data: IconThemeData(color: foreground),
                child:
                    child ??
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: fontSize,
                        fontWeight: fontWeight,
                        color: foreground,
                        height: 1.2,
                      ),
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A visible and announced input error, kept separate from the tinted field.
class AppFieldError extends StatelessWidget {
  const AppFieldError({super.key, required this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    final text = message;
    return AnimatedSize(
      duration: Motion.of(context, Motion.base),
      curve: Motion.settle,
      alignment: Alignment.topLeft,
      child: text == null
          ? const SizedBox(width: double.infinity)
          : Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const GlyphIcon(
                      AppGlyph.alert,
                      size: 16,
                      color: AppColors.danger,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        text,
                        style: AppText.secondary.copyWith(
                          color: AppColors.danger,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// Darkroom switch (§3.8): 51×31, paper track when on, thumb settles on the
/// spring curve and stretches while pressed.
class AppSwitch extends StatefulWidget {
  const AppSwitch({
    super.key,
    required this.value,
    this.onChanged,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  State<AppSwitch> createState() => _AppSwitchState();
}

class _AppSwitchState extends State<AppSwitch> {
  bool _down = false;

  void _toggle() {
    final onChanged = widget.onChanged;
    if (onChanged == null) return;
    HapticFeedback.selectionClick();
    onChanged(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    final on = widget.value;
    final thumbWidth = _down ? 31.0 : 27.0;
    return Semantics(
      label: widget.semanticLabel,
      toggled: on,
      enabled: enabled,
      onTap: enabled ? _toggle : null,
      child: Pressable(
        radius: 16,
        scale: 1,
        onPressedChange: (down) => setState(() => _down = down),
        onTap: enabled ? _toggle : null,
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: AnimatedContainer(
            duration: Motion.fast,
            curve: Motion.swap,
            width: 51,
            height: 31,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: on ? AppColors.paper : AppColors.raised3,
              borderRadius: BorderRadius.circular(16),
            ),
            child: AnimatedAlign(
              alignment: on ? Alignment.centerRight : Alignment.centerLeft,
              duration: Motion.of(context, Motion.base),
              curve: Motion.spring,
              child: AnimatedContainer(
                duration: Motion.fast,
                width: thumbWidth,
                height: 27,
                decoration: BoxDecoration(
                  color: on ? AppColors.canvas : AppColors.ink2,
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Segmented control (§3.8): one sliding thumb over a `raised2` track.
class AppSegmented<T> extends StatelessWidget {
  const AppSegmented({
    super.key,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onChanged,
    this.keyOf,
  });

  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onChanged;
  final Key Function(T value)? keyOf;

  @override
  Widget build(BuildContext context) {
    final index = values.indexOf(selected).clamp(0, values.length - 1);
    final alignX = values.length == 1
        ? 0.0
        : -1 + 2 * index / (values.length - 1);
    return Container(
      height: 40,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.raised2,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Stack(
        children: [
          AnimatedAlign(
            alignment: Alignment(alignX, 0),
            duration: Motion.of(context, Motion.move),
            curve: Motion.emph,
            child: FractionallySizedBox(
              widthFactor: 1 / values.length,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.ink.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
            ),
          ),
          Row(
            children: [
              for (final value in values)
                Expanded(
                  child: Semantics(
                    inMutuallyExclusiveGroup: true,
                    selected: value == selected,
                    button: true,
                    child: Pressable(
                      key: keyOf?.call(value),
                      radius: 9,
                      onTap: () {
                        if (value == selected) return;
                        HapticFeedback.selectionClick();
                        onChanged(value);
                      },
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: Motion.fast,
                          style: DefaultTextStyle.of(context).style.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: value == selected
                                ? AppColors.ink
                                : AppColors.ink3,
                          ),
                          child: Text(
                            labelOf(value),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Round 40 dp action (§3.8). Over photographs pass [glass] for the blurred
/// fill that keeps the glyph legible on any frame.
class CircleIconButton extends StatelessWidget {
  const CircleIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.busy = false,
    this.size = 40,
    this.iconSize,
    this.badgeCount = 0,
    this.backgroundColor,
    this.foregroundColor,
    this.badgeColor,
    this.badgeInk,
    this.semanticLabel,
    this.glass = false,
    this.lightGlass = false,
    this.glyph,
  });

  final AppGlyph icon;

  /// Replaces the [icon] when the button shows a state, such as the viewer's
  /// download morph (arrow → progress ring → check).
  final Widget? glyph;
  final String tooltip;
  final Color? badgeColor;
  final Color? badgeInk;
  final String? semanticLabel;
  final VoidCallback? onPressed;
  final bool busy;
  final double size;
  final double? iconSize;
  final int badgeCount;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final bool glass;

  /// Light on-photo glass (implies [glass]).
  final bool lightGlass;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    final ink = foregroundColor ?? AppColors.ink;
    final foreground = enabled ? ink : ink.withValues(alpha: 0.4);
    final background = backgroundColor ?? AppColors.ink.withValues(alpha: 0.08);
    final glyphSize = iconSize ?? (size * 0.5).clamp(16.0, 20.0).toDouble();
    final glyph = busy
        ? SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(strokeWidth: 2, color: foreground),
          )
        : this.glyph ?? GlyphIcon(icon, size: glyphSize, color: foreground);

    final content = SizedBox(
      width: size,
      height: size,
      child: Center(child: glyph),
    );
    final disc = glass || lightGlass
        ? DepthSurface.glass(
            radius: BorderRadius.circular(size / 2),
            light: lightGlass,
            child: content,
          )
        : AnimatedContainer(
            duration: Motion.of(context, Motion.fast),
            decoration: BoxDecoration(
              color: background,
              shape: BoxShape.circle,
            ),
            child: content,
          );

    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: semanticLabel ?? tooltip,
        onTap: enabled ? onPressed : null,
        excludeSemantics: true,
        child: Pressable(
          onTap: enabled ? onPressed : null,
          scale: 0.98,
          radius: size / 2,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  disc,
                  if (badgeCount > 0)
                    Positioned(
                      top: -3,
                      right: -3,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 18),
                        height: 18,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: badgeColor ?? AppColors.paper,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Center(
                          child: Text(
                            badgeCount > 9 ? '9+' : '$badgeCount',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              height: 1,
                              color: badgeInk ?? AppColors.onPaper,
                              fontFeatures: AppText.tabular,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Placeholder block with the slow shimmer of §5.7 (still under reduced
/// motion).
class AppSkeleton extends StatelessWidget {
  const AppSkeleton({
    super.key,
    required this.height,
    this.width,
    this.radius = AppRadius.xs,
  });

  final double height;
  final double? width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Shimmer(
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: AppColors.raised,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }
}

/// A slow ink band sweeping across its child: 1400 ms, linear (§5.7).
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});

  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Motion.reduced(context)) return widget.child;
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final x = -1.4 + 2.8 * _controller.value;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(x - 0.6, -0.2),
            end: Alignment(x + 0.6, 0.2),
            colors: [
              AppColors.raised,
              AppColors.ink.withValues(alpha: 0.06),
              AppColors.raised,
            ].map((c) => Color.alphaBlend(c, AppColors.raised)).toList(),
          ).createShader(bounds),
          child: child,
        );
      },
    );
  }
}

class Chevron extends StatelessWidget {
  const Chevron({super.key, this.size = 20, this.color = AppColors.ink4});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return GlyphIcon(AppGlyph.chevron, size: size, color: color);
  }
}

/// D3 sheet. The route dims/defocuses its parent; the sheet paints tint only.
Future<T?> showAppSheet<T>(BuildContext context, {required Widget child}) {
  final navigator = Navigator.of(context);
  final stacked = ModalRoute.of(context) is PopupRoute;
  return navigator.push(
    DarkroomSheetRoute<T>(
      reduced: Motion.reduced(context),
      stacked: stacked,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      builder: (sheetContext) {
        final media = MediaQuery.of(sheetContext);
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: media.size.height * .86,
            maxWidth: 480,
          ),
          child: DepthSurface.modal(
            radius: const BorderRadius.vertical(
              top: Radius.circular(AppRadius.xl),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                10,
                20,
                24 + media.padding.bottom + media.viewInsets.bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 5,
                      decoration: BoxDecoration(
                        color: AppColors.line2,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Flexible(child: child),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

enum AppSnackType { info, success, error }

/// One floating toast at a time (§3.8, §5.5): raised-3, a status glyph, an
/// optional action with a countdown line along the bottom, lifted above the
/// tab bar.
VoidCallback? showAppSnack(
  BuildContext context,
  String message, {
  AppSnackType type = AppSnackType.info,
  Duration duration = const Duration(milliseconds: 2600),
  Widget? icon,
  String? actionLabel,
  VoidCallback? onAction,
  double? bottom,
}) {
  if (!context.mounted) return null;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return null;

  switch (type) {
    case AppSnackType.success:
      unawaited(successHaptic());
    case AppSnackType.error:
      HapticFeedback.heavyImpact();
    case AppSnackType.info:
      break;
  }

  final effectiveIcon =
      icon ??
      switch (type) {
        AppSnackType.info => const GlyphIcon(
          AppGlyph.info,
          size: 20,
          color: AppColors.ink2,
        ),
        AppSnackType.success => const _DrawnCheck(),
        AppSnackType.error => const GlyphIcon(
          AppGlyph.alert,
          size: 20,
          color: AppColors.danger,
        ),
      };
  final hasAction = actionLabel != null && onAction != null;

  messenger.clearSnackBars();
  final controller = messenger.showSnackBar(
    SnackBar(
      padding: EdgeInsets.zero,
      backgroundColor: AppColors.raised3,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      content: Semantics(
        liveRegion: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(14, 12, hasAction ? 6 : 14, 12),
              child: Row(
                children: [
                  IconTheme.merge(
                    data: const IconThemeData(size: 20),
                    child: effectiveIcon,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      message,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.4,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                  if (hasAction) ...[
                    const SizedBox(width: 8),
                    AppTextButton(
                      label: actionLabel,
                      fontSize: 14,
                      tinted: true,
                      onPressed: () {
                        messenger.hideCurrentSnackBar();
                        onAction();
                      },
                    ),
                  ],
                ],
              ),
            ),
            if (hasAction) _CountdownLine(duration: duration),
          ],
        ),
      ),
      duration: duration,
      margin: EdgeInsets.fromLTRB(
        AppSizes.pageHorizontalPadding,
        0,
        AppSizes.pageHorizontalPadding,
        bottom ?? AppSizes.bottomNavInset(context) + 8,
      ),
    ),
    // §5.5: toasts rise over `base` on `settle` and leave over `fast` on
    // `exit`; under reduced motion they only fade.
    snackBarAnimationStyle: Motion.reduced(context)
        ? AnimationStyle(
            duration: Motion.reducedFade,
            reverseDuration: Motion.reducedFade,
          )
        : AnimationStyle(
            duration: Motion.enter,
            reverseDuration: Motion.fast,
            curve: Motion.settle,
            reverseCurve: Motion.exit,
          ),
  );
  return () => controller.close();
}

class _CountdownLine extends StatelessWidget {
  const _CountdownLine({required this.duration});

  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: 0),
      duration: duration,
      builder: (context, value, _) => Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: value,
          child: Container(height: 2, color: AppColors.ink3),
        ),
      ),
    );
  }
}

/// The success glyph draws itself in (§5.6): 360 ms after a 120 ms delay.
class _DrawnCheck extends StatelessWidget {
  const _DrawnCheck();

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: reduced ? 1 : 0, end: 1),
      duration: const Duration(milliseconds: 480),
      builder: (context, raw, _) => CustomPaint(
        size: const Size.square(20),
        painter: _CheckPainter(
          Motion.settle.transform(((raw - 0.25) / 0.75).clamp(0.0, 1.0)),
        ),
      ),
    );
  }
}

class _CheckPainter extends CustomPainter {
  const _CheckPainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    final paint = Paint()
      ..color = AppColors.live
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawCircle(Offset(12 * s, 12 * s), 8.6 * s, paint);
    final path = Path()
      ..moveTo(8.2 * s, 12.3 * s)
      ..lineTo(10.8 * s, 14.9 * s)
      ..lineTo(15.8 * s, 9.7 * s);
    for (final metric in path.computeMetrics()) {
      canvas.drawPath(metric.extractPath(0, metric.length * t), paint);
    }
  }

  @override
  bool shouldRepaint(_CheckPainter old) => old.t != t;
}

/// D3/D4 dialog. A small trigger (e.g. a row) provides the reveal origin.
Future<T?> _showDarkroomDialog<T>(BuildContext context, WidgetBuilder builder) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final box = context.findRenderObject();
  final overlay = navigator.context.findRenderObject();
  Rect? origin;
  if (box is RenderBox &&
      overlay is RenderBox &&
      box.hasSize &&
      box.size.height <= 104) {
    origin = MatrixUtils.transformRect(
      box.getTransformTo(overlay),
      Offset.zero & box.size,
    );
  }
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  return navigator.push(
    DarkroomDialogRoute<T>(
      builder: (context) => themes.wrap(builder(context)),
      reduced: Motion.reduced(context),
      stacked: ModalRoute.of(context) is PopupRoute,
      origin: origin,
    ),
  );
}

class _DarkroomDialog extends StatelessWidget {
  const _DarkroomDialog({
    required this.title,
    required this.message,
    required this.actions,
  });

  final String title;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: DepthSurface.modal(
            radius: BorderRadius.circular(AppRadius.lg),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(title, style: AppText.heading),
                    const SizedBox(height: 8),
                    Text(
                      message,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.55,
                        color: AppColors.ink2,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        for (var i = 0; i < actions.length; i++) ...[
                          if (i > 0) const SizedBox(width: 8),
                          Expanded(child: actions[i]),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A centred message. Only for problems the user must acknowledge; the tone
/// colours nothing but the words of a destructive confirmation.
Future<void> showAppDialog(
  BuildContext context, {
  required String title,
  required String message,
  String actionLabel = '知道了',
  AppGlyph icon = AppGlyph.info,
  Color tone = AppColors.ink,
}) async {
  await _showDarkroomDialog<void>(
    context,
    (dialogContext) => _DarkroomDialog(
      title: title,
      message: message,
      actions: [
        PrimaryButton(
          label: actionLabel,
          height: 44,
          onPressed: () => Navigator.of(dialogContext).pop(),
        ),
      ],
    ),
  );
}

/// Confirmation with an optional destructive action. Returns `true` only
/// when [confirmLabel] is pressed.
Future<bool> showAppConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确认',
  String cancelLabel = '取消',
  bool destructive = false,
  AppGlyph icon = AppGlyph.info,
}) async {
  final result = await _showDarkroomDialog<bool>(
    context,
    (dialogContext) => _DarkroomDialog(
      title: title,
      message: message,
      actions: [
        PrimaryButton(
          label: cancelLabel,
          height: 44,
          variant: ButtonVariant.secondary,
          onPressed: () => Navigator.of(dialogContext).pop(false),
        ),
        PrimaryButton(
          label: confirmLabel,
          height: 44,
          variant: destructive ? ButtonVariant.danger : ButtonVariant.primary,
          onPressed: () => Navigator.of(dialogContext).pop(true),
        ),
      ],
    ),
  );
  return result ?? false;
}
