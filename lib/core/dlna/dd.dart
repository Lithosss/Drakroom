import 'package:xml/xml.dart';

class DdService {
  final String serviceType;
  final String controlUrl;
  final String eventSubUrl;

  const DdService({
    required this.serviceType,
    required this.controlUrl,
    required this.eventSubUrl,
  });
}

class DeviceDescription {
  final String friendlyName;
  final String udn;
  final String manufacturer;
  final String modelName;
  final String modelNumber;
  final String serialNumber;
  final String deviceType;
  final Map<String, String> extra;
  final List<DdService> services;

  const DeviceDescription({
    required this.friendlyName,
    required this.udn,
    this.manufacturer = '',
    this.modelName = '',
    this.modelNumber = '',
    this.serialNumber = '',
    this.deviceType = '',
    required this.extra,
    required this.services,
  });

  DdService? get contentDirectory {
    for (final s in services) {
      if (s.serviceType.contains('ContentDirectory')) return s;
    }
    return null;
  }

  /// Technical model, e.g. `ILCE-6000`.
  String get modelLabel {
    if (modelName.isNotEmpty) return modelName;
    if (modelNumber.isNotEmpty) return modelNumber;
    return friendlyName;
  }
}

DeviceDescription parseDeviceDescription(String xml, Uri base) {
  final doc = XmlDocument.parse(xml);
  var friendlyName = '';
  var udn = '';
  var manufacturer = '';
  var modelName = '';
  var modelNumber = '';
  var serialNumber = '';
  var deviceType = '';
  final extra = <String, String>{};
  final services = <DdService>[];

  for (final el in doc.descendants.whereType<XmlElement>()) {
    final name = el.name.local;
    if (name == 'friendlyName') {
      friendlyName = el.innerText.trim();
    } else if (name == 'UDN') {
      udn = el.innerText.trim();
    } else if (name == 'manufacturer') {
      manufacturer = el.innerText.trim();
    } else if (name == 'modelName') {
      modelName = el.innerText.trim();
    } else if (name == 'modelNumber') {
      modelNumber = el.innerText.trim();
    } else if (name == 'serialNumber') {
      serialNumber = el.innerText.trim();
    } else if (name == 'deviceType') {
      deviceType = el.innerText.trim();
    } else if (name.startsWith('X_')) {
      extra[name] = el.innerText.trim();
    } else if (name == 'service') {
      var type = '';
      var control = '';
      var event = '';
      for (final child in el.childElements) {
        switch (child.name.local) {
          case 'serviceType':
            type = child.innerText.trim();
            break;
          case 'controlURL':
            control = child.innerText.trim();
            break;
          case 'eventSubURL':
            event = child.innerText.trim();
            break;
        }
      }
      if (type.isNotEmpty) {
        services.add(
          DdService(
            serviceType: type,
            controlUrl: control.isEmpty ? '' : base.resolve(control).toString(),
            eventSubUrl: event.isEmpty ? '' : base.resolve(event).toString(),
          ),
        );
      }
    }
  }

  return DeviceDescription(
    friendlyName: friendlyName,
    udn: udn,
    manufacturer: manufacturer,
    modelName: modelName,
    modelNumber: modelNumber,
    serialNumber: serialNumber,
    deviceType: deviceType,
    extra: extra,
    services: services,
  );
}
