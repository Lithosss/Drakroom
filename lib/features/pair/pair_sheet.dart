import '../../app/app_glyphs.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_theme.dart';
import '../../core/camera/camera_brand.dart';
import '../../core/pairing/pairing_models.dart';
import '../../core/pairing/pairing_parser.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/motion_widgets.dart';

/// Manual entry for adding a camera or updating an existing one.
///
/// The sheet only collects values; saving happens in the controller so the page
/// can show validation and progress after the sheet is dismissed.
///
/// [existing] switches the sheet to re-pair mode. A new camera requires the
/// Wi-Fi password because the credentials are remembered for later connections.
///
Future<CameraCredentials?> showCameraPairingSheet(
  BuildContext context,
  CameraController controller, {
  PairedCamera? existing,
}) {
  return showAppSheet<CameraCredentials>(
    context,
    child: _CameraPairingSheet(
      controller: controller,
      existing: existing,
    ),
  );
}

class _CameraPairingSheet extends StatefulWidget {
  const _CameraPairingSheet({
    required this.controller,
    this.existing,
  });

  final CameraController controller;
  final PairedCamera? existing;

  @override
  State<_CameraPairingSheet> createState() => _CameraPairingSheetState();
}

class _CameraPairingSheetState extends State<_CameraPairingSheet> {
  late final TextEditingController _ssid = TextEditingController(
    // Never pre-fill from the current Wi-Fi: the phone may be on any network,
    // and only the user knows which camera this record belongs to.
    text: widget.existing?.ssid ?? '',
  );
  late final TextEditingController _password = TextEditingController();
  late final TextEditingController _address = TextEditingController();
  late String _adapterId;
  bool _obscure = true;

  /// Inline validation (§4.2 step 2, §3.8 input): each field owns its own
  /// message, which expands under it with a danger ring and a shake.
  String? _ssidError;
  String? _passwordError;
  String? _addressError;
  int _ssidShake = 0;
  int _passwordShake = 0;
  int _addressShake = 0;

  /// A name without the Sony `DIRECT-` prefix is unusual, not invalid: the
  /// first submit warns, a second one with the same name saves it.
  String? _acceptedOddSsid;

