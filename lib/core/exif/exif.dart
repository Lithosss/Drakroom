import 'dart:convert';
import 'dart:typed_data';

/// Camera settings read from the EXIF block of a camera JPEG.
///
/// The values are exactly what the camera recorded. [takenAt] carries the
/// camera's local clock and therefore has no timezone attached.
class PhotoExif {
  const PhotoExif({
    this.takenAt,
    this.iso,
    this.aperture,
    this.shutterSeconds,
    this.focalMillimeters,
    this.lensModel,
    this.cameraModel,
  });

  final DateTime? takenAt;
  final int? iso;

  /// F-number, e.g. 5.6.
  final double? aperture;

  /// Exposure time in seconds, so 1/80 is stored as 0.0125.
  final double? shutterSeconds;

  final double? focalMillimeters;
  final String? lensModel;
  final String? cameraModel;

  bool get hasValues =>
      takenAt != null ||
      iso != null ||
      aperture != null ||
      shutterSeconds != null ||
      focalMillimeters != null ||
      lensModel != null;
}

/// Reads the EXIF tags needed to caption a photo.
///
/// Only the first `Exif` APP1 segment is inspected and every offset is
/// bounds-checked, so a truncated or malformed preview degrades to null
/// instead of throwing. Sony's `JPEG_SM` previews carry the full EXIF block
/// of the original, which makes this a read of bytes we already downloaded.
PhotoExif? readPhotoExif(Uint8List bytes) {
  final tiffStart = _findExifTiff(bytes);
  if (tiffStart == null) return null;

  final data = ByteData.sublistView(bytes);
  final endian = _endianAt(data, tiffStart);
  if (endian == null) return null;
  final tiff = _Tiff(data, tiffStart, endian);
  if (tiffStart + 8 > data.lengthInBytes) return null;
  if (tiff.u16(tiffStart + 2) != 42) return null;

  final ifd0 = _readIfd(tiff, tiff.u32(tiffStart + 4));
  if (ifd0 == null) return null;

  Map<int, _IfdEntry>? exifIfd;
  final exifPointer = ifd0[_tagExifIfd];
  if (exifPointer != null) {
    final offset = _intValue(tiff, exifPointer);
    if (offset != null) exifIfd = _readIfd(tiff, offset);
  }
  final exif = exifIfd ?? const <int, _IfdEntry>{};

  final takenAt =
      _dateValue(tiff, exif[_tagDateTimeOriginal]) ??
      _dateValue(tiff, exif[_tagDateTimeDigitized]) ??
      _dateValue(tiff, ifd0[_tagDateTime]);

  final iso =
      _positiveInt(tiff, exif[_tagIso]) ??
      _positiveInt(tiff, exif[_tagIsoSpeed]) ??
      _positiveInt(tiff, exif[_tagRecommendedIso]);
  final aperture = _range(
    _doubleValue(tiff, exif[_tagFNumber]),
    min: 0.5,
    max: 64,
  );
  final shutter = _range(
    _doubleValue(tiff, exif[_tagExposureTime]),
    min: 0.00001,
    max: 3600,
  );
  final focal = _range(
    _doubleValue(tiff, exif[_tagFocalLength]),
    min: 1,
    max: 2000,
  );
  final lens =
      _textValue(tiff, exif[_tagLensModel]) ??
      _textValue(tiff, ifd0[_tagLensModel]);

  final result = PhotoExif(
    takenAt: takenAt,
    iso: iso,
    aperture: aperture,
    shutterSeconds: shutter,
    focalMillimeters: focal,
    lensModel: lens,
    cameraModel: _textValue(tiff, ifd0[_tagCameraModel]),
  );
  return result.hasValues ? result : null;
}

// ---------------------------------------------------------------------------
// JPEG container
// ---------------------------------------------------------------------------

const int _markerApp1 = 0xE1;
const int _markerStartOfScan = 0xDA;
const int _markerEndOfImage = 0xD9;

