import '../../app/app_glyphs.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../app/app_icons.dart';
import '../../app/app_theme.dart';
import '../../app/motion.dart';
import '../../core/pairing/pairing_models.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../device/device_switcher_sheet.dart';
import '../pair/pair_sheet.dart';
import 'poster_page.dart';

/// The connect tab.
///
/// Once a camera is connected and its album has landed the tab becomes a
/// poster page: one photo at two thirds of the window, the newest frames as a
/// strip underneath. Everything before that point keeps the plain connection
/// copy, because there is no picture to lead with yet.
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.controller, this.onBrowseAll});

  final CameraController controller;

  /// Switches to the album tab; the poster only previews recent shots.
  final VoidCallback? onBrowseAll;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// §5.8 "connecting → connected": the brackets lock and blink, the card
  /// holds that confirmation for [Motion.lockHold], and only then does the
  /// setup content give way to the poster, whose first photo develops in.
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: Motion.lockHold,
  );

  /// The previous build showed the connection card mid-attempt.
  bool _wasConnecting = false;
  bool _holding = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hold.dispose();
    super.dispose();
  }

  /// Back from Settings with the join guide up (iOS): look for the camera
  /// right away, so the user does not have to tap anything to connect.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.controller.awaitingManualJoin) {
      unawaited(widget.controller.checkManualJoin());
    }
  }

  bool _connecting(CameraController controller) =>
      controller.phase == ConnectionPhase.connecting ||
      controller.pairingPhase.isBusy ||
      (controller.isConnected &&
          controller.recentPhotos.isEmpty &&
          controller.albumLoading);

  void _startHold() {
    if (_holding) return;
    _holding = true;
    _hold.forward(from: 0).whenCompleteOrCancel(() {
      if (mounted) setState(() => _holding = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller.connectViewChanges,
      builder: (context, _) {
        final posterReady =
            controller.isConnected && controller.recentPhotos.isNotEmpty;
        // Only a connection the user watched gets the hold; a poster that is
        // simply there (cold start, returning to the tab) shows at once.
        if (posterReady && _wasConnecting && !Motion.reduced(context)) {
          _startHold();
        }
        if (!posterReady) {
          _hold.stop();
          _holding = false;
        }
        _wasConnecting = _connecting(controller);

        final Widget child;
        if (posterReady && !_holding) {
          child = PosterPage(
            key: const ValueKey('connect-poster'),
            controller: controller,
            onBrowseAll: widget.onBrowseAll,
          );
        } else if (controller.isConnected &&
            !posterReady &&
            !controller.albumLoading) {
          // Reading the first photos is the last stage of the connection:
          // keep the card's scan animation and its staged list running so
          // the wait never swaps to a second loading treatment.
          child = _AlbumLanding(
            key: const ValueKey('connect-landing'),
            controller: controller,
          );
        } else {
          final hasCamera = controller.hasCameras;
          child = ListView(
            key: const ValueKey('connect-setup'),
            padding: EdgeInsets.fromLTRB(
              AppSizes.pageHorizontalPadding,
              AppSizes.contentTopInset(context) + AppSizes.contentTopGap,
              AppSizes.pageHorizontalPadding,
              AppSizes.bottomNavInset(context) + 20,
            ),
            children: [
              _ConnectionPanel(controller: controller),
              if (!hasCamera) ...[
                const SizedBox(height: 24),
                _PairingGuide(controller: controller),
              ],
            ],
          );
        }
        // Setup swap (§5.4): the outgoing state fades and settles back to
        // 0.98 on the exit curve; the incoming one rises on the settle curve.
        // The poster's photo then plays its own develop.
        return AnimatedSwitcher(
          duration: Motion.of(context, Motion.enter),
          reverseDuration: Motion.of(context, Motion.fast),
          switchInCurve: Motion.settle,
          switchOutCurve: Motion.exit,
          layoutBuilder: (current, previous) =>
              Stack(fit: StackFit.expand, children: [...previous, ?current]),
          transitionBuilder: (child, animation) {
            final reduced = Motion.reduced(context);
            return FadeTransition(
              opacity: animation,
              child: reduced
                  ? child
                  : ScaleTransition(
                      scale: Tween(begin: 0.98, end: 1.0).animate(animation),
                      child: child,
                    ),
            );
          },
          child: child,
        );
      },
    );
  }
}

/// Connected and the album read has finished, but there is no photo to lead
/// with: the camera came back empty or the read failed. The wait itself stays
/// on the connection card, whose scan animation runs through the album step.
class _AlbumLanding extends StatelessWidget {
  const _AlbumLanding({super.key, required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    final error = controller.albumError;
    return ListView(
      key: const ValueKey('album-landing'),
      padding: EdgeInsets.fromLTRB(
        AppSizes.pageHorizontalPadding,
        AppSizes.contentTopInset(context) + AppSizes.contentTopGap,
        AppSizes.pageHorizontalPadding,
        AppSizes.bottomNavInset(context) + 20,
      ),
      children: [
        const AppSectionHead(
          title: '最近拍摄',
          large: true,
          padding: EdgeInsets.fromLTRB(0, 4, 0, 12),
        ),
        _RecentEmpty(
          message: error ?? '相机里还没有照片',
          onRetry: error == null ? null : controller.refreshAlbum,
        ),
      ],
    );
  }
}

enum _DeviceAction { switchDevice, reconnect, repair, disconnect, forget }

/// Opens the device sheet: switch camera, reconnect, re-pair, disconnect,
/// forget, and copy the camera Wi-Fi name.
Future<void> showDeviceActions(
  BuildContext context,
  CameraController controller,
  PairedCamera camera,
) async {
  final connected = controller.isConnected;
  final busy = controller.isConnecting || controller.isPairing;
  final action = await showAppSheet<_DeviceAction>(
    context,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header block (§4.2 device sheet): glyph, model, status + SSID, and
        // the copy action that confirms in place. Insets put the avatar on
        // the rows' icon column and the text on their label column.
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 2, 0),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: const BoxDecoration(
                  color: AppColors.raised2,
                  shape: BoxShape.circle,
                ),
                child: const Center(
                  child: CameraGlyph(
                    size: 22,
                    color: AppColors.ink,
                    variant: CameraGlyphVariant.compact,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      camera.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.sheetTitle,
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        PulseDot(
                          tone: busy
                              ? DotTone.busy
                              : connected
                              ? DotTone.live
                              : DotTone.warn,
                          size: 6,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            connected ? '已连接 · ${camera.ssid}' : camera.ssid,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.secondaryOnGlass.copyWith(
                              height: 1.3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              _CopySsidButton(ssid: camera.ssid),
            ],
          ),
        ),
        const SizedBox(height: 20),
        AppCard(
          padding: EdgeInsets.zero,
          // Under the label: 16 padding + 32 icon well + 14 gap.
          dividerIndent: 62,
          children: [
            _DeviceRow(
              key: const ValueKey('device-action-switch'),
              icon: AppGlyph.swap,
              label: '切换设备',
              subtitle: controller.cameraCount > 1
                  ? '在已添加的 ${controller.cameraCount} 台相机之间切换'
                  : '管理设备列表或添加新相机',
              showChevron: true,
              onTap: () =>
                  Navigator.of(context).pop(_DeviceAction.switchDevice),
            ),
            _DeviceRow(
              key: const ValueKey('device-action-connection'),
              icon: connected ? AppGlyph.unlink : AppGlyph.wifi,
              label: busy
                  ? '正在连接…'
                  : connected
                  ? '断开连接'
                  : '连接相机',
              subtitle: busy
                  ? '请保持相机处于 Wi-Fi 发送模式'
                  : connected
                  ? '保留设备记录，下次可以直接连接'
                  : '加入相机 Wi-Fi 并重新连接',
              onTap: busy
                  ? null
                  : () => Navigator.of(context).pop(
                      connected
                          ? _DeviceAction.disconnect
                          : _DeviceAction.reconnect,
                    ),
            ),
            _DeviceRow(
              key: const ValueKey('device-action-repair'),
              icon: AppGlyph.pair,
              label: '重新配对',
              subtitle: '更新相机 Wi-Fi 名称或密码',
              onTap: () => Navigator.of(context).pop(_DeviceAction.repair),
            ),
          ],
        ),
        const SizedBox(height: 12),
        // The destructive action is isolated by position, and only its words
        // carry the danger colour; no tinted surface.
        AppCard(
          padding: EdgeInsets.zero,
          children: [
            _DeviceRow(
              key: const ValueKey('device-action-forget'),
              icon: AppGlyph.trash,
              label: '忘记此设备',
              subtitle: '删除设备记录和保存的 Wi-Fi 密码',
              destructive: true,
              onTap: () => Navigator.of(context).pop(_DeviceAction.forget),
            ),
          ],
        ),
      ],
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _DeviceAction.switchDevice:
      await showDeviceSwitcher(context, controller);
    case _DeviceAction.reconnect:
      await controller.connectCamera();
    case _DeviceAction.repair:
      await _openPairing(context, controller, existing: camera);
    case _DeviceAction.disconnect:
      final confirmed = await showAppConfirmDialog(
        context,
        title: '断开连接？',
        message: '断开后仍会保留这台设备，下次可以重新连接。',
        confirmLabel: '断开',
        icon: AppGlyph.unlink,
      );
      if (confirmed) controller.disconnect();
    case _DeviceAction.forget:
      await _forgetCamera(context, controller, camera);
  }
}

/// One row of the device sheet's grouped list (§3.8): 56 dp minimum, a
/// 32 dp icon well, title and subtitle, optional chevron.
class _DeviceRow extends StatefulWidget {
  const _DeviceRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.destructive = false,
    this.showChevron = false,
  });

  final AppGlyph icon;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool destructive;
  final bool showChevron;

  @override
  State<_DeviceRow> createState() => _DeviceRowState();
}

