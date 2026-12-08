import 'app_glyphs.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart'
    show HapticFeedback, SystemUiOverlayStyle;

import '../core/format.dart';
import '../features/album/album_page.dart';
import '../features/album/date_search_sheet.dart';
import '../features/album/download_flow.dart';
import '../features/connect/connect_page.dart';
import '../features/device/device_switcher_sheet.dart';
import '../features/download/download_page.dart';
import '../features/settings/settings_page.dart';
import '../state/camera_controller.dart';
import '../state/download_task.dart';
import '../widgets/poster_title_slot.dart';
import '../widgets/app_floating_tab_bar.dart';
import '../widgets/app_widgets.dart';
import '../widgets/glass_pill.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/transfer_pill.dart';
import 'app_icons.dart';
import 'app_theme.dart';
import 'motion.dart';
import 'routes.dart';

/// Opens the shared queue for pending photos and submitted transfers.
Future<void> openTransfers(BuildContext context, CameraController controller) {
  return Navigator.of(context).push(
    FocusPullRoute<void>(
      context: context,
      originRadius: AppSizes.transferPillHeight / 2,
      builder: (routeContext) => DownloadPage(controller: controller),
    ),
  );
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});

  final CameraController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late int _index = _readInitialTab();
  final List<ValueNotifier<double>> _scrollOffsets = List.generate(
    3,
    (_) => ValueNotifier<double>(0),
  );
  int _lastConnectionLostSerial = 0;
  int _lastReconnectedSerial = 0;

  /// The shell owns the watchdog timer so it is always cancelled with the
  /// widget tree; the controller only answers a single reachability probe.
  static const Duration _watchdogInterval = Duration(seconds: 10);
  Timer? _watchdogTimer;
  bool _watchdogInFlight = false;

  @override
  void initState() {
    super.initState();
    _lastConnectionLostSerial = widget.controller.connectionLostSerial;
    _lastReconnectedSerial = widget.controller.reconnectedSerial;
    widget.controller.addListener(_handleControllerChanged);
    _syncWatchdog();
  }

  @override
  void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, widget.controller)) return;
    oldWidget.controller.removeListener(_handleControllerChanged);
    widget.controller.addListener(_handleControllerChanged);
    _lastConnectionLostSerial = widget.controller.connectionLostSerial;
    _lastReconnectedSerial = widget.controller.reconnectedSerial;
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _syncWatchdog();
  }

  @override
  void dispose() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    widget.controller.removeListener(_handleControllerChanged);
    for (final notifier in _scrollOffsets) {
      notifier.dispose();
    }
    super.dispose();
  }

  /// §4.6: the selection count is announced ("已选择 3 张") as it changes,
  /// since the rolling digits in the header are invisible to a screen
  /// reader.
  int? _announcedCount;

  void _announceSelection() {
    final controller = widget.controller;
    final count = controller.selectionMode ? controller.selectedCount : null;
    if (count == _announcedCount) return;
    _announcedCount = count;
    if (count == null || !mounted) return;
    SemanticsService.sendAnnouncement(
      View.of(context),
      '已选择 $count 张',
      Directionality.of(context),
    );
  }

  /// Shows one reconnect prompt when the watchdog or a failed request notices
  /// that the camera went away, wherever the user is in the app.
  void _handleControllerChanged() {
    _syncWatchdog();
    _announceSelection();
    final back = widget.controller.reconnectedSerial;
    if (back != _lastReconnectedSerial) {
      _lastReconnectedSerial = back;
      // Reconnect → live, queued transfers resume, success toast (§4.2).
      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final waiting = widget.controller.downloadTasks
              .where((task) => task.status.isActive)
              .length;
          showAppSnack(
            context,
            waiting > 0 ? '已重新连接，继续导入 $waiting 张' : '已重新连接相机',
            type: AppSnackType.success,
          );
        });
      }
    }
    final serial = widget.controller.connectionLostSerial;
    if (serial == _lastConnectionLostSerial) return;
    _lastConnectionLostSerial = serial;
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _promptReconnect());
  }

  void _syncWatchdog() {
    if (!mounted) return;
    if (!widget.controller.isConnected) {
      _watchdogTimer?.cancel();
      _watchdogTimer = null;
      return;
    }
    _watchdogTimer ??= Timer(_watchdogInterval, () {
      _watchdogTimer = null;
      unawaited(_runWatchdog());
    });
  }

  Future<void> _runWatchdog() async {
    if (!mounted || !widget.controller.isConnected || _watchdogInFlight) return;
    _watchdogInFlight = true;
    try {
      await widget.controller.verifyConnection();
    } finally {
      _watchdogInFlight = false;
    }
    if (!mounted) return;
    _syncWatchdog();
  }

  /// Lost connection (§4.2): the header dot turns danger and pings, running
  /// transfers stop, and one actionable toast with a 10 s countdown offers
  /// the reconnect.
  void _promptReconnect() {
    if (!mounted) return;
    final paused = widget.controller.downloadTasks
        .where((task) => task.status == DownloadStatus.paused)
        .length;
    showAppSnack(
      context,
      paused > 0 ? '与相机的连接已断开，$paused 张已暂停' : '与相机的连接已断开',
      type: AppSnackType.error,
      icon: const GlyphIcon(
        AppGlyph.wifiOff,
        size: 20,
        color: AppColors.danger,
      ),
      duration: const Duration(seconds: 10),
      actionLabel: '重新连接',
      onAction: () => unawaited(widget.controller.reconnect()),
    );
  }

  int _readInitialTab() {
    if (!kIsWeb) return 0;
    return switch (Uri.base.queryParameters['tab']) {
      'album' => 1,
      'settings' => 2,
      _ => 0,
    };
  }

  void _selectTab(int index) {
    if (_index == index) return;
    // Leaving the album ends its editing mode, but keeps the pending list.
    if (widget.controller.selectionMode) widget.controller.exitSelectionMode();
    setState(() => _index = index);
  }

  /// True while the connect tab is showing the poster. The header then
  /// floats directly on the photo and drops its own blur band.
  bool get _showsPoster =>
      _index == 0 &&
      widget.controller.isConnected &&
      widget.controller.recentPhotos.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: kAppSystemUiStyle,
      child: Scaffold(
        key: const ValueKey('shell-scaffold'),
        backgroundColor: AppColors.canvas,
        body: BackdropGroup(
          child: Stack(
            fit: StackFit.expand,
            children: [
              FadeThroughIndexedStack(
                key: const ValueKey('home-pages'),
                index: _index,
                children: [
                  ConnectPage(
                    controller: widget.controller,
                    onBrowseAll: () => _selectTab(1),
                  ),
                  AlbumPage(
                    controller: widget.controller,
                    onConnectRequested: () => _selectTab(0),
                    scrollOffset: _scrollOffsets[1],
                    active: _index == 1,
                  ),
                  SettingsPage(
                    controller: widget.controller,
                    scrollOffset: _scrollOffsets[2],
                  ),
                ],
              ),
              Positioned.fill(
                child: ListenableBuilder(
                  listenable: widget.controller,
                  builder: (context, _) {
                    final onPoster = _showsPoster;
                    return Stack(
                      children: [
                        // The poster draws its own graduated blur inside the
                        // photo, so the band would double up there.
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            child: AnimatedOpacity(
                              opacity: onPoster ? 0 : 1,
                              duration: Motion.of(context, Motion.base),
                              curve: Motion.swap,
                              child: onPoster
                                  ? const SizedBox.shrink()
                                  : HeaderBackdrop(
                                      solidHeight:
                                          statusBarHeight +
                                          AppSizes.headerTopGap +
                                          AppSizes.headerHeight,
                                      fadeHeight: 24,
                                      overContent:
                                          _index == 2 ||
                                          (_index == 1 &&
                                              widget
                                                  .controller
                                                  .photos
                                                  .isNotEmpty),
                                    ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: _AppHeader(
                            index: _index,
                            controller: widget.controller,
                            onPoster: onPoster,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ListenableBuilder(
                  listenable: widget.controller.albumViewChanges,
                  builder: (context, _) => _AppNav(
                    index: _index,
                    onSelected: (index) {
                      // Re-tapping the album scrolls it home (§4.1).
                      if (index == _index && index == 1) {
                        _scrollOffsets[1].value = -1;
                      }
                      _selectTab(index);
                    },
                    controller: widget.controller,
                    overPhoto:
                        _index == 1 && widget.controller.photos.isNotEmpty ||
                        _index == 2 ||
                        _showsPoster,
                    frost: !_showsPoster,
                    selecting: _index == 1 && widget.controller.selectionMode,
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

class _AppHeader extends StatelessWidget {
  const _AppHeader({
    required this.index,
    required this.controller,
    required this.onPoster,
  });

  final int index;
  final CameraController controller;

  /// The connect tab is showing the poster: the header floats on a photo.
  final bool onPoster;

  static const _titles = ['连接', '相册', '设置'];

  /// The saved camera's state, compressed into the one line the header can
  /// afford now that the device card is gone.
  String _deviceStatus() {
    final camera = controller.activeCamera;
    if (camera == null) return '管理并连接你的相机';
    final suffix = camera.ssid.isEmpty ? '' : ' · Wi-Fi ${camera.ssid}';
    if (controller.connectionLost ||
        controller.phase == ConnectionPhase.error) {
      return '连接已断开$suffix';
    }
    if (controller.isConnected) return '已连接$suffix';
    if (controller.isConnecting || controller.isPairing) {
      return '正在连接…$suffix';
    }
    return '已保存$suffix';
  }

  DotTone get _statusTone {
    if (controller.connectionLost ||
        controller.phase == ConnectionPhase.error) {
      return DotTone.danger;
    }
    if (controller.isConnected) return DotTone.live;
    if (controller.isConnecting || controller.isPairing) return DotTone.busy;
    return DotTone.warn;
  }

  String _subtitle() {
    switch (index) {
      case 0:
        return _deviceStatus();
      case 1:
        if (controller.selectionMode) {
          return controller.selectedCount == 0
              ? '点按，或按住拖动来连续选择'
              : '已选择 ${controller.selectedCount} 张照片';
        }
        final selectedDate = controller.selectedDate;
        if (selectedDate != null) {
          final date = formatDate(selectedDate);
          if (controller.dateFilterLoading) return '正在读取 $date 的照片…';
          return '$date · ${controller.photos.length} 张';
        }
        final loading = controller.albumLoading;
        return switch (true) {
          _ when loading && controller.totalBuckets > 0 =>
            '正在扫描相机相册 · ${controller.loadedBuckets}/${controller.totalBuckets} 个日期',
          _ when loading => '正在扫描相机相册…',
          _ when controller.albumError != null => '相册读取失败 · 下拉可重试',
          _ when !controller.isConnected => '连接后可浏览相机里的照片',
          _ when controller.photos.isEmpty => '已索引 · 相机里还没有照片',
          _ => '已索引 ${controller.photos.length} 张照片',
        };
      default:
        return '传输、设备与外观';
    }
  }

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    final showProgress =
        index == 1 && controller.albumLoading && !controller.selectionMode;
    final totalBuckets = controller.totalBuckets;
    final progress = totalBuckets > 0
        ? (controller.loadedBuckets / totalBuckets).clamp(0.0, 1.0).toDouble()
        : null;

    final actions = _actions(context);
    // Settings shows the entry only while a transfer is unfinished; the
    // camera tabs keep it whenever there's something to download.
    final showDownloads = index == 2
        ? controller.hasUnfinishedDownloads
        : controller.isConnected ||
              controller.selectedCount > 0 ||
              controller.hasDownloadTasks;

    return Padding(
      key: const ValueKey('app-header'),
      padding: EdgeInsets.only(top: statusBarHeight + AppSizes.headerTopGap),
      child: SizedBox(
        height: AppSizes.headerHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSizes.pageHorizontalPadding,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: _buildTitles()),
                  const SizedBox(width: 8),
                  if (showDownloads)
                    FocusOrigin(
                      builder: (originContext) => TransferPill(
                        controller: controller,
                        overContent: onPoster,
                        light: onPoster,
                        onOpen: () => openTransfers(originContext, controller),
                        onFailed: (count) => showAppSnack(
                          context,
                          '$count 张照片未能下载',
                          type: AppSnackType.error,
                          duration: const Duration(seconds: 6),
                          actionLabel: '查看',
                          onAction: () => openTransfers(context, controller),
                        ),
                      ),
                    ),
                  if (showDownloads && actions.isNotEmpty)
                    const SizedBox(width: 8),
                  _Actions(actionsKey: _actionsKey(), children: actions),
                ],
              ),
            ),
            // Keep the scan hairline the width of the two-character title.
            Positioned(
              left: AppSizes.pageHorizontalPadding,
              width: AppText.serifTitle.fontSize! * 2,
              bottom: 0,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: showProgress ? 1 : 0,
                  duration: Motion.of(context, Motion.base),
                  child: showProgress
                      ? _HeaderProgress(
                          key: const ValueKey('header-album-progress'),
                          value: progress,
                        )
                      : const SizedBox(height: 2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTitles() {
    final selecting = index == 1 && controller.selectionMode;
    // A device name is a proper name, set in the sans like the camera's own
    // label; the tab words keep the serif. Same face in both selection
    // states: a title that changes text and font in one place jumps.
    final deviceTitle = index == 0 && controller.hasCameras;
    final titleText = selecting ? '已选择' : _titleText();
    final titleStyle = deviceTitle ? AppText.title : AppText.serifTitle;
    final swap = SwapText(
      titleText,
      textKey: const ValueKey('header-title'),
      style: titleStyle,
    );
    Widget titleLine = swap;
    if (onPoster) {
      // On the poster the title is painted by the poster itself, filled with
      // the photo's blurred colours (posterTitleSlot).
      titleLine = Builder(
        builder: (context) => PosterTitleProbe(
          text: titleText,
          style: titleStyle.copyWith(
            fontSize: MediaQuery.textScalerOf(
              context,
            ).scale(titleStyle.fontSize!),
            color: null,
          ),
          child: swap,
        ),
      );
    }
    final title = Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Flexible(child: titleLine),
        if (selecting) ...[
          const SizedBox(width: 8),
          RollingCount(
            key: const ValueKey('header-selection-count'),
            value: controller.selectedCount,
            style: AppText.title.copyWith(fontFeatures: AppText.tabular),
          ),
        ],
      ],
    );

    final subtitleStyle = AppText.secondary.copyWith(
      height: 1.3,
      color: onPoster ? AppColors.ink.withValues(alpha: 0.82) : AppColors.ink3,
      shadows: onPoster
          ? const [Shadow(color: Color(0x40000000), blurRadius: 8)]
          : null,
    );
    final subtitle = SwapText(
      _subtitle(),
      textKey: const ValueKey('header-subtitle'),
      style: subtitleStyle,
    );
    final showDot = index == 0 && controller.hasCameras;

    return MediaQuery.withClampedTextScaling(
      // Two lines must fit the 64 dp row at the 1.3 text-scale ceiling.
      maxScaleFactor: 1.15,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showDot) ...[
                RepaintBoundary(
                  child: PulseDot(
                    key: const ValueKey('header-status-dot'),
                    tone: _statusTone,
                  ),
                ),
                const SizedBox(width: 7),
              ],
              Flexible(child: subtitle),
            ],
          ),
        ],
      ),
    );
  }

  String _titleText() {
    if (index == 0 && controller.hasCameras) {
      return controller.deviceDisplayName;
    }
    return _titles[index];
  }

  /// Identifies the current action set, so the cluster crossfades only when
  /// the set itself changes (not on every rebuild).
  String _actionsKey() {
    if (index == 0) {
      return controller.activeCamera == null ? 'connect-add' : 'connect-more';
    }
    if (index != 1) return 'none';
    if (controller.selectionMode) return 'album-selecting';
    return controller.isConnected ? 'album-connected' : 'album-idle';
  }

  List<Widget> _actions(BuildContext context) {
    if (index == 0) {
      final camera = controller.activeCamera;
      return [
        _iconAction(
          key: ValueKey(
            camera == null ? 'header-device-switcher' : 'header-device-more',
          ),
          icon: camera == null ? AppGlyph.plus : AppGlyph.more,
          tooltip: camera == null ? '添加相机' : '设备操作',
          onTap: camera == null
              ? () => showDeviceSwitcher(context, controller)
              : () => showDeviceActions(context, controller, camera),
        ),
      ];
    }
    if (index != 1 || !controller.isConnected) return const [];

    if (controller.selectionMode) {
      final hasSelection = controller.selectedCount > 0;
      return [
        GlassPill(
          key: const ValueKey('header-clear-selection'),
          semanticLabel: '清除已选',
          overContent: onPoster,
          light: onPoster,
          height: AppSizes.headerActionSize,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          onTap: hasSelection ? controller.clearPhotoSelection : null,
          child: Text(
            '清除已选',
            style: GlassPill.labelStyle.copyWith(
              color: hasSelection ? AppColors.ink : AppColors.ink4,
            ),
          ),
        ),
      ];
    }

    return [
      _iconAction(
        key: const ValueKey('header-date-search'),
        icon: AppGlyph.calendar,
        tooltip: '按日期查看',
        onTap: () => showAlbumDateSearch(context, controller),
      ),
      const SizedBox(width: 8),
      _iconAction(
        key: const ValueKey('header-select'),
        icon: AppGlyph.select,
        tooltip: '选择照片',
        onTap: controller.photos.isEmpty
            ? null
            : () => controller.enterSelectionMode(),
      ),
    ];
  }

  Widget _iconAction({
    required Key key,
    required AppGlyph icon,
    required String tooltip,
    required VoidCallback? onTap,
  }) => Tooltip(
    message: tooltip,
    excludeFromSemantics: true,
    child: SizedBox.square(
      dimension: AppSizes.headerActionSize,
      child: GlassPill(
        key: key,
        semanticLabel: tooltip,
        overContent: onPoster,
        light: onPoster,
        height: AppSizes.headerActionSize,
        padding: EdgeInsets.zero,
        onTap: onTap,
        child: GlyphIcon(
          icon,
          size: 20,
          color: onTap != null ? AppColors.ink : AppColors.ink4,
        ),
      ),
    ),
  );
}

/// The header's action cluster. When the set changes it scales out to .92
/// and fades in [Motion.fadeOut], then the new set arrives over [Motion.fast].
class _Actions extends StatelessWidget {
  const _Actions({required this.actionsKey, required this.children});

  final String actionsKey;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return AnimatedSwitcher(
      duration: Motion.of(context, Motion.fast),
      reverseDuration: Motion.fadeOut,
      switchInCurve: Motion.settle,
      switchOutCurve: Motion.exit,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerRight,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: reduced
            ? child
            : ScaleTransition(
                scale: Tween(begin: 0.92, end: 1.0).animate(animation),
                child: child,
              ),
      ),
      child: Row(
        key: ValueKey(actionsKey),
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}

/// Album scan progress: a short 2 dp hairline below the album title block.
class _HeaderProgress extends StatelessWidget {
  const _HeaderProgress({super.key, required this.value});

  /// `0..1`, or null while the number of date buckets is unknown.
  final double? value;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    return Semantics(
      label: '相册加载进度',
      value: value == null ? null : '${(value * 100).round()}%',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(1),
        child: value == null
            ? const LinearProgressIndicator(
                minHeight: 2,
                backgroundColor: AppColors.line2,
                color: AppColors.paper,
              )
            : TweenAnimationBuilder<double>(
                tween: Tween(end: value),
                duration: Motion.of(context, Motion.base),
                builder: (context, v, _) => LinearProgressIndicator(
                  value: v,
                  minHeight: 2,
                  backgroundColor: AppColors.line2,
                  color: AppColors.paper,
                ),
              ),
      ),
    );
  }
}

class _AppNav extends StatelessWidget implements PreferredSizeWidget {
  const _AppNav({
    required this.index,
    required this.onSelected,
    required this.controller,
    required this.selecting,
    required this.overPhoto,
    required this.frost,
  });

  final int index;
  final ValueChanged<int> onSelected;
  final CameraController controller;

  /// The album is in selection mode: the capsule carries its actions.
  final bool selecting;
  final bool overPhoto;
  final bool frost;

  @override
  Size get preferredSize => Size.fromHeight(
    AppSizes.floatingNavTopGap +
        AppSizes.floatingNavHeight +
        AppSizes.floatingNavBottomGap,
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller.settingsViewChanges,
      builder: (context, _) => AppFloatingTabBar(
        key: const ValueKey('bottom-nav'),
        selectedIndex: index,
        onSelected: onSelected,
        showLabels: controller.showTabLabels,
        overPhoto: overPhoto,
        frost: frost,
        actions: selecting ? _SelectionActions(controller: controller) : null,
        tabs: [
          AppTabItem(
            key: const ValueKey('nav-connect'),
            label: '连接',
            iconBuilder: (color) => CameraGlyph(
              size: 23,
              color: color,
              variant: CameraGlyphVariant.navigation,
            ),
          ),
          AppTabItem(
            key: const ValueKey('nav-album'),
            label: '相册',
            iconBuilder: (color) => AlbumGlyph(size: 23, color: color),
          ),
          AppTabItem(
            key: const ValueKey('nav-settings'),
            label: '设置',
            iconBuilder: (color) => SettingsGlyph(size: 23, color: color),
          ),
        ],
      ),
    );
  }
}

/// Selection mode's action bar (§4.2): 取消 · 全选 · [下载 N 张]. It takes the
/// tab bar's capsule so the primary action is exactly where the thumb is.
class _SelectionActions extends StatelessWidget {
  const _SelectionActions({required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    final count = controller.selectedCount;
    final all =
        controller.photos.isNotEmpty &&
        controller.photos.every(
          (photo) => controller.isPhotoSelected(photo.id),
        );
    return Row(
      key: const ValueKey('selection-action-bar'),
      children: [
        AppTextButton(
          key: const ValueKey('selection-cancel'),
          label: '完成',
          flat: true,
          fontSize: 15,
          height: 48,
          color: AppColors.ink2,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          onPressed: controller.exitSelectionMode,
        ),
        AppTextButton(
          key: const ValueKey('selection-all'),
          label: all ? '取消全选' : '全选',
          flat: true,
          fontSize: 15,
          height: 48,
          color: AppColors.ink2,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          onPressed: () {
            HapticFeedback.selectionClick();
            if (all) {
              controller.setPhotosSelection(controller.photos, selected: false);
            } else {
              controller.selectAllPhotos();
            }
          },
        ),
        const SizedBox(width: 4),
        Expanded(
          child: PrimaryButton(
            key: const ValueKey('selection-download'),
            label: '下载 $count 张',
            height: 48,
            radius: 24,
            leading: const GlyphIcon(AppGlyph.download),
            onPressed: count == 0
                ? null
                : () => startPhotoDownloadFlow(
                    context,
                    controller,
                    controller.selectedPhotos,
                  ),
          ),
        ),
      ],
    );
  }
}
