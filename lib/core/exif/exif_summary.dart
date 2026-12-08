import 'exif.dart';

/// The poster's camera readout, e.g. `21:19 ISO400 F5.6 1/80 50mm`.
///
/// The lens lives on its own serif line, so it is not part of this string.
/// Fields the camera did not record are skipped, so an older body that only
/// writes a date still produces a short, honest line. Returns null when there
/// is nothing to show.
///
/// [includeTime] is false where the clock time is already printed elsewhere
/// (the viewer puts it beside the date).
String? photoExifCameraLine(PhotoExif? exif, {bool includeTime = true}) {
  if (exif == null) return null;
  final parts = <String>[];

  final takenAt = exif.takenAt;
  if (includeTime && takenAt != null) {
    parts.add('${_two(takenAt.hour)}:${_two(takenAt.minute)}');
  }

  final iso = exif.iso;
  if (iso != null) parts.add('ISO$iso');

  final aperture = exif.aperture;
  if (aperture != null) parts.add('F${aperture.toStringAsFixed(1)}');

  final shutter = formatShutter(exif.shutterSeconds);
  if (shutter != null) parts.add(shutter);

  final focal = exif.focalMillimeters;
  if (focal != null) {
    final rounded = focal.roundToDouble();
    parts.add(
      '${(rounded - focal).abs() < 0.05 ? rounded.round() : focal.toStringAsFixed(1)}mm',
    );
  }

  return parts.isEmpty ? null : parts.join(' ');
}

/// The lens model for its own serif line, or null when the camera did not
/// record one.
String? photoExifLensLine(PhotoExif? exif) {
  final lens = exif?.lensModel;
  return lens == null || lens.isEmpty ? null : lens;
}

/// The exposure fallback for the poster's serif line, e.g. `ISO400 1/80 F5.6`.
///
/// It takes the lens line's place only when no lens model was recorded, so
/// the frame still says how it was exposed. The order is ISO, shutter,
/// aperture; fields the camera did not write are skipped. Returns null when
/// none of the three is known.
String? photoExifExposureLine(PhotoExif? exif) {
  if (exif == null) return null;
  final parts = <String>[];

  final iso = exif.iso;
  if (iso != null) parts.add('ISO$iso');

  final shutter = formatShutter(exif.shutterSeconds);
  if (shutter != null) parts.add(shutter);

  final aperture = exif.aperture;
  if (aperture != null) parts.add('F${aperture.toStringAsFixed(1)}');

  return parts.isEmpty ? null : parts.join(' ');
}

/// Whether the poster's second serif line has anything to say: the lens model,
/// or the exposure fallback when the camera did not record one.
bool photoExifHasSecondLine(PhotoExif? exif) =>
    photoExifLensLine(exif) != null || photoExifExposureLine(exif) != null;

/// The clock time alone, e.g. `21:19`, for the small line under the poster's
/// serif line when the exposure moved up into it.
String? photoExifTimeLine(PhotoExif? exif) {
  final takenAt = exif?.takenAt;
  if (takenAt == null) return null;
  return '${_two(takenAt.hour)}:${_two(takenAt.minute)}';
}

/// `1/80` for speeds under a second, `2s` / `2.5s` above it.
String? formatShutter(double? seconds) {
  if (seconds == null || !seconds.isFinite || seconds <= 0) return null;
  if (seconds >= 1) {
    final value = double.parse(seconds.toStringAsFixed(1));
    if ((value - value.roundToDouble()).abs() < 0.05) {
      return '${value.round()}s';
    }
    return '${value.toStringAsFixed(1)}s';
  }
  final denominator = 1 / seconds;
  final rounded = denominator.round();
  if (rounded >= 1 && (denominator - rounded).abs() < 0.01) {
    return '1/$rounded';
  }
  // Shutters that are not the usual 1/N, e.g. a 0.3s exposure.
  return '${seconds.toStringAsFixed(1)}s';
}

/// `HH:mm` of the camera's local clock.
String exifClockLabel(DateTime value) =>
    '${_two(value.hour)}:${_two(value.minute)}';

String _two(int value) => value < 10 ? '0$value' : '$value';
