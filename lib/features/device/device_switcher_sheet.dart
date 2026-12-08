import 'package:flutter/material.dart';

import '../../app/app_glyphs.dart';
import '../../app/app_icons.dart';
import '../../app/app_theme.dart';
import '../../core/pairing/pairing_models.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';
import '../pair/pair_sheet.dart';

enum _DeviceSwitcherAction { add, connect, repair, forget }

class _DeviceSwitcherResult {
  const _DeviceSwitcherResult(this.action, [this.camera]);

  final _DeviceSwitcherAction action;
  final PairedCamera? camera;
}

Future<void> _addCameraManual(
  BuildContext context,
  CameraController controller,
) async {
  final credentials = await showCameraPairingSheet(
    context,
    controller,
  );
  if (credentials == null || !context.mounted) return;
  final error = await controller.addCamera(credentials);
  if (!context.mounted) return;
  if (error != null) {
    await showAppDialog(
      context,
      title: '添加相机失败',
      message: error,
      icon: AppGlyph.wifiOff,
      tone: AppColors.danger,
    );
  } else {
    showAppSnack(context, '已保存相机，点「连接相机」连接相机 Wi-Fi');
  }
}

/// Shows the saved-camera list and performs add / repair / forget / connect.
///
/// Selecting a row only changes the active device; the explicit "连接相机"
/// button joins that device's saved Wi-Fi and then connects to its DLNA
/// endpoint.
Future<void> showDeviceSwitcher(
  BuildContext context,
  CameraController controller,
) async {
  while (true) {
    if (!context.mounted) return;
    final result = await showAppSheet<_DeviceSwitcherResult>(
      context,
      child: _DeviceSwitcherSheet(controller: controller),
    );
    if (result == null || !context.mounted) return;

    switch (result.action) {
      case _DeviceSwitcherAction.add:
        await _addCameraManual(
          context,
          controller,
        );
        break;

      case _DeviceSwitcherAction.repair:
        final camera = result.camera;
        if (camera == null) continue;
        final credentials = await showCameraPairingSheet(
          context,
          controller,
          existing: camera,
        );
        if (credentials == null) continue;
        if (!context.mounted) return;
        final error = await controller.addCamera(
          credentials,
          replacing: camera,
        );
        if (!context.mounted) return;
        if (error != null) {
          await showAppDialog(
            context,
            title: '更新相机失败',
            message: error,
            icon: AppGlyph.wifiOff,
            tone: AppColors.danger,
          );
        } else {
          showAppSnack(context, '已更新相机信息');
        }
        break;

      case _DeviceSwitcherAction.forget:
        final camera = result.camera;
        if (camera == null) continue;
        final confirmed = await showAppConfirmDialog(
          context,
          title: '忘记这台相机？',
          message: '将删除「${camera.displayName}」和保存的 Wi-Fi 密码，下次使用需要重新添加。',
          confirmLabel: '忘记',
          destructive: true,
          icon: AppGlyph.unlink,
        );
        if (!confirmed) continue;
        if (!context.mounted) return;
        await controller.forgetCamera(camera);
        if (!context.mounted) return;
        showAppSnack(context, '已忘记 ${camera.displayName}');
        break;

      case _DeviceSwitcherAction.connect:
        await controller.connectCamera();
        if (!context.mounted) return;
        if (controller.pairingPhase == PairingPhase.error &&
            controller.pairingError != null) {
          await showAppDialog(
            context,
            title: '连接未完成',
            message: controller.pairingError!,
            icon: AppGlyph.wifiOff,
            tone: AppColors.danger,
          );
        } else if (controller.pairingPhase == PairingPhase.manual) {
          // The connect card now shows the join guide (network, password,
          // the trip to Settings); point there instead of repeating it.
          showAppSnack(context, '在连接页按提示到设置里加入相机 Wi-Fi');
        }
        return;
    }
  }
}