/// Offset of the TIFF header that follows the `Exif\0\0` identifier.
int? _findExifTiff(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  var i = 2;
  while (i + 1 < bytes.length) {
    if (bytes[i] != 0xFF) return null;
    var marker = bytes[i + 1];
    // Any number of 0xFF fill bytes may precede the marker code.
    while (marker == 0xFF) {
      i++;
      if (i + 1 >= bytes.length) return null;
      marker = bytes[i + 1];
    }
    i += 2;
    if (marker == 0x01 ||
        marker == 0xD8 ||
        (marker >= 0xD0 && marker <= 0xD7)) {
      continue;
    }
    if (marker == _markerEndOfImage || marker == _markerStartOfScan) {
      return null;
    }
    if (i + 2 > bytes.length) return null;
    final length = (bytes[i] << 8) | bytes[i + 1];
    if (length < 2 || i + length > bytes.length) return null;
    if (marker == _markerApp1 && length >= 8) {
      final payload = i + 2;
      if (bytes[payload] == 0x45 && // E
          bytes[payload + 1] == 0x78 && // x
          bytes[payload + 2] == 0x69 && // i
          bytes[payload + 3] == 0x66 && // f
          bytes[payload + 4] == 0x00 &&
          bytes[payload + 5] == 0x00) {
        return payload + 6;
      }
    }
    i += length;
  }
  return null;
}

Endian? _endianAt(ByteData data, int offset) {
  if (offset + 2 > data.lengthInBytes) return null;
  final first = data.getUint8(offset);
  final second = data.getUint8(offset + 1);
  if (first == 0x49 && second == 0x49) return Endian.little;
  if (first == 0x4D && second == 0x4D) return Endian.big;
  return null;
}

// ---------------------------------------------------------------------------
// TIFF / IFD
// ---------------------------------------------------------------------------

const int _tagCameraModel = 0x0110;
const int _tagDateTime = 0x0132;
const int _tagExifIfd = 0x8769;
const int _tagExposureTime = 0x829A;
const int _tagFNumber = 0x829D;
const int _tagIso = 0x8827;
const int _tagIsoSpeed = 0x8833;
const int _tagRecommendedIso = 0x8832;
const int _tagDateTimeOriginal = 0x9003;
const int _tagDateTimeDigitized = 0x9004;
const int _tagFocalLength = 0x920A;
const int _tagLensModel = 0xA434;

/// Byte length of one value for each TIFF field type EXIF uses.
const Map<int, int> _typeSizes = {
  1: 1, // BYTE
  2: 1, // ASCII
  3: 2, // SHORT
  4: 4, // LONG
  5: 8, // RATIONAL
  6: 1, // SBYTE
  7: 1, // UNDEFINED
  8: 2, // SSHORT
  9: 4, // SLONG
  10: 8, // SRATIONAL
  11: 4, // FLOAT
  12: 8, // DOUBLE
};

class _Tiff {
  const _Tiff(this.data, this.start, this.endian);

  final ByteData data;
  final int start;
  final Endian endian;

  int get length => data.lengthInBytes;

  int u16(int offset) => data.getUint16(offset, endian);
  int u32(int offset) => data.getUint32(offset, endian);
  int s32(int offset) => data.getInt32(offset, endian);
}

class _IfdEntry {
  const _IfdEntry(this.type, this.count, this.valueOffset, this.byteLength);

  final int type;
  final int count;
  final int valueOffset;
  final int byteLength;
}

Map<int, _IfdEntry>? _readIfd(_Tiff tiff, int relativeOffset) {
  if (relativeOffset <= 0) return null;
  final start = tiff.start + relativeOffset;
  if (start + 2 > tiff.length) return null;
  final count = tiff.u16(start);
  if (count == 0 || count > 4096) return null;

  final entries = <int, _IfdEntry>{};
  for (var i = 0; i < count; i++) {
    final entryStart = start + 2 + i * 12;
    if (entryStart + 12 > tiff.length) break;
    final tag = tiff.u16(entryStart);
    final type = tiff.u16(entryStart + 2);
    final valueCount = tiff.u32(entryStart + 4);
    final typeSize = _typeSizes[type];
    if (typeSize == null || valueCount == 0) continue;
    final byteLength = typeSize * valueCount;
    if (byteLength > 0x1000000) continue;
    final int valueOffset;
    if (byteLength <= 4) {
      valueOffset = entryStart + 8;
    } else {
      final relative = tiff.u32(entryStart + 8);
      valueOffset = tiff.start + relative;
    }
    if (valueOffset < 0 || valueOffset + byteLength > tiff.length) continue;
    entries[tag] = _IfdEntry(type, valueCount, valueOffset, byteLength);
  }
  return entries;
}

