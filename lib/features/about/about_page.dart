import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_glyphs.dart';
import '../../app/app_surface.dart';
import '../../app/app_theme.dart';
import '../../core/app_build_info.dart';
import '../../core/app_config.dart';
import '../../state/album_photo.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';

const _icon = 'assets/brand/relay-icon.png';
const _defocus = 'assets/brand/relay-defocus.png';
const _titleStyle = TextStyle(
  fontFamily: kPosterSerifFamily,
  fontFamilyFallback: kPosterSerifFallback,
  fontWeight: FontWeight.w400,
  fontSize: 92,
  height: 1.17,
  letterSpacing: -4,
  color: AppColors.paper,
);

class AboutPage extends StatefulWidget {
  const AboutPage({super.key, required this.controller});

  final CameraController controller;

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  final _buildInfo = AppBuildInfo.read();

  String get _platform => kIsWeb
      ? 'Web'
      : switch (defaultTargetPlatform) {
          TargetPlatform.iOS => 'iOS',
          TargetPlatform.android => 'Android',
          TargetPlatform.macOS => 'macOS',
          TargetPlatform.windows => 'Windows',
          TargetPlatform.linux => 'Linux',
          TargetPlatform.fuchsia => 'Fuchsia',
        };

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;

    return AppSurface(
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 20, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: '返回设置',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const GlyphIcon(AppGlyph.back, size: 24),
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.paddingOf(context).bottom + 28,
                  ),
                  children: [
                    const _AboutPoster(),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSizes.pageHorizontalPadding,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          FutureBuilder<AppBuildInfo?>(
                            future: _buildInfo,
                            builder: (context, snapshot) {
                              final hash = AppBuildInfo.hashFor(snapshot.data);
                              final pending =
                                  snapshot.connectionState !=
                                  ConnectionState.done;
                              return _Readout(
                                label: '应用信息',
                                children: [
                                  _ReadoutRow(
                                    label: '版本',
                                    value:
                                        snapshot.data?.versionLabel ??
                                        (pending ? '读取中…' : '未获取'),
                                  ),
                                  _ReadoutRow(label: '平台', value: _platform),
                                  _ReadoutRow(
                                    label: '构建哈希',
                                    value: hash.isNotEmpty
                                        ? _shortHash(hash)
                                        : (pending ? '读取中…' : '未注入'),
                                    code: hash.isNotEmpty,
                                    copyValue: hash.isNotEmpty ? hash : null,
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 24),
                          ListenableBuilder(
                            listenable: controller.connectViewChanges,
                            builder: (context, _) {
                              final connected = controller.isConnected;
                              return _Readout(
                                label: '相机',
                                children: [
                                  _ReadoutRow(
                                    label: '当前相机',
                                    value: connected
                                        ? controller.cameraTitle
                                        : '未连接',
                                    live: connected,
                                  ),
                                  if (connected)
                                    _RecentLensRow(
                                      key: ObjectKey(controller.device),
                                      controller: controller,
                                      photos: controller.recentPhotos
                                          .take(6)
                                          .toList(),
                                      albumLoading: controller.albumLoading,
                                    )
                                  else
                                    const _ReadoutRow(
                                      label: '最近使用镜头',
                                      value: '—',
                                    ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _shortHash(String hash) {
    final revision = hash.split('-').first;
    final prefix = revision.length > 12 ? revision.substring(0, 12) : revision;
    return hash.endsWith('-dirty') ? '$prefix-dirty' : prefix;
  }
}

class _AboutPoster extends StatelessWidget {
  const _AboutPoster();

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // The backdrop is a preblurred copy of the icon. The route can move
        // the image without applying a Gaussian filter to the moving layer.
        Positioned.fill(
          child: ExcludeSemantics(
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment(0.95, -0.35),
                        radius: 0.88,
                        colors: [Color(0xFF403329), AppColors.canvas],
                      ),
                    ),
                  ),
                  Positioned(
                    top: -53,
                    right: -109,
                    width: 460,
                    height: 460,
                    child: Image.asset(
                      _defocus,
                      excludeFromSemantics: true,
                      color: const Color(0x86D9BBA4),
                      colorBlendMode: BlendMode.modulate,
                    ),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          AppColors.canvas,
                          Color(0x00151311),
                          Color(0x22151311),
                          AppColors.canvas,
                        ],
                        stops: [0, 0.18, 0.58, 1],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSizes.pageHorizontalPadding,
            28,
            AppSizes.pageHorizontalPadding,
            36,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(19),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x84000000),
                      blurRadius: 30,
                      offset: Offset(0, 13),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(19),
                  child: Image.asset(
                    _icon,
                    width: 78,
                    height: 78,
                    cacheWidth: 256,
                    semanticLabel: 'Darkroom 应用图标',
                  ),
                ),
              ),
              const SizedBox(height: 26),
              Semantics(
                header: true,
                child: const FittedBox(
                  alignment: Alignment.centerLeft,
                  fit: BoxFit.scaleDown,
                  child: Text(AppConfig.appName, style: _titleStyle),
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '光有来处，影有归途。',
                style: TextStyle(
                  color: AppColors.ink2,
                  fontSize: 14,
                  height: 1.55,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Readout extends StatelessWidget {
  const _Readout({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            label,
            style: const TextStyle(
              color: AppColors.ink,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.6,
            ),
          ),
        ),
        const SizedBox(height: 10),
        const Divider(height: 1, color: AppColors.line2),
        ...children,
      ],
    );
  }
}

class _ReadoutRow extends StatelessWidget {
  const _ReadoutRow({
    required this.label,
    required this.value,
    this.code = false,
    this.live = false,
    this.copyValue,
  });

  final String label;
  final String value;
  final bool code;
  final bool live;
  final String? copyValue;

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(color: AppColors.ink2, fontSize: 13),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (live) ...[
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.live,
                      shape: BoxShape.circle,
                    ),
                    child: SizedBox.square(dimension: 5),
                  ),
                  const SizedBox(width: 7),
                ],
                Flexible(
                  child: Text(
                    value,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: AppColors.ink,
                      fontSize: 14,
                      height: 1.35,
                      fontFamily: code ? 'monospace' : null,
                      fontFeatures: const [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (copyValue != null) ...[
            const SizedBox(width: 8),
            const GlyphIcon(AppGlyph.copy, size: 15, color: AppColors.ink2),
          ],
        ],
      ),
    );
    final hash = copyValue;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: hash == null
          ? row
          : Tooltip(
              message: '复制完整构建哈希',
              child: InkWell(
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: hash));
                  if (context.mounted) showAppSnack(context, '已复制构建哈希');
                },
                child: row,
              ),
            ),
    );
  }
}

