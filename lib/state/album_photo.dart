import '../core/dlna/models.dart';
import '../core/format.dart';
import '../core/images/raw_format.dart';
import 'app_settings.dart';

/// A camera photo joined with the date bucket it was discovered in.
class AlbumPhoto {
  const AlbumPhoto({
    required this.object,
    required this.bucketId,
    required this.bucketTitle,
    this.bucketDate,
  });

  final DlnaObject object;
  final String bucketId;
  final String bucketTitle;
  final DateTime? bucketDate;

  String get id => object.id;

  String get filename {
    final value = object.title.trim();
    return value.isEmpty ? '未命名照片' : value;
  }

  String get stem {
    final dot = filename.lastIndexOf('.');
    if (dot <= 0) return filename;
    return filename.substring(0, dot);
  }

  bool get isImage => object.res.isNotEmpty;

  /// Whether the camera file is a raw capture.
  ///
  /// PTP clients already mark raw objects with the UPnP raw class; DLNA
  /// cameras usually expose only the file name, so both are checked.
  bool get isRaw =>
      isRawObjectClass(object.objectClass) || isRawFilename(filename);

  DlnaRes? get preview => object.bestPreview;

  DlnaRes? get original {
    final org = object.resFor('ORG');
    if (org != null) return org;
    DlnaRes? largest;
    for (final res in object.res) {
      if (largest == null || (res.size ?? 0) > (largest.size ?? 0)) {
        largest = res;
      }
    }
    return largest;
  }

  int? get fullSize {
    final res = original;
    return res?.size;
  }

  String? get resolution {
    final res = original;
    if (res?.resolution != null) return res!.resolution;
    for (final item in object.res) {
      if (item.resolution != null) return item.resolution;
    }
    return null;
  }

  String get resolutionLabel {
    final value = resolution;
    if (value == null) return '—';
    return value.replaceAll('x', '×').replaceAll('X', '×');
  }

  String get dateLabel {
    if (bucketDate != null) return formatDate(bucketDate!);
    final fromItem = object.dateText == null
        ? null
        : parseDateToken(object.dateText!);
    if (fromItem != null) return formatDate(fromItem);
    if (bucketTitle.isNotEmpty &&
        bucketTitle != 'Date' &&
        bucketTitle != 'PhotoRoot') {
      return bucketTitle;
    }
    return '相机照片';
  }

  String get sizeLabel => formatBytes(fullSize);

  String get metaLabel {
    final date = dateLabel;
    final size = sizeLabel;
    if (size == '—') return date;
    return '$date · $size';
  }

  /// The res chosen for the current transfer preferences.
  ///
  /// A PTP object has exactly one downloadable resource. Its other entries are
  /// the embedded JPEG preview (`ptp://thumb/...`), which is not a file the
  /// camera can hand over as a photo: downloading it would ask the object for
  /// the preview's byte count and save a truncated file under the photo name.
  /// Nikon therefore always imports the original, whatever quality is selected.
  DlnaRes? importResFor(AppSettings settings) {
    final original = object.resFor('ORG');
    if (original != null && original.url.startsWith('ptp://')) return original;
    for (final profile in settings.importProfiles) {
      final res = object.resFor(profile);
      if (res != null) return res;
    }
    return object.res.isEmpty ? null : object.res.last;
  }

  String transferLabel(AppSettings settings) {
    final res = importResFor(settings);
    if (res == null) return '无可用地址';
    final size = formatBytes(res.size);
    final quality = profileDisplayName(res.profile);
    return size == '—' ? quality : '$quality · $size';
  }

  static DateTime? dateFromBucketTitle(String title) => parseDateToken(title);
}

/// One date folder discovered on the camera, used by the album's date search.
///
/// A date usually maps to exactly one DLNA bucket, but grouping by date keeps
/// the selector stable if a camera exposes more than one folder per day.
class AlbumDateGroup {
  const AlbumDateGroup({
    required this.date,
    required this.photoCount,
    required this.loaded,
    required this.bucketIds,
  });

  final DateTime date;

  /// Photos already read from this date, or 0 while it is still loading.
  final int photoCount;

  /// Whether every folder for this date has been read.
  final bool loaded;

  final List<String> bucketIds;
}

int compareAlbumPhotos(AlbumPhoto a, AlbumPhoto b) {
  final aTime = a.bucketDate?.millisecondsSinceEpoch ?? 0;
  final bTime = b.bucketDate?.millisecondsSinceEpoch ?? 0;
  if (aTime != bTime) return bTime.compareTo(aTime);
  return b.filename.toLowerCase().compareTo(a.filename.toLowerCase());
}
