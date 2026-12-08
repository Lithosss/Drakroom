// Camera raw detection shared by the album and the image pipeline.

/// Extensions that identify a raw photograph.
///
/// Sony bodies write `.ARW` (older ones `.SRF` / `.SR2`) and Nikon bodies
/// `.NEF` / `.NRW`; the rest cover cards imported from other systems so the
/// album never labels one of them as a JPEG.
const Set<String> kRawExtensions = {
  '3fr',
  'arw',
  'cr2',
  'cr3',
  'dng',
  'fff',
  'nef',
  'nrw',
  'orf',
  'pef',
  'raf',
  'raw',
  'rw2',
  'rwl',
  'sr2',
  'srf',
  'x3f',
};

/// Whether [name] ends in a raw photograph extension.
bool isRawFilename(String name) {
  final lower = name.toLowerCase().trim();
  final dot = lower.lastIndexOf('.');
  if (dot <= 0 || dot == lower.length - 1) return false;
  return kRawExtensions.contains(lower.substring(dot + 1));
}

/// Whether a UPnP object class marks the item as a raw image.
///
/// PTP clients set `object.item.imageItem.raw`; DLNA cameras may leave the
/// generic photo class and rely on the file name instead.
bool isRawObjectClass(String objectClass) =>
    objectClass.toLowerCase().trim().endsWith('.raw');
