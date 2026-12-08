import '../core/app_config.dart';
import '../core/pairing/pairing_models.dart';

const Object _keepValue = Object();

enum TransferQuality { original, standard, preview }

extension TransferQualityX on TransferQuality {
  String get label => switch (this) {
    TransferQuality.original => '原画质',
    TransferQuality.standard => '标准画质',
    TransferQuality.preview => '快速预览',
  };

  String get description => switch (this) {
    TransferQuality.original => '相机原始文件，画质最好、体积最大',
    TransferQuality.standard => '大尺寸 JPEG，兼顾画质与速度',
    TransferQuality.preview => '小尺寸 JPEG，传输最快',
  };

  String get id => name;
}

TransferQuality transferQualityFromId(String? id) {
  for (final value in TransferQuality.values) {
    if (value.name == id) return value;
  }
  return TransferQuality.original;
}

class AppSettings {
  const AppSettings({
    this.quality = TransferQuality.original,
    this.parallelDownloads = 3,
    this.ddUrl = AppConfig.defaultDdUrl,
    this.cameras = const [],
    this.activeCameraSsid,
    this.showTabLabels = true,
  });

  static const minParallelDownloads = 1;
  static const maxParallelDownloads = 8;

  final TransferQuality quality;

  /// How many photos are downloaded at the same time. Every photo runs in its
  /// own worker isolate, so this is also the number of download threads.
  final int parallelDownloads;

  /// Address used when no saved camera is active. When a camera is active this
  /// mirrors that camera's [PairedCamera.ddUrl] so the rest of the app can keep
  /// using a single connection address.
  final String ddUrl;

  /// Every camera remembered by the user. Wi-Fi passwords are not part of
  /// these records; they live in the platform secure store, keyed by SSID.
  final List<PairedCamera> cameras;

  /// The SSID of the camera the user last selected.
  final String? activeCameraSsid;

  /// Whether the floating tab bar spells out its destinations. Turning this
  /// off leaves the icons (and their semantics) in place.
  final bool showTabLabels;

  bool get hasCameras => cameras.isNotEmpty;

  /// The selected camera. Falls back to the first record when a stale SSID was
  /// persisted, so a corrupted preference never strands the user without a
  /// device.
  PairedCamera? get activeCamera {
    final ssid = activeCameraSsid;
    if (ssid != null) {
      for (final camera in cameras) {
        if (camera.ssid == ssid) return camera;
      }
    }
    return cameras.isEmpty ? null : cameras.first;
  }

  PairedCamera? cameraForSsid(String ssid) {
    for (final camera in cameras) {
      if (camera.ssid == ssid) return camera;
    }
    return null;
  }

  static const defaults = AppSettings();

  AppSettings copyWith({
    TransferQuality? quality,
    int? parallelDownloads,
    String? ddUrl,
    Object? cameras = _keepValue,
    Object? activeCameraSsid = _keepValue,
    bool? showTabLabels,
  }) {
    return AppSettings(
      quality: quality ?? this.quality,
      parallelDownloads: parallelDownloads ?? this.parallelDownloads,
      ddUrl: ddUrl ?? this.ddUrl,
      cameras: identical(cameras, _keepValue)
          ? this.cameras
          : List<PairedCamera>.unmodifiable(
              (cameras as List).cast<PairedCamera>(),
            ),
      activeCameraSsid: identical(activeCameraSsid, _keepValue)
          ? this.activeCameraSsid
          : activeCameraSsid as String?,
      showTabLabels: showTabLabels ?? this.showTabLabels,
    );
  }

  static int clampParallelDownloads(int value) {
    if (value < minParallelDownloads) return minParallelDownloads;
    if (value > maxParallelDownloads) return maxParallelDownloads;
    return value;
  }

  /// DLNA res profiles to try, in order, when importing a photo.
  List<String> get importProfiles {
    switch (quality) {
      case TransferQuality.original:
        return const ['ORG', 'JPEG_LRG', 'JPEG_MED', 'JPEG_SM', 'JPEG_TN'];
      case TransferQuality.standard:
        return const ['JPEG_LRG', 'JPEG_MED', 'ORG', 'JPEG_SM', 'JPEG_TN'];
      case TransferQuality.preview:
        return const ['JPEG_SM', 'JPEG_TN', 'JPEG_MED', 'JPEG_LRG', 'ORG'];
    }
  }

  Map<String, Object?> toJson() => {
    'quality': quality.name,
    'parallelDownloads': parallelDownloads,
    'ddUrl': ddUrl,
    'showTabLabels': showTabLabels,
    if (cameras.isNotEmpty)
      'cameras': [for (final camera in cameras) camera.toJson()],
    if (activeCameraSsid != null) 'activeCameraSsid': activeCameraSsid,
  };

  factory AppSettings.fromJson(Map<String, Object?> json) {
    final url = json['ddUrl'];
    final parallel = json['parallelDownloads'];

    final cameras = <PairedCamera>[];
    final rawCameras = json['cameras'];
    if (rawCameras is List) {
      for (final raw in rawCameras) {
        final camera = PairedCamera.fromJson(raw);
        if (camera == null) continue;
        if (cameras.any((existing) => existing.ssid == camera.ssid)) continue;
        cameras.add(camera);
      }
    }
    // Older builds stored a single camera under `pairedCamera`. Keep those
    // users paired after the upgrade.
    if (cameras.isEmpty) {
      final legacy = PairedCamera.fromJson(json['pairedCamera']);
      if (legacy != null) cameras.add(legacy);
    }

    final rawActiveSsid = json['activeCameraSsid'];
    String? activeSsid;
    if (rawActiveSsid is String && rawActiveSsid.trim().isNotEmpty) {
      activeSsid = rawActiveSsid.trim();
    }
    if (activeSsid == null ||
        !cameras.any((camera) => camera.ssid == activeSsid)) {
      activeSsid = cameras.isEmpty ? null : cameras.first.ssid;
    }

    PairedCamera? active;
    for (final camera in cameras) {
      if (camera.ssid == activeSsid) {
        active = camera;
        break;
      }
    }

    final fallbackUrl = url is String && url.trim().isNotEmpty
        ? url.trim()
        : defaults.ddUrl;
    final activeUrl = active?.ddUrl.trim();
    final ddUrl = activeUrl != null && activeUrl.isNotEmpty
        ? activeUrl
        : fallbackUrl;

    return AppSettings(
      quality: transferQualityFromId(json['quality'] as String?),
      parallelDownloads: parallel is int
          ? clampParallelDownloads(parallel)
          : defaults.parallelDownloads,
      ddUrl: ddUrl,
      cameras: List<PairedCamera>.unmodifiable(cameras),
      activeCameraSsid: activeSsid,
      showTabLabels: json['showTabLabels'] is bool
          ? json['showTabLabels'] as bool
          : defaults.showTabLabels,
    );
  }
}

String profileDisplayName(String profile) => switch (profile) {
  'ORG' => '原图',
  'JPEG_LRG' => '大图',
  'JPEG_MED' => '中图',
  'JPEG_SM' => '小图',
  'JPEG_TN' => '缩略图',
  _ => profile,
};
