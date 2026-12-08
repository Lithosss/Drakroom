import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../app/motion.dart';
import 'depth_surface.dart';
import 'motion_widgets.dart';

/// One destination shown by [AppFloatingTabBar].
class AppTabItem {
  const AppTabItem({
    required this.label,
    required this.iconBuilder,
    this.semanticLabel,
    this.key,
  });

  final String label;
  final Widget Function(Color color) iconBuilder;
  final String? semanticLabel;
  final Key? key;
}

/// App-owned floating tab bar (§3.8, §5.5).
///
/// One glass capsule: a 24 dp backdrop blur under the `glass` tint and a
/// shadow outside the capsule. A single indicator slides between slots on the
/// emphasised curve. When [actions] is non-null the tabs leave (fade, rise
/// 10 dp) and the action bar takes the same capsule — selection mode in the
/// album — so the primary action sits exactly where the thumb already is.
class AppFloatingTabBar extends StatelessWidget implements PreferredSizeWidget {
  const AppFloatingTabBar({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    required this.tabs,
    this.height = AppSizes.floatingNavHeight,
    this.horizontalMargin = AppSizes.floatingNavSideMargin,
    this.topGap = AppSizes.floatingNavTopGap,
    this.bottomGap = AppSizes.floatingNavBottomGap,
    this.showLabels = true,
    this.overPhoto = false,
    this.frost = true,
    this.actions,
  }) : assert(tabs.length > 0),
       assert(selectedIndex >= 0 && selectedIndex < tabs.length);

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final List<AppTabItem> tabs;
  final double height;
  final double horizontalMargin;
  final double topGap;
  final double bottomGap;
  final bool showLabels;

  /// Whether photographs or content sit below the navigation. Off: the
  /// capsule is a solid raised fill on the bare canvas.
  final bool overPhoto;

  /// Whether that content moves under the capsule. Over a smooth field (the
  /// poster's sampled tint) the glass tint alone shows it; blurring a flat
  /// colour costs GPU and shows nothing.
  final bool frost;

  /// Contextual actions that replace the tabs inside the capsule.
  final Widget? actions;

  @override
  Size get preferredSize => Size.fromHeight(topGap + height + bottomGap);

  Widget _surface({required BorderRadius radius, required Widget child}) =>
      overPhoto
      ? DepthSurface.glass(
          key: const ValueKey('bottom-nav-surface'),
          radius: radius,
          frost: frost,
          child: child,
        )
      : DepthSurface(
          key: const ValueKey('bottom-nav-surface'),
          radius: radius,
          fill: AppColors.raised2,
          child: child,
        );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final safeBottom = media.padding.bottom;
    final reduced = media.disableAnimations;
    final capsuleHeight = showLabels || actions != null
        ? height
        : AppSizes.floatingNavHeightIconOnly;
    final radius = BorderRadius.circular(capsuleHeight / 2);
    final selectionDuration = reduced ? Duration.zero : Motion.move;
    final selecting = actions != null;

