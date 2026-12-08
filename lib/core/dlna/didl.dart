import 'package:xml/xml.dart';

import 'models.dart';

List<DlnaObject> parseDidl(String xml) {
  final doc = XmlDocument.parse(xml);
  final out = <DlnaObject>[];

  for (final el in doc.descendants.whereType<XmlElement>()) {
    final kind = el.name.local;
    if (kind != 'container' && kind != 'item') continue;

    var title = '';
    var objectClass = '';
    String? dateText;
    final res = <DlnaRes>[];

    for (final child in el.descendants.whereType<XmlElement>()) {
      final name = child.name.local;
      if (name == 'title' && title.isEmpty) {
        title = child.innerText.trim();
      } else if (name == 'class' && objectClass.isEmpty) {
        objectClass = child.innerText.trim();
      } else if (name == 'date' && dateText == null) {
        final value = child.innerText.trim();
        if (value.isNotEmpty) dateText = value;
      } else if (name == 'res') {
        final url = child.innerText.trim();
        if (url.isEmpty) continue;
        final sizeAttr = child.getAttribute('size');
        res.add(
          DlnaRes(
            url: url,
            protocolInfo: child.getAttribute('protocolInfo') ?? '',
            size: sizeAttr == null ? null : int.tryParse(sizeAttr),
            resolution: child.getAttribute('resolution'),
          ),
        );
      }
    }

    final childCountAttr = el.getAttribute('childCount');
    out.add(
      DlnaObject(
        kind: kind,
        id: el.getAttribute('id') ?? '',
        parentId: el.getAttribute('parentID') ?? '',
        title: title,
        objectClass: objectClass,
        childCount: childCountAttr == null
            ? null
            : int.tryParse(childCountAttr),
        res: res,
        dateText: dateText,
      ),
    );
  }

  return out;
}