  bool get _existingHasPassword =>
      widget.existing != null &&
      widget.controller.hasSavedPasswordFor(widget.existing!);

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _adapterId = existing?.adapterId ?? CameraBrand.sony;
    if (_adapterId == CameraBrand.nikon) {
      _address.text =
          existing?.ddUrl.trim().isNotEmpty == true
          ? existing!.ddUrl.trim()
          : 'ptp://192.168.1.1:15740';
    }
    if (existing == null) return;
    unawaited(
      widget.controller.ensurePasswordKnownFor(existing).then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  @override
  void dispose() {
    _ssid.dispose();
    _password.dispose();
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    final ssid = PairingParser.normalizeSsid(_ssid.text);
    var ssidError = PairingParser.validateSsid(_ssid.text);
    if (_adapterId == CameraBrand.sony &&
        ssidError == null &&
        !ssid.toUpperCase().startsWith('DIRECT-') &&
        _acceptedOddSsid != ssid) {
      ssidError = 'Sony 相机的 Wi-Fi 名称通常以 DIRECT- 开头；确认无误请再点一次保存。';
      _acceptedOddSsid = ssid;
    }
    final password = PairingParser.normalizePassword(_password.text);
    String? passwordError;
    if (password.isEmpty && !_existingHasPassword) {
      passwordError = '请输入相机 Wi-Fi 密码';
    }
    String? addressError;
    if (_adapterId == CameraBrand.nikon) {
      addressError = CameraController.validateDdUrl(_address.text);
      if (addressError != null && _address.text.trim().isEmpty) {
        addressError = '请输入尼康相机的 PTP/IP 地址（如 ptp://192.168.1.1:15740）';
      }
    }
    if (ssidError != null || passwordError != null || addressError != null) {
      HapticFeedback.heavyImpact();
      setState(() {
        _ssidError = ssidError;
        _passwordError = passwordError;
        _addressError = addressError;
        if (ssidError != null) _ssidShake++;
        if (passwordError != null) _passwordShake++;
        if (addressError != null) _addressShake++;
      });
      return;
    }
    Navigator.of(context).pop(
      CameraCredentials(
        ssid: PairingParser.normalizeSsid(_ssid.text),
        password: password,
        modelName: widget.existing?.modelName,
        ddUrl: _adapterId == CameraBrand.nikon
            ? _address.text.trim()
            : widget.existing?.ddUrl,
        adapterId: _adapterId,
        source: PairingSource.manual,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final existing = widget.existing;
    final supportsJoin = controller.wifiJoinSupported;
    final hint = PairingParser.passwordHint(_password.text);
    final title = existing == null ? '添加相机' : '重新配对相机';
    final submitLabel = existing == null ? '保存相机' : '保存修改';

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
        Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                color: AppColors.raised2,
                shape: BoxShape.circle,
              ),
              child: const GlyphIcon(
                AppGlyph.wifi,
                size: 21,
                color: AppColors.paper,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AppText.sheetTitle),
                  const SizedBox(height: 3),
                  Text(
                    existing == null
                        ? _adapterId == CameraBrand.nikon
                              ? 'Nikon 走 PTP/IP：填 Wi-Fi 与相机地址，JPEG/NEF 都能拉取'
                              : '输入相机屏幕上的 Wi-Fi 名称和密码，之后可一键连接'
                        : '修改这台相机的品牌、Wi-Fi 或相机地址',
                    style: const TextStyle(
                      fontSize: 11,
                      height: 1.4,
                      color: AppColors.ink2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        const _FieldLabel(text: '相机品牌'),
        const SizedBox(height: 6),
        AppSegmented<String>(
          values: const [CameraBrand.sony, CameraBrand.nikon],
          selected: _adapterId,
          labelOf: (id) => id == CameraBrand.nikon ? 'Nikon' : 'Sony',
          keyOf: (id) => ValueKey(
            id == CameraBrand.nikon
                ? 'pairing-brand-nikon'
                : 'pairing-brand-sony',
          ),
          onChanged: (id) {
            setState(() {
              _adapterId = id;
              _addressError = null;
              _ssidError = null;
              if (id == CameraBrand.nikon && _address.text.trim().isEmpty) {
                _address.text = 'ptp://192.168.1.1:15740';
              }
            });
          },
        ),
        const SizedBox(height: 12),
        const _FieldLabel(text: '相机 Wi-Fi 名称'),
        const SizedBox(height: 6),
        Shake(
          trigger: _ssidShake,
          child: TextField(
            key: const ValueKey('pairing-ssid-field'),
            controller: _ssid,
            textInputAction: TextInputAction.next,
            style: const TextStyle(fontSize: 15, color: AppColors.ink),
            decoration: InputDecoration(
              hintText: _adapterId == CameraBrand.nikon
                  ? 'NIKON-XXXX（相机屏幕上显示的 Wi-Fi 名称）'
                  : 'DIRECT-XXXX:ILCE-6000',
              // Tint the field; the real error message expands below.
              errorText: _ssidError == null ? null : '',
              errorStyle: const TextStyle(fontSize: 0, height: 0),
            ),
            onChanged: (_) {
              if (_ssidError != null) setState(() => _ssidError = null);
            },
          ),
        ),
        AppFieldError(
          key: const ValueKey('pairing-ssid-error'),
          message: _ssidError,
        ),
        if (_adapterId == CameraBrand.nikon) ...[
          const SizedBox(height: 12),
          const _FieldLabel(text: '相机 PTP/IP 地址'),
          const SizedBox(height: 6),
          Shake(
            trigger: _addressShake,
            child: TextField(
              key: const ValueKey('pairing-ptp-address-field'),
              controller: _address,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              style: const TextStyle(fontSize: 15, color: AppColors.ink),
              decoration: InputDecoration(
                hintText: 'ptp://192.168.1.1:15740',
                errorText: _addressError == null ? null : '',
                errorStyle: const TextStyle(fontSize: 0, height: 0),
              ),
              onChanged: (_) {
                if (_addressError != null) {
                  setState(() => _addressError = null);
                }
              },
            ),
          ),
          AppFieldError(
            key: const ValueKey('pairing-ptp-address-error'),
            message: _addressError,
          ),
          const SizedBox(height: 6),
          const Text(
            '相机菜单开启「连接至计算机 / 无线遥控」，默认端口 15740。'
            '若相机要求配对，请先用尼康 Wireless Transmitter Utility 完成一次。',
            style: TextStyle(
              fontSize: 11,
              height: 1.45,
              color: AppColors.ink3,
            ),
          ),
        ],
        const SizedBox(height: 12),
        const _FieldLabel(text: 'Wi-Fi 密码'),
        const SizedBox(height: 6),
        Shake(
          trigger: _passwordShake,
          child: TextField(
            key: const ValueKey('pairing-password-field'),
            controller: _password,
            obscureText: _obscure,
            textInputAction: TextInputAction.done,
            style: const TextStyle(fontSize: 15, color: AppColors.ink),
            decoration: InputDecoration(
              errorText: _passwordError == null ? null : '',
              errorStyle: const TextStyle(fontSize: 0, height: 0),
              hintText: _existingHasPassword ? '留空则使用已保存的密码' : '相机屏幕上的 8 位密码',
              suffixIcon: IconButton(
                tooltip: _obscure ? '显示密码' : '隐藏密码',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: GlyphIcon(
                  _obscure ? AppGlyph.eyeOff : AppGlyph.eye,
                  size: 19,
                  color: AppColors.ink3,
                ),
              ),
            ),
            onChanged: (_) => setState(() => _passwordError = null),
            onSubmitted: (_) => _submit(),
          ),
        ),
        AppFieldError(
          key: const ValueKey('pairing-password-error'),
          message: _passwordError,
        ),
        if (hint != null && _passwordError == null) ...[
          const SizedBox(height: 6),
          Text(
            hint,
            style: const TextStyle(
              fontSize: 11,
              height: 1.45,
              color: AppColors.warn,
            ),
          ),
        ],
        const SizedBox(height: 10),
        Text(
          supportsJoin
              ? '保存后回到连接页，点「连接相机」会自动加入这台相机的 Wi-Fi。'
              : '保存后在连接页点「连接」，按提示到设置里加入相机 Wi-Fi，回来会自动连接。',
          style: const TextStyle(
            fontSize: 11,
            height: 1.5,
            color: AppColors.ink2,
          ),
        ),
        if (existing != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              GlyphIcon(
                _existingHasPassword ? AppGlyph.okCircle : AppGlyph.info,
                size: 15,
                color: _existingHasPassword ? AppColors.live : AppColors.ink3,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  _existingHasPassword
                      ? '这台相机的 Wi-Fi 密码已保存在本机'
                      : '这台相机还没有保存 Wi-Fi 密码',
                  style: const TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: AppColors.ink2,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 14),
        Row(
          children: [
            AppTextButton(
              label: '取消',
              color: AppColors.ink2,
              fontSize: 14,
              fontWeight: FontWeight.w400,
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              onPressed: () => Navigator.of(context).pop(),
            ),
            const Spacer(),
            SizedBox(
              width: 156,
              child: PrimaryButton(
                key: const ValueKey('pairing-submit'),
                label: submitLabel,
                onPressed: _submit,
              ),
            ),
          ],
        ),
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        height: 1.3,
        color: AppColors.ink2,
      ),
    );
  }
}
