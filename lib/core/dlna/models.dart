class DlnaRes {
  final String url;
  final String protocolInfo;
  final int? size;
  final String? resolution;

  const DlnaRes({
    required this.url,
    required this.protocolInfo,
    this.size,
    this.resolution,
  });

  /// JPEG_SM / JPEG_TN / JPEG_MED / JPEG_LRG / ORG
  String get profile {
    final p = protocolInfo.toUpperCase();
    for (final name in const ['JPEG_TN', 'JPEG_SM', 'JPEG_MED', 'JPEG_LRG']) {
      if (p.contains(name)) return name;
    }
    return 'ORG';
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'protocolInfo': protocolInfo,
    'size': size,
    'resolution': resolution,
  };
}

class DlnaObject {
  final String kind; // container | item
  final String id;
  final String parentId;
  final String title;
  final String objectClass;
  final int? childCount;
  final List<DlnaRes> res;
  final String? dateText;

  const DlnaObject({
    required this.kind,
    required this.id,
    required this.parentId,
    required this.title,
    required this.objectClass,
    required this.childCount,
    required this.res,
    this.dateText,
  });

  bool get isContainer => kind == 'container';

  DlnaRes? resFor(String profile) {
    for (final r in res) {
      if (r.profile == profile) return r;
    }
    return null;
  }

  /// 预览优先 SM，其次 TN / LRG / ORG
  DlnaRes? get bestPreview {
    for (final name in const ['JPEG_SM', 'JPEG_TN', 'JPEG_LRG', 'ORG']) {
      final r = resFor(name);
      if (r != null) return r;
    }
    return res.isEmpty ? null : res.first;
  }
}