    // While the capsule carries actions the tabs are hidden from semantics,
    // and a tab bar without tabs is invalid.
    return Semantics(
      role: selecting ? null : SemanticsRole.tabBar,
      container: true,
      explicitChildNodes: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalMargin,
          topGap,
          horizontalMargin,
          bottomGap + safeBottom,
        ),
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.base),
          curve: Motion.settle,
          height: capsuleHeight,
          // The shadow stays outside the capsule (§3.5): painted under it,
          // the backdrop filter would sample it and turn the glass murky.
          child: OuterShadow(
            radius: radius,
            child: _surface(
              radius: radius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _Layer(
                    visible: !selecting,
                    rise: -10,
                    child: _TabRow(
                      tabs: tabs,
                      selectedIndex: selectedIndex,
                      onSelected: onSelected,
                      showLabels: showLabels,
                      capsuleHeight: capsuleHeight,
                      selectionDuration: selectionDuration,
                      reduced: reduced,
                    ),
                  ),
                  _Layer(
                    visible: selecting,
                    rise: 10,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: actions ?? const SizedBox.shrink(),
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

/// One of the two layers inside the capsule. The hidden layer fades in
/// [Motion.fast] and drifts [rise] dp over [Motion.base].
class _Layer extends StatelessWidget {
  const _Layer({
    required this.visible,
    required this.rise,
    required this.child,
  });

  final bool visible;
  final double rise;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return IgnorePointer(
      ignoring: !visible,
      child: ExcludeFocus(
        excluding: !visible,
        child: ExcludeSemantics(
          excluding: !visible,
          // Semantics follow [visible] through ExcludeSemantics; opacity 0
          // must not drop the tabs mid-fade or the tab bar reads as empty.
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            alwaysIncludeSemantics: true,
            duration: Motion.of(context, Motion.fast),
            curve: Motion.swap,
            child: AnimatedSlide(
              offset: visible || reduced ? Offset.zero : Offset(0, rise / 64),
              duration: Motion.of(context, Motion.base),
              curve: Motion.settle,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _TabRow extends StatelessWidget {
  const _TabRow({
    required this.tabs,
    required this.selectedIndex,
    required this.onSelected,
    required this.showLabels,
    required this.capsuleHeight,
    required this.selectionDuration,
    required this.reduced,
  });

  final List<AppTabItem> tabs;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool showLabels;
  final double capsuleHeight;
  final Duration selectionDuration;
  final bool reduced;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth = (constraints.maxWidth - 12) / tabs.length;
        final rtl = Directionality.of(context) == TextDirection.rtl;
        final visualIndex = rtl
            ? tabs.length - 1 - selectedIndex
            : selectedIndex;
        final alignment = tabs.length == 1
            ? 0.0
            : -1 + 2 * visualIndex / (tabs.length - 1);

        return Padding(
          padding: const EdgeInsets.all(6),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // One indicator slides between slots instead of three fading.
              AnimatedAlign(
                alignment: Alignment(alignment, 0),
                duration: selectionDuration,
                curve: Motion.emph,
                child: SizedBox(
                  width: slotWidth,
                  height: capsuleHeight - 12,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.ink.withValues(alpha: 0.13),
                      borderRadius: BorderRadius.circular(
                        (capsuleHeight - 12) / 2,
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  for (var i = 0; i < tabs.length; i++)
                    Expanded(
                      child: _TabItemView(
                        item: tabs[i],
                        selected: i == selectedIndex,
                        showLabels: showLabels,
                        reduced: reduced,
                        borderRadius: capsuleHeight / 2,
                        onTap: () {
                          if (i == selectedIndex) {
                            onSelected(i);
                            return;
                          }
                          HapticFeedback.selectionClick();
                          onSelected(i);
                        },
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TabItemView extends StatelessWidget {
  const _TabItemView({
    required this.item,
    required this.selected,
    required this.showLabels,
    required this.reduced,
    required this.borderRadius,
    required this.onTap,
  });

  final AppTabItem item;
  final bool selected;
  final bool showLabels;
  final bool reduced;
  final double borderRadius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = selected;
    return Semantics(
      role: SemanticsRole.tab,
      container: true,
      selected: active,
      label: item.semanticLabel ?? item.label,
      onTap: onTap,
      excludeSemantics: true,
      child: Pressable(
        key: item.key,
        onTap: onTap,
        radius: borderRadius,
        scale: .94,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: active ? 1 : 0),
          duration: reduced ? Duration.zero : Motion.fast,
          curve: Motion.swap,
          builder: (context, selectedAmount, _) {
            final color = Color.lerp(
              AppColors.ink3,
              AppColors.ink,
              selectedAmount,
            )!;
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Transform.scale(
                  scale: (1 + 0.06 * selectedAmount) * (showLabels ? 1 : 1.08),
                  child: item.iconBuilder(color),
                ),
                if (showLabels) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.tabLabel.copyWith(color: color),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