class _RecentLensRow extends StatefulWidget {
  const _RecentLensRow({
    super.key,
    required this.controller,
    required this.photos,
    required this.albumLoading,
  });

  final CameraController controller;
  final List<AlbumPhoto> photos;
  final bool albumLoading;

  @override
  State<_RecentLensRow> createState() => _RecentLensRowState();
}

class _RecentLensRowState extends State<_RecentLensRow> {
  late Future<String?> _lens;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_RecentLensRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        !listEquals(oldWidget.photos, widget.photos)) {
      _load();
    }
  }

  void _load() => _lens = _readLens();

  Future<String?> _readLens() async {
    final controller = widget.controller;
    final device = controller.device;
    final cameraSsid = controller.activeCamera?.ssid;
    final photos = widget.photos;
    for (final photo in photos) {
      if (!mounted ||
          !controller.isConnected ||
          !identical(controller.device, device) ||
          !listEquals(widget.photos, photos)) {
        return null;
      }
      final preview = photo.preview;
      // An About readout should never trigger a full-size import.
      if (preview == null || preview.profile == 'ORG') continue;
      // Object IDs and the camera's local IP can coincide across cameras.
      final key = jsonEncode([
        'about-lens',
        device?.udn,
        device?.serialNumber,
        cameraSsid,
        photo.id,
        preview.profile,
        preview.url,
      ]);
      final exif = await controller.photoMeta.ensure(
        key: key,
        url: preview.url,
      );
      final lens = exif?.lensModel?.trim();
      if (lens != null && lens.isNotEmpty) return lens;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _lens,
      builder: (context, snapshot) {
        final pending =
            widget.albumLoading ||
            (widget.photos.isNotEmpty &&
                snapshot.connectionState != ConnectionState.done);
        return _ReadoutRow(
          label: '最近使用镜头',
          value:
              snapshot.connectionState == ConnectionState.done &&
                  snapshot.hasData
              ? snapshot.data!
              : pending
              ? '读取中…'
              : '无镜头记录',
        );
      },
    );
  }
}