class _DeviceRowState extends State<_DeviceRow> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final ink = !enabled
        ? AppColors.ink4
        : widget.destructive
        ? AppColors.danger
        : AppColors.ink;
    return Semantics(
      button: true,
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: enabled ? () => setState(() => _down = false) : null,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: _down ? Motion.tap : Motion.fast,
          color: _down ? AppColors.line : const Color(0x00000000),
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: AppColors.raised3,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: GlyphIcon(widget.icon, size: 18, color: ink),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.label,
                      style: AppText.rowTitle.copyWith(color: ink),
                    ),
                    if (widget.subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle!,
                        style: AppText.secondaryOnGlass.copyWith(height: 1.35),
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.showChevron) const Chevron(),
            ],
          ),
        ),
      ),
    );
  }
}

/// Copies a value (the camera's Wi-Fi name by default); the glyph morphs
/// copy → check (`live`, pop) for 1.6 s so the confirmation sits where the
/// finger is (§4.2).
class _CopySsidButton extends StatefulWidget {
  const _CopySsidButton({
    required this.ssid,
    this.what = 'Wi-Fi 名称',
    this.buttonKey = const ValueKey('device-copy-ssid'),
  });

  /// The text placed on the clipboard.
  final String ssid;

  /// What is being copied, for the spoken label ("复制 …" / "… 已复制").
  final String what;
  final Key buttonKey;