class _DeviceSwitcherSheet extends StatelessWidget {
  const _DeviceSwitcherSheet({required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final cameras = controller.cameras;
        final active = controller.activeCamera;
        final busy = controller.isPairing || controller.isConnecting;
        final connected = controller.isConnected;

        return Column(
          key: const ValueKey('device-switcher'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Avatar centred on the rows' avatar column, text on their label
            // column (rows: 12 inset + 40 avatar + 11 gap).
            Padding(
              padding: const EdgeInsets.only(left: 11),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: const BoxDecoration(
                      color: AppColors.raised2,
                      shape: BoxShape.circle,
                    ),
                    child: const Center(
                      child: CameraGlyph(
                        size: 22,
                        color: AppColors.paper,
                        variant: CameraGlyphVariant.compact,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('我的设备', style: AppText.sheetTitle),
                        const SizedBox(height: 3),
                        Text(
                          cameras.isEmpty
                              ? '添加相机后会记住它的 Wi-Fi 和密码'
                              : '已添加 ${cameras.length} 台相机 · 点按切换当前设备',
                          style: AppText.secondaryOnGlass.copyWith(height: 1.4),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (cameras.isEmpty)
              const _EmptyDevices()
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.52,
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: cameras.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final camera = cameras[index];
                    return _DeviceRow(
                      camera: camera,
                      active: active?.ssid == camera.ssid,
                      connected: connected && active?.ssid == camera.ssid,
                      passwordKnown: controller.isPasswordKnownFor(camera),
                      passwordSaved: controller.hasSavedPasswordFor(camera),
                      busy: busy,
                      onSelect: () => controller.selectCamera(camera),
                      onRepair: () => Navigator.of(context).pop(
                        _DeviceSwitcherResult(
                          _DeviceSwitcherAction.repair,
                          camera,
                        ),
                      ),
                      onForget: () => Navigator.of(context).pop(
                        _DeviceSwitcherResult(
                          _DeviceSwitcherAction.forget,
                          camera,
                        ),
                      ),
                    );
                  },
                ),
              ),
            const SizedBox(height: 16),
            if (cameras.isEmpty)
              PrimaryButton(
                key: const ValueKey('device-switcher-add'),
                label: '添加相机',
                onPressed: busy
                    ? null
                    : () => Navigator.of(context).pop(
                        const _DeviceSwitcherResult(_DeviceSwitcherAction.add),
                      ),
              )
            else ...[
              PrimaryButton(
                key: const ValueKey('device-switcher-connect'),
                label: connected
                    ? '已连接 ${active?.displayName ?? '相机'}'
                    : '连接相机',
                busy: controller.isConnecting,
                onPressed: connected || busy
                    ? null
                    : () => Navigator.of(context).pop(
                        const _DeviceSwitcherResult(
                          _DeviceSwitcherAction.connect,
                        ),
                      ),
              ),
              const SizedBox(height: 8),
              AppTextButton(
                key: const ValueKey('device-switcher-add'),
                label: '添加相机',
                color: AppColors.paper,
                height: 42,
                fontSize: 13,
                onPressed: busy
                    ? null
                    : () => Navigator.of(context).pop(
                        const _DeviceSwitcherResult(_DeviceSwitcherAction.add),
                      ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlyphIcon(AppGlyph.plus, size: 18),
                    SizedBox(width: 6),
                    Text(
                      '添加相机',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.camera,
    required this.active,
    required this.connected,
    required this.passwordKnown,
    required this.passwordSaved,
    required this.busy,
    required this.onSelect,
    required this.onRepair,
    required this.onForget,
  });

  final PairedCamera camera;
  final bool active;
  final bool connected;
  final bool passwordKnown;
  final bool passwordSaved;
  final bool busy;
  final VoidCallback onSelect;
  final VoidCallback onRepair;
  final VoidCallback onForget;

  String get _passwordLabel {
    if (!passwordKnown) return '正在读取密码…';
    return passwordSaved ? '密码已保存' : '未保存密码';
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      key: ValueKey('device-switcher-row-${camera.ssid}'),
      color: active ? AppColors.raised2 : AppColors.raised,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy || active ? null : onSelect,
        splashColor: AppColors.paper.withValues(alpha: 0.05),
        highlightColor: AppColors.paper.withValues(alpha: 0.03),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14)),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: active ? AppColors.raised3 : AppColors.raised2,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: CameraGlyph(
                    size: 21,
                    color: active ? AppColors.paper : AppColors.ink2,
                    variant: CameraGlyphVariant.compact,
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      camera.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${camera.ssid} · $_passwordLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.3,
                        color: AppColors.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (active)
                StatusPill(
                  text: connected ? '已连接' : '当前',
                  tone: connected ? PillTone.online : PillTone.pending,
                ),
              PopupMenuButton<_DeviceSwitcherAction>(
                key: ValueKey('device-switcher-menu-${camera.ssid}'),
                enabled: !busy,
                tooltip: '管理 ${camera.displayName}',
                padding: EdgeInsets.zero,
                icon: const GlyphIcon(
                  AppGlyph.more,
                  size: 20,
                  color: AppColors.ink3,
                ),
                onSelected: (action) {
                  switch (action) {
                    case _DeviceSwitcherAction.repair:
                      onRepair();
                    case _DeviceSwitcherAction.forget:
                      onForget();
                    case _DeviceSwitcherAction.add:
                    case _DeviceSwitcherAction.connect:
                      break;
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: _DeviceSwitcherAction.repair,
                    child: Text('重新配对'),
                  ),
                  PopupMenuItem(
                    value: _DeviceSwitcherAction.forget,
                    child: Text('忘记此设备'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyDevices extends StatelessWidget {
  const _EmptyDevices();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 22, 16, 20),
      decoration: BoxDecoration(
        color: AppColors.raised,
        borderRadius: BorderRadius.circular(16),
      ),
      child: const Column(
        children: [
          GlyphIcon(AppGlyph.camera, size: 30, color: AppColors.ink3),
          SizedBox(height: 10),
          Text('还没有添加相机', style: AppText.sheetTitle),
          SizedBox(height: 5),
          Text(
            '添加时会保存相机的 Wi-Fi 名称和密码，之后点「连接相机」就会加入对应的 Wi-Fi。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.ink2),
          ),
        ],
      ),
    );
  }
}