// ---------------------------------------------------------------------------
// Value decoding
// ---------------------------------------------------------------------------

int? _intValue(_Tiff tiff, _IfdEntry? entry) {
  if (entry == null) return null;
  switch (entry.type) {
    case 1:
    case 7:
      return tiff.data.getUint8(entry.valueOffset);
    case 3:
      return tiff.u16(entry.valueOffset);
    case 4:
      return tiff.u32(entry.valueOffset);
    case 8:
      return tiff.data.getInt16(entry.valueOffset, tiff.endian);
    case 9:
      return tiff.s32(entry.valueOffset);
    case 5:
      return _rational(tiff, entry)?.round();
    case 10:
      return _signedRational(tiff, entry)?.round();
  }
  return null;
}

double? _doubleValue(_Tiff tiff, _IfdEntry? entry) {
  if (entry == null) return null;
  switch (entry.type) {
    case 1:
    case 7:
      return tiff.data.getUint8(entry.valueOffset).toDouble();
    case 3:
      return tiff.u16(entry.valueOffset).toDouble();
    case 4:
      return tiff.u32(entry.valueOffset).toDouble();
    case 8:
      return tiff.data.getInt16(entry.valueOffset, tiff.endian).toDouble();
    case 9:
      return tiff.s32(entry.valueOffset).toDouble();
    case 5:
      return _rational(tiff, entry);
    case 10:
      return _signedRational(tiff, entry);
    case 11:
      return tiff.data.getFloat32(entry.valueOffset, tiff.endian);
    case 12:
      return tiff.data.getFloat64(entry.valueOffset, tiff.endian);
  }
  return null;
}

double? _rational(_Tiff tiff, _IfdEntry entry) {
  if (entry.byteLength < 8) return null;
  final numerator = tiff.u32(entry.valueOffset);
  final denominator = tiff.u32(entry.valueOffset + 4);
  if (denominator == 0) return null;
  final value = numerator / denominator;
  return value.isFinite ? value : null;
}

double? _signedRational(_Tiff tiff, _IfdEntry entry) {
  if (entry.byteLength < 8) return null;
  final numerator = tiff.s32(entry.valueOffset);
  final denominator = tiff.s32(entry.valueOffset + 4);
  if (denominator == 0) return null;
  final value = numerator / denominator;
  return value.isFinite ? value : null;
}

String? _textValue(_Tiff tiff, _IfdEntry? entry) {
  if (entry == null || entry.type != 2) return null;
  final raw = Uint8List.sublistView(
    tiff.data,
    entry.valueOffset,
    entry.valueOffset + entry.byteLength,
  );
  var end = raw.indexOf(0);
  if (end < 0) end = raw.length;
  if (end == 0) return null;
  final text = latin1
      .decode(Uint8List.sublistView(raw, 0, end), allowInvalid: true)
      .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.isEmpty) return null;
  const placeholders = {'-', '--', '----', 'unknown', 'n/a', 'none'};
  if (placeholders.contains(text.toLowerCase())) return null;
  return text;
}

int? _positiveInt(_Tiff tiff, _IfdEntry? entry) {
  final value = _intValue(tiff, entry);
  if (value == null || value <= 0 || value > 1024000) return null;
  return value;
}

double? _range(double? value, {required double min, required double max}) {
  if (value == null || !value.isFinite || value < min || value > max) {
    return null;
  }
  return value;
}

DateTime? _dateValue(_Tiff tiff, _IfdEntry? entry) {
  final raw = _textValue(tiff, entry);
  if (raw == null) return null;
  final match = RegExp(
    r'^(\d{4})[:\-/](\d{2})[:\-/](\d{2})[ T](\d{2}):(\d{2}):(\d{2})',
  ).firstMatch(raw);
  if (match == null) return null;
  final values = <int>[];
  for (var i = 1; i <= 6; i++) {
    final part = int.tryParse(match.group(i)!);
    if (part == null) return null;
    values.add(part);
  }
  final year = values[0];
  final month = values[1];
  final day = values[2];
  final hour = values[3];
  final minute = values[4];
  final second = values[5];
  if (year < 1900 || year > 2200) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  if (hour > 23 || minute > 59 || second > 59) return null;
  final value = DateTime(year, month, day, hour, minute, second);
  if (value.year != year || value.month != month || value.day != day) {
    return null;
  }
  return value;
}