  @override
  State<_CopySsidButton> createState() => _CopySsidButtonState();
}

class _CopySsidButtonState extends State<_CopySsidButton>
    with SingleTickerProviderStateMixin {
  /// Holds the check; a ticker rather than a timer so tests can settle it.
  late final AnimationController _hold =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1600),
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _copied = false);
        }
      });
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.ssid));
    if (!mounted) return;
    unawaited(successHaptic());
    setState(() => _copied = true);
    _hold.forward(from: 0);
    SemanticsService.sendAnnouncement(
      View.of(context),
      '${widget.what}已复制',
      Directionality.of(context),
    );
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: _copied ? '${widget.what}已复制' : '复制${widget.what}',
      excludeSemantics: true,
      onTap: _copy,
      child: Pressable(
        key: widget.buttonKey,
        onTap: _copy,
        scale: 0.9,
        child: SizedBox.square(
          dimension: 44,
          child: Center(
            child: AnimatedSwitcher(
              duration: Motion.of(context, Motion.base),
              switchInCurve: Motion.pop,
              switchOutCurve: Motion.exit,
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: Tween(begin: 0.4, end: 1.0).animate(animation),
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: _copied
                  ? const GlyphIcon(
                      AppGlyph.check,
                      key: ValueKey('copied'),
                      size: 20,
                      color: AppColors.live,
                    )
                  : const GlyphIcon(
                      AppGlyph.copy,
                      key: ValueKey('copy'),
                      size: 18,
                      color: AppColors.ink3,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConnectionPanel extends StatelessWidget {
  const _ConnectionPanel({required this.controller});

  final CameraController controller;

  static const _stepLabels = {
    ConnectionStep.wifi: '加入相机 Wi-Fi',
    ConnectionStep.service: '确认相机服务',
    ConnectionStep.album: '读取最近照片',
  };

  /// Running detail under the active step.
  static const _stepDetail = {
    ConnectionStep.wifi: '正在加入相机的 DIRECT- 网络…',
    ConnectionStep.service: '正在询问相机的媒体服务…',
    ConnectionStep.album: '正在读取最新的日期文件夹…',
  };

  static const _failureTitle = {
    ConnectionStep.wifi: '没能加入相机 Wi-Fi',
    ConnectionStep.service: '相机没有响应',
    ConnectionStep.album: '读取照片失败',
  };

  static const _failureHint = {
    ConnectionStep.wifi: '确认相机屏幕仍显示 Wi-Fi 信息，或在系统设置里手动加入后重试。',
    ConnectionStep.service: '确认相机处于「发送到智能手机」界面，然后重试。',
    ConnectionStep.album: '相机已连接，但没能读出照片。可以重试，或到相册页下拉刷新。',
  };

  @override
  Widget build(BuildContext context) {
    final connected = controller.isConnected;
    // Reading the first album page is the connection's last stage: keep the
    // card, its scan animation and its step list running for it instead of
    // handing the wait to a skeleton that replaces this card.
    final albumReading =
        connected && controller.recentPhotos.isEmpty && controller.albumLoading;
    final busy =
        controller.phase == ConnectionPhase.connecting ||
        controller.pairingPhase.isBusy ||
        albumReading;
    final lost = controller.connectionLost;
    final hasCamera = controller.hasCameras;
    final manual = controller.pairingPhase == PairingPhase.manual;
    final name = controller.deviceDisplayName;
    final failedStep = busy ? null : controller.failedConnectionStep;
    final activeStep = busy ? controller.connectionStep : null;

    final String title;
    final String message;
    final String label;
    final VoidCallback? onPressed;
    var manualActions = false;
    if (busy) {
      title = '正在连接相机';
      message = '请保持相机处于「发送到智能手机」模式。';
      label = '正在连接…';
      onPressed = null;
    } else if (connected) {
      title = '相机已连接';
      message = '手机与 $name 已连接，可以浏览并导入照片。';
      label = '断开连接';
      onPressed = controller.disconnect;
    } else if (lost) {
      title = '连接已断开';
      message = '请确认相机仍处于发送模式，然后重新连接。';
      label = '重新连接';
      onPressed = () => _startConnect(controller);
    } else if (manual && hasCamera) {
      // iOS cannot switch networks by itself: the user joins the camera
      // network in Settings. The main action takes them there with the
      // password on the clipboard; coming back connects on its own.
      manualActions = true;
      title = controller.manualJoinMissed ? '还没有找到相机' : '在设置中加入相机 Wi-Fi';
      message =
          controller.pairingMessage ??
          'iOS 不能在 App 里切换网络。按下面的步骤在「设置」里加入相机 Wi-Fi，回到这里会自动连接。';
      if (controller.wifiSettingsLinkSupported) {
        label = '前往设置加入 Wi-Fi';
        onPressed = () => _goJoinInSettings(context, controller);
      } else {
        // iOS has no public link to the Wi-Fi list, and the official
        // Settings URL lands on the app's own page under「App」. This opens
        // the Settings home instead (one tap from「无线局域网」), with the
        // password already on the clipboard.
        label = '前往设置';
        onPressed = () => _goToSettingsHome(context, controller);
      }
    } else if (hasCamera && failedStep != null) {
      // §4.2: the headline names the failing stage, the body says what to do
      // next, and the primary action becomes a plain retry.
      title = _failureTitle[failedStep]!;
      message =
          controller.pairingError ??
          controller.connectionError ??
          _failureHint[failedStep]!;
      label = '重试';
      onPressed = () => _startConnect(controller);
    } else if (hasCamera) {
      title = '连接相机';
      message = '连接相机 Wi-Fi 后即可浏览照片。';
      label = '连接 $name';
      onPressed = () => _startConnect(controller);
    } else {
      title = '添加相机';
      message = '添加相机后即可浏览照片。';
      label = '添加相机';
      onPressed = () => _openPairing(context, controller);
    }

    final afState = busy
        ? AfState.hunt
        : connected
        ? AfState.lock
        : (lost ||
              failedStep != null ||
              (manualActions && controller.manualJoinMissed))
        ? AfState.fail
        : AfState.idle;

    final showSteps = hasCamera && (busy || failedStep != null);

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
      decoration: BoxDecoration(
        color: AppColors.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        children: [
          AfBrackets(
            key: const ValueKey('connect-af'),
            state: afState,
            child: GlyphIcon(
              AppGlyph.camera,
              size: 34,
              color: connected ? AppColors.live : AppColors.ink2,
            ),
          ),
          const SizedBox(height: 14),
          FadeSwap(
            swapKey: '$title|$message',
            alignment: Alignment.topCenter,
            child: Column(
              children: [
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 290),
                  child: Text(
                    message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.55,
                      color: AppColors.ink3,
                    ),
                  ),
                ),
              ],
            ),
          ),
          AnimatedSize(
            duration: Motion.of(context, Motion.base),
            curve: Motion.settle,
            alignment: Alignment.topCenter,
            child: showSteps
                ? Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Column(
                      key: const ValueKey('connect-steps'),
                      children: [
                        for (final step in ConnectionStep.values)
                          _ConnectStepRow(
                            key: ValueKey('connect-step-${step.name}'),
                            index: step.index + 1,
                            label: _stepLabels[step]!,
                            status: _statusFor(step, activeStep, failedStep),
                            detail: step == activeStep
                                ? (step == ConnectionStep.wifi &&
                                          !controller.wifiJoinSupported
                                      ? '正在确认手机已加入相机 Wi-Fi…'
                                      : _stepDetail[step])
                                : step == failedStep
                                ? (controller.pairingError ??
                                      controller.connectionError)
                                : null,
                            last: step == ConnectionStep.values.last,
                          ),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          AnimatedSize(
            duration: Motion.of(context, Motion.base),
            curve: Motion.settle,
            alignment: Alignment.topCenter,
            child: manualActions && controller.activeCamera != null
                ? Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: _JoinCredentials(
                      key: const ValueKey('connect-join-credentials'),
                      controller: controller,
                      ssid: controller.activeCamera!.ssid,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: PrimaryButton(
              key: const ValueKey('connect-primary'),
              label: label,
              busy: busy,
              // The album read is still part of the connection, so the button
              // keeps the busy, primary look until the wait is actually over
              // instead of flipping to the "已连接" secondary style mid-flow.
              variant: connected && !busy
                  ? ButtonVariant.secondary
                  : ButtonVariant.primary,
              onPressed: onPressed,
            ),
          ),
          // While a connection runs, cancel is a ghost action (§4.2 step 3);
          // after a Wi-Fi failure the system settings are one tap away.
          AnimatedSize(
            duration: Motion.of(context, Motion.base),
            curve: Motion.settle,
            child: busy && !albumReading
                ? Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: AppTextButton(
                      key: const ValueKey('connect-cancel'),
                      label: '取消',
                      flat: true,
                      height: 44,
                      color: AppColors.ink2,
                      fontWeight: FontWeight.w400,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      onPressed: controller.cancelConnection,
                    ),
                  )
                : failedStep != null &&
                      !connected &&
                      !manualActions &&
                      controller.wifiSettingsLinkSupported
                ? Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: AppTextButton(
                      key: const ValueKey('connect-failure-wifi-settings'),
                      label: '打开 Wi-Fi 设置',
                      flat: true,
                      height: 44,
                      color: AppColors.ink,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      onPressed: controller.openWifiSettings,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          if (manualActions) ...[
            const SizedBox(height: 4),
            // Already on the camera network (or back without the app
            // noticing): connect now.
            AppTextButton(
              key: const ValueKey('connect-manual-confirm'),
              label: '已加入，立即连接',
              flat: true,
              color: AppColors.ink,
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              onPressed: () => _startManualConnect(controller),
            ),
          ],
          const SizedBox(height: 4),
          Semantics(
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _showConnectionHelp(context),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                child: Text(
                  '连接遇到问题？查看帮助',
                  style: TextStyle(fontSize: 13, color: AppColors.ink3),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static _StepStatus _statusFor(
    ConnectionStep step,
    ConnectionStep? active,
    ConnectionStep? failed,
  ) {
    final current = active ?? failed;
    if (current == null) return _StepStatus.pending;
    if (step.index < current.index) return _StepStatus.done;
    if (step.index > current.index) return _StepStatus.pending;
    return active != null ? _StepStatus.active : _StepStatus.failed;
  }
}

enum _StepStatus { pending, active, done, failed }

/// One row of the staged connection (§4.2): a numbered ink4 ring while
/// waiting, a pulsing dot while running, a popped live tick when done, a
/// danger cross on failure. A connector line under the mark draws down to
/// the next step as this one completes; the running or failed step shows a
/// detail line beneath its label.
class _ConnectStepRow extends StatelessWidget {
  const _ConnectStepRow({
    super.key,
    required this.index,
    required this.label,
    required this.status,
    this.detail,
    this.last = false,
  });

  final int index;
  final String label;
  final _StepStatus status;
  final String? detail;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final Widget mark = switch (status) {
      _StepStatus.pending => Container(
        width: 18,
        height: 18,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.raised2,
        ),
        child: Center(
          child: Text(
            '$index',
            style: const TextStyle(
              fontSize: 10,
              height: 1,
              fontWeight: FontWeight.w600,
              color: AppColors.ink3,
              fontFeatures: AppText.tabular,
            ),
          ),
        ),
      ),
      _StepStatus.active => const PulseDot(tone: DotTone.busy),
      _StepStatus.done => const GlyphIcon(
        AppGlyph.check,
        size: 16,
        color: AppColors.live,
      ),
      _StepStatus.failed => const GlyphIcon(
        AppGlyph.close,
        size: 16,
        color: AppColors.danger,
      ),
    };
    final color = switch (status) {
      _StepStatus.pending => AppColors.ink3,
      _StepStatus.active => AppColors.ink,
      _StepStatus.done => AppColors.ink2,
      _StepStatus.failed => AppColors.danger,
    };
    final detailText = detail;
    return Semantics(
      label:
          '$label：${switch (status) {
            _StepStatus.pending => '等待',
            _StepStatus.active => '进行中',
            _StepStatus.done => '完成',
            _StepStatus.failed => '失败',
          }}${detailText == null ? '' : '，$detailText'}',
      liveRegion: status == _StepStatus.failed,
      excludeSemantics: true,
      // The mark and its connector are positioned against the content's
      // own height, so the row needs no intrinsic sizing (which the detail
      // line's AnimatedSize cannot answer).
      child: Stack(
        children: [
          Padding(
            padding: EdgeInsets.only(left: 30, bottom: last ? 0 : 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 24,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: AnimatedDefaultTextStyle(
                      duration: Motion.of(context, Motion.fast),
                      curve: Motion.swap,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        fontWeight: status == _StepStatus.active
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: color,
                      ),
                      child: Text(label),
                    ),
                  ),
                ),
                AnimatedSize(
                  duration: Motion.of(context, Motion.base),
                  curve: Motion.settle,
                  alignment: Alignment.topLeft,
                  child: detailText == null
                      ? const SizedBox(width: double.infinity)
                      : FadeSwap(
                          swapKey: detailText,
                          alignment: Alignment.topLeft,
                          child: Text(
                            detailText,
                            key: ValueKey('connect-step-detail-$index'),
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.45,
                              color: status == _StepStatus.failed
                                  ? AppColors.danger
                                  : AppColors.ink3,
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            width: 20,
            height: 24,
            child: Center(
              child: AnimatedSwitcher(
                duration: Motion.of(context, Motion.confirm),
                switchInCurve: Motion.pop,
                switchOutCurve: Motion.exit,
                transitionBuilder: (child, animation) => ScaleTransition(
                  scale: Tween(begin: 0.4, end: 1.0).animate(animation),
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: KeyedSubtree(key: ValueKey(status), child: mark),
              ),
            ),
          ),
          if (!last)
            Positioned(
              left: 0,
              top: 24,
              bottom: 0,
              width: 20,
              child: _StepConnector(drawn: status == _StepStatus.done),
            ),
        ],
      ),
    );
  }
}

/// The connector between two steps: a hairline track with a live fill that
/// draws downward over [Motion.move] once the step above completes.
class _StepConnector extends StatelessWidget {
  const _StepConnector({required this.drawn});

  final bool drawn;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Center(
        child: SizedBox(
          width: 1.5,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: AppColors.line2),
              TweenAnimationBuilder<double>(
                tween: Tween(end: drawn ? 1 : 0),
                duration: Motion.of(context, Motion.move),
                curve: Motion.settle,
                builder: (context, t, _) => Align(
                  alignment: Alignment.topCenter,
                  heightFactor: 1,
                  child: FractionallySizedBox(
                    heightFactor: t,
                    child: const ColoredBox(color: AppColors.live),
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

Future<void> _showConnectionHelp(BuildContext context) {
  return showAppSheet<void>(
    context,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('连接帮助', style: AppText.sheetTitle),
        const SizedBox(height: 6),
        const Text(
          '按下面三步检查相机与手机的连接。',
          style: TextStyle(fontSize: 12, height: 1.5, color: AppColors.ink2),
        ),
        const SizedBox(height: 14),
        const _PairingStep(index: 1, text: '在相机菜单中开启 Wi-Fi / 智能手机连接功能。'),
        const SizedBox(height: 8),
        const _PairingStep(
          index: 2,
          text: '在手机的 Wi-Fi 设置里选择相机的 DIRECT-XXXX 网络。',
        ),
        const SizedBox(height: 8),
        const _PairingStep(
          index: 3,
          text: '回到 App 会自动查找相机；仍找不到就确认已允许「本地网络」权限，或重启相机。',
        ),
        const SizedBox(height: 16),
        PrimaryButton(
          label: '我知道了',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}

class _PairingGuide extends StatelessWidget {
  const _PairingGuide({required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    final pairing = controller.pairingPhase;
    final busy = pairing.isBusy;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 12, 4, 12),
          child: Text('先把相机加进来', style: AppText.sheetTitle),
        ),
        Container(
          key: const ValueKey('pairing-guide'),
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          decoration: BoxDecoration(
            color: AppColors.raised,
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PairingStep(
                index: 1,
                text: '在相机菜单打开「发送到智能手机」，屏幕会显示 Wi-Fi 信息。',
              ),
              Divider(height: 1, thickness: 1, color: AppColors.line),
              _PairingStep(index: 2, text: '记下 DIRECT-XXXX 网络名称和 8 位密码。'),
              Divider(height: 1, thickness: 1, color: AppColors.line),
              _PairingStep(
                index: 3,
                text: '在下一步手动输入名称和密码。',
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        AnimatedSwitcher(
          duration: Motion.of(context, Motion.base),
          switchInCurve: Motion.settle,
          switchOutCurve: Motion.exit,
          child: busy
              ? _PairingProgress(
                  key: const ValueKey('pairing-busy'),
                  message: controller.pairingMessage ?? '正在配对相机…',
                  onCancel: controller.cancelPairing,
                )
              : PrimaryButton(
                  key: const ValueKey('pairing-manual'),
                  label: '手动输入 Wi-Fi 信息',
                  onPressed: () => _openPairing(context, controller),
                ),
        ),
        AnimatedSize(
          duration: Motion.of(context, Motion.base),
          curve: Motion.settle,
          alignment: Alignment.topCenter,
          child:
              controller.pairingError != null && pairing == PairingPhase.error
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 1),
                        child: GlyphIcon(
                          AppGlyph.alert,
                          size: 16,
                          color: AppColors.danger,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          controller.pairingError!,
                          key: const ValueKey('pairing-error'),
                          style: const TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: AppColors.danger,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// Pairing in flight (joining Wi-Fi, reaching the camera): spinner, live
/// message and cancel. NFC scanning has its own sheet.
class _PairingProgress extends StatelessWidget {
  const _PairingProgress({
    super.key,
    required this.message,
    required this.onCancel,
  });

  final String message;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => _row(context);

  Widget _row(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(
        color: AppColors.raised,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: SwapText(
                message,
                textKey: const ValueKey('pairing-progress-message'),
                maxLines: 2,
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: AppColors.ink2,
                ),
              ),
            ),
          ),
          AppTextButton(
            key: const ValueKey('pairing-cancel'),
            label: '取消',
            flat: true,
            color: AppColors.ink2,
            fontSize: 14,
            height: 44,
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

class _PairingStep extends StatelessWidget {
  const _PairingStep({required this.index, required this.text});

  final int index;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.ink.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Text(
              '$index',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1,
                color: AppColors.ink,
                fontFeatures: AppText.tabular,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                text,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: AppColors.ink2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _openPairing(
  BuildContext context,
  CameraController controller, {
  PairedCamera? existing,
}) async {
  final credentials = await showCameraPairingSheet(
    context,
    controller,
    existing: existing,
  );
  if (credentials == null || !context.mounted) return;
  final error = await controller.addCamera(credentials, replacing: existing);
  if (!context.mounted) return;
  if (error != null) {
    await showAppDialog(
      context,
      title: existing == null ? '添加相机失败' : '更新相机失败',
      message: error,
      icon: AppGlyph.wifiOff,
      tone: AppColors.danger,
    );
  } else {
    showAppSnack(
      context,
      existing == null ? _savedToast(controller) : '已更新相机信息',
      type: AppSnackType.success,
    );
  }
}

Future<void> _forgetCamera(
  BuildContext context,
  CameraController controller,
  PairedCamera camera,
) async {
  final confirmed = await showAppConfirmDialog(
    context,
    title: '忘记这台相机？',
    message: '将删除「${camera.displayName}」和保存的 Wi-Fi 密码，下次使用需要重新添加。',
    confirmLabel: '忘记',
    destructive: true,
    icon: AppGlyph.unlink,
  );
  if (!confirmed || !context.mounted) return;
  await controller.forgetCamera(camera);
  if (!context.mounted) return;
  showAppSnack(context, '已忘记 ${camera.displayName}');
}

class _RecentEmpty extends StatelessWidget {
  const _RecentEmpty({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.raised,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppColors.ink3,
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 4),
            AppTextButton(
              key: const ValueKey('recent-retry'),
              label: '重新读取',
              onPressed: onRetry,
            ),
          ],
        ],
      ),
    );
  }
}

/// §4.2 step 4: "已保存 ILCE-6000，点「连接相机」即可连接".
String _savedToast(CameraController controller) {
  final name = controller.activeCamera?.displayName;
  return name == null || name.isEmpty
      ? '已保存相机，点「连接相机」即可连接'
      : '已保存 $name，点「连接相机」即可连接';
}

/// §4.4: starting a connection is a medium impact.
void _startConnect(CameraController controller) {
  HapticFeedback.mediumImpact();
  controller.connectCamera();
}

/// "前往设置加入 Wi-Fi" (iOS join guide): puts the saved password on the
/// clipboard so it can be pasted into the Wi-Fi prompt, says so, and opens
/// Settings. Coming back to the app looks for the camera on its own.
Future<void> _goJoinInSettings(
  BuildContext context,
  CameraController controller,
) async {
  HapticFeedback.mediumImpact();
  final password = await controller.activeCameraPassword();
  if (password != null) {
    await Clipboard.setData(ClipboardData(text: password));
    if (!context.mounted) return;
    showAppSnack(context, '已复制密码，在 Wi-Fi 设置里粘贴即可');
  }
  await controller.openWifiSettings();
}

/// "前往设置" (iOS join guide): copies the saved password, then opens the
/// Settings app at its main screen, never the app's own page. If iOS refuses,
/// the toast says to open Settings from the Home Screen. Coming back to the
/// app looks for the camera on its own.
Future<void> _goToSettingsHome(
  BuildContext context,
  CameraController controller,
) async {
  HapticFeedback.mediumImpact();
  final password = await controller.activeCameraPassword();
  if (password != null) {
    await Clipboard.setData(ClipboardData(text: password));
  }
  final opened = await controller.openSettingsHome();
  if (!context.mounted) return;
  if (opened) {
    if (password != null) {
      showAppSnack(
        context,
        '已复制密码。在「无线局域网」里选择相机网络后粘贴',
        type: AppSnackType.success,
        duration: const Duration(seconds: 4),
      );
    }
  } else {
    showAppSnack(
      context,
      password != null
          ? '已复制密码，但没能打开「设置」。请从主屏幕打开「设置」›「无线局域网」'
          : '没能打开「设置」。请从主屏幕打开「设置」›「无线局域网」',
      duration: const Duration(seconds: 5),
    );
  }
}

/// "已加入，立即连接": the same short look the return from Settings does, so a
/// miss answers in seconds instead of running the full retry loop.
void _startManualConnect(CameraController controller) {
  HapticFeedback.mediumImpact();
  unawaited(controller.checkManualJoin());
}

/// The camera's network and password in the iOS join guide, each with a copy
/// action, and where to put them: what the user needs in Settings without
/// leaving to look at the camera screen again. The password is masked until
/// revealed.
class _JoinCredentials extends StatefulWidget {
  const _JoinCredentials({
    super.key,
    required this.controller,
    required this.ssid,
  });

  final CameraController controller;
  final String ssid;

  @override
  State<_JoinCredentials> createState() => _JoinCredentialsState();
}

class _JoinCredentialsState extends State<_JoinCredentials> {
  String? _password;
  bool _loaded = false;
  bool _reveal = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_JoinCredentials oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ssid != widget.ssid) {
      _loaded = false;
      _reveal = false;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final password = await widget.controller.activeCameraPassword();
    if (!mounted) return;
    setState(() {
      _password = password;
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final password = _password;
    const label = TextStyle(fontSize: 12, height: 1.3, color: AppColors.ink3);
    const value = TextStyle(
      fontSize: 15,
      height: 1.3,
      fontWeight: FontWeight.w600,
      color: AppColors.ink,
    );
    Widget row({
      required String title,
      required Widget content,
      List<Widget> actions = const [],
    }) => Padding(
      padding: const EdgeInsets.only(left: 14, right: 4),
      child: SizedBox(
        height: 56,
        child: Row(
          children: [
            SizedBox(width: 44, child: Text(title, style: label)),
            Expanded(child: content),
            ...actions,
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppColors.raised2,
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Column(
            children: [
              row(
                title: '网络',
                content: Text(
                  widget.ssid,
                  key: const ValueKey('connect-join-ssid'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: value,
                ),
                actions: [
                  _CopySsidButton(
                    ssid: widget.ssid,
                    buttonKey: const ValueKey('connect-copy-ssid'),
                  ),
                ],
              ),
              const Divider(
                height: 1,
                thickness: 1,
                indent: 14,
                color: AppColors.line,
              ),
              row(
                title: '密码',
                content: !_loaded
                    ? const SizedBox.shrink()
                    : password == null
                    ? const Text(
                        '未保存，请看相机屏幕',
                        key: ValueKey('connect-join-password'),
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          color: AppColors.ink3,
                        ),
                      )
                    : Text(
                        _reveal ? password : '•' * password.length,
                        key: const ValueKey('connect-join-password'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: value.copyWith(
                          fontFeatures: AppText.tabular,
                          letterSpacing: _reveal ? 0.5 : 2,
                        ),
                      ),
                actions: password == null
                    ? const []
                    : [
                        Semantics(
                          button: true,
                          label: _reveal ? '隐藏密码' : '显示密码',
                          excludeSemantics: true,
                          child: Pressable(
                            key: const ValueKey('connect-reveal-password'),
                            onTap: () => setState(() => _reveal = !_reveal),
                            scale: 0.9,
                            child: SizedBox.square(
                              dimension: 44,
                              child: Center(
                                child: GlyphIcon(
                                  _reveal ? AppGlyph.eyeOff : AppGlyph.eye,
                                  size: 18,
                                  color: AppColors.ink3,
                                ),
                              ),
                            ),
                          ),
                        ),
                        _CopySsidButton(
                          ssid: password,
                          what: '密码',
                          buttonKey: const ValueKey('connect-copy-password'),
                        ),
                      ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Where the values go. Apps cannot open the Wi-Fi list on iOS, so
        // the route there is spelled out instead of promised by a button.
        _JoinRoute(
          ssid: widget.ssid,
          directLink: widget.controller.wifiSettingsLinkSupported,
        ),
      ],
    );
  }
}

/// How to reach the camera network: numbered, in the order it is done.
class _JoinRoute extends StatelessWidget {
  const _JoinRoute({required this.ssid, required this.directLink});

  final String ssid;

  /// The platform's button already opens the Wi-Fi list (Android).
  final bool directLink;

  @override
  Widget build(BuildContext context) {
    final steps = directLink
        ? ['在打开的 Wi-Fi 列表里选择 $ssid，粘贴密码', '回到 Darkroom，会自动连接相机']
        : [
            '点「前往设置」，进入「无线局域网」，选择 $ssid',
            '粘贴密码并加入（也可在控制中心长按 Wi-Fi 选择网络）',
            '回到 Darkroom，会自动连接相机',
          ];
    return Column(
      key: const ValueKey('connect-join-path'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 20,
                  child: Text(
                    '${i + 1}',
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink3,
                      fontFeatures: AppText.tabular,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    steps[i],
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: AppColors.ink2,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
