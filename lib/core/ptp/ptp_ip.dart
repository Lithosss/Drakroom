import 'dart:async';
import 'dart:typed_data';

/// PTP/IP packet types from CIPA DC-X005 (the PIMA 15740 transport profile).
abstract final class PtpIpType {
  static const int initCommandRequest = 1;
  static const int initCommandAck = 2;
  static const int initEventRequest = 3;
  static const int initEventAck = 4;
  static const int operationRequest = 6;
  static const int operationResponse = 7;
  static const int event = 8;
  static const int startData = 9;
  static const int data = 10;

  /// End of a data phase.
  ///
  /// The standard value is **11**; 12 is Cancel. An earlier revision of this
  /// file had 12 here, which made every data-in phase from a real Z body fail
  /// with "PTP 数据阶段收到未知包：11".
  static const int endData = 11;

  /// PTP/IP Cancel.
  ///
  /// Nikon Z bodies also send object data inside type-12 packets in some
  /// replies (verified against a Z 30), so the
  /// reader treats an incoming 12 as data rather than as a control packet.
  static const int cancel = 12;
  static const int probeRequest = 13;
  static const int probeResponse = 14;
}

/// PTP operations used by the Nikon photo-transfer path.
abstract final class PtpIpOperation {
  static const int openSession = 0x1002;
  static const int getStorageIds = 0x1004;
  static const int getStorageInfo = 0x1005;
  static const int getObjectHandles = 0x1007;
  static const int getObjectInfo = 0x1008;
  static const int getObject = 0x1009;
  static const int getThumb = 0x100A;
  static const int getPartialObject = 0x101B;
  static const int closeSession = 0x1003;

  /// Nikon's own chunked object read.
  ///
  /// `GetPartialObject` (0x101B) stops answering part way through a large
  /// object on some bodies and is rejected with 0x200F; this vendor call keeps
  /// working. Parameters are five 32-bit words: handle, offset low, offset
  /// high, length, 0. Recovered from SnapBridge and verified on a Z 30.
  static const int nikonPartialRead = 0x9431;

  /// Nikon's gallery index: one call returns `(handle, size, name)` for every
  /// object on the card.
  ///
  /// In SnapBridge mode `GetObjectInfo` answers 0x2001 with no data phase, so
  /// the per-object walk yields nothing at all; the index is the only
  /// enumeration that works there. Parameters are `[sessionHandle, 0, 0]`.
  static const int nikonObjectIndex = 0x9434;
}

/// PTP response codes that change how the transfer loop behaves.
abstract final class PtpIpResponse {
  static const int ok = 0x2001;
  static const int sessionNotOpen = 0x2003;
  static const int invalidTransactionId = 0x2004;
  static const int operationNotSupported = 0x2005;
  static const int parameterNotSupported = 0x2006;
  static const int incompleteTransfer = 0x2007;
  static const int invalidObjectHandle = 0x2009;
  static const int devicePropNotSupported = 0x200A;

  /// Access denied. On Nikon bodies this is what a rejected partial read
  /// answers, and it is the signal to switch to [PtpIpOperation.nikonPartialRead].
  static const int accessDenied = 0x200F;
  static const int deviceBusy = 0x2019;
  static const int sessionAlreadyOpen = 0x201E;
}

/// A transport or framing failure, not a PTP response code.
class PtpIpException implements Exception {
  const PtpIpException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The socket or the session is gone, so the connection has to be rebuilt.
///
/// Kept separate from a protocol/parse failure: a rejected operation must not
/// make the app discard a healthy camera session.
class PtpIpConnectionException extends PtpIpException {
  const PtpIpConnectionException(super.message);
}

/// The camera answered the operation with a non-OK response code.
class PtpIpResponseException extends PtpIpException {
  PtpIpResponseException(this.code, [String? message])
    : super(message ?? '相机返回 PTP 错误 0x${code.toRadixString(16).toUpperCase()}');

  final int code;

  bool get isDeviceBusy =>
      code == PtpIpResponse.deviceBusy ||
      code == PtpIpResponse.invalidObjectHandle;

  /// The operation itself is unsupported, so the caller may degrade to another
  /// operation instead of failing the transfer.
  bool get isUnsupported =>
      code == PtpIpResponse.operationNotSupported ||
      code == PtpIpResponse.parameterNotSupported ||
      code == PtpIpResponse.devicePropNotSupported;

  /// The camera refused to serve a partial read.
  ///
  /// Nikon answers 0x200F ("access denied") here, which is not a generic
  /// unsupported response but still means "use the vendor chunked read".
  bool get partialReadUnavailable =>
      code == PtpIpResponse.accessDenied || isUnsupported;

  bool get isSessionFailure =>
      code == PtpIpResponse.sessionNotOpen ||
      code == PtpIpResponse.invalidTransactionId ||
      code == PtpIpResponse.sessionAlreadyOpen;
}

class PtpIpPacket {
  const PtpIpPacket(this.type, this.payload);

  final int type;
  final Uint8List payload;
}

/// Reads `[u32 length][u32 type][payload]` packets from a socket.
///
/// The socket iterator is owned by this reader; nothing else may read the same
/// socket. A packet length is checked before allocating its payload so a
/// malformed camera response cannot exhaust memory.
class PtpIpPacketReader {
  PtpIpPacketReader(
    this._iterator, {
    required this.label,
    this.maxPacketBytes = 128 * 1024 * 1024,
  });

  final StreamIterator<Uint8List> _iterator;
  final String label;
  final int maxPacketBytes;

  /// A `Uint8List` rather than `List<int>`: a 1 MiB object chunk arrives as
  /// thousands of framed packets, and boxed-integer lists made a multi-megabyte
  /// transfer copy every byte several times.
  Uint8List _buffer = Uint8List(0);
  bool _closed = false;

  Future<Uint8List> readExactly(int length) async {
    if (length < 0) throw PtpIpException('$label 读取长度无效');
    while (_buffer.length < length) {
      if (_closed || !await _iterator.moveNext()) {
        throw PtpIpConnectionException('$label 连接已断开');
      }
      final chunk = _iterator.current;
      if (_buffer.isEmpty) {
        // Copied because the buffer outlives this event while the reader asks
        // for more bytes from the socket.
        _buffer = Uint8List.fromList(chunk);
      } else {
        final merged = Uint8List(_buffer.length + chunk.length)
          ..setRange(0, _buffer.length, _buffer)
          ..setRange(_buffer.length, _buffer.length + chunk.length, chunk);
        _buffer = merged;
      }
    }
    final out = Uint8List.fromList(Uint8List.sublistView(_buffer, 0, length));
    if (_buffer.length == length) {
      _buffer = Uint8List(0);
    } else {
      _buffer = Uint8List.fromList(Uint8List.sublistView(_buffer, length));
    }
    return out;
  }

  Future<PtpIpPacket> readPacket() async {
    final header = await readExactly(8);
    final data = ByteData.sublistView(header);
    final length = data.getUint32(0, Endian.little);
    final type = data.getUint32(4, Endian.little);
    if (length < 8) {
      throw PtpIpException('$label 包长度无效：$length');
    }
    if (length > maxPacketBytes) {
      throw PtpIpException('$label 包过大：$length 字节');
    }
    final payload = await readExactly(length - 8);
    return PtpIpPacket(type, payload);
  }

  Future<void> cancel() async {
    if (_closed) return;
    _closed = true;
    try {
      await _iterator.cancel();
    } catch (_) {
      // The socket may already be closed by the peer.
    }
  }
}

Uint8List buildPtpIpPacket(int type, List<int> payload) {
  final length = 8 + payload.length;
  final bytes = Uint8List(length);
  final data = ByteData.sublistView(bytes);
  data.setUint32(0, length, Endian.little);
  data.setUint32(4, type, Endian.little);
  bytes.setRange(8, length, payload);
  return bytes;
}

int readU16(Uint8List data, int offset) {
  return ByteData.sublistView(data).getUint16(offset, Endian.little);
}

int readU32(Uint8List data, int offset) {
  return ByteData.sublistView(data).getUint32(offset, Endian.little);
}

int readU64(Uint8List data, int offset) {
  return ByteData.sublistView(data).getUint64(offset, Endian.little);
}

void writeU16(List<int> out, int value) {
  final bytes = Uint8List(2);
  ByteData.sublistView(bytes).setUint16(0, value, Endian.little);
  out.addAll(bytes);
}

void writeU32(List<int> out, int value) {
  final bytes = Uint8List(4);
  ByteData.sublistView(bytes).setUint32(0, value, Endian.little);
  out.addAll(bytes);
}

void writeU64(List<int> out, int value) {
  final bytes = Uint8List(8);
  ByteData.sublistView(bytes).setUint64(0, value, Endian.little);
  out.addAll(bytes);
}

/// Reads PTP strings as `[u8 character count][UTF-16LE]`.
///
/// The count includes the terminating NUL. Cameras occasionally report a count
/// larger than the remaining payload; those reads fail with a framing error
/// instead of allocating an unbounded string.
class PtpIpCursor {
  PtpIpCursor(this.data, [this.offset = 0]);

  final Uint8List data;
  int offset;

  int get remaining => data.length - offset;

  int u8() {
    if (remaining < 1) throw PtpIpException('PTP 数据提前结束');
    return data[offset++];
  }

  int u16() {
    if (remaining < 2) throw PtpIpException('PTP 数据提前结束');
    final value = readU16(data, offset);
    offset += 2;
    return value;
  }

  int u32() {
    if (remaining < 4) throw PtpIpException('PTP 数据提前结束');
    final value = readU32(data, offset);
    offset += 4;
    return value;
  }

  int u64() {
    if (remaining < 8) throw PtpIpException('PTP 数据提前结束');
    final value = readU64(data, offset);
    offset += 8;
    return value;
  }

  String ptpString() {
    final count = u8();
    if (count == 0) return '';
    if (remaining < count * 2) {
      throw PtpIpException('PTP 字符串长度超出数据范围');
    }
    final units = <int>[];
    for (var i = 0; i < count; i++) {
      units.add(u16());
    }
    if (units.isNotEmpty && units.last == 0) units.removeLast();
    return String.fromCharCodes(units);
  }
}

/// One PTP ObjectInfo dataset, reduced to the fields the album needs.
class PtpIpObjectInfo {
  const PtpIpObjectInfo({
    required this.storageId,
    required this.format,
    required this.protection,
    required this.size,
    required this.thumbSize,
    required this.parentHandle,
    required this.associationType,
    required this.filename,
    required this.captureDate,
    required this.modificationDate,
  });

  final int storageId;
  final int format;
  final int protection;
  final int size;
  final int thumbSize;
  final int parentHandle;
  final int associationType;
  final String filename;
  final String captureDate;
  final String modificationDate;

  String get extension {
    final dot = filename.lastIndexOf('.');
    if (dot <= 0 || dot == filename.length - 1) return '';
    return filename.substring(dot + 1).toLowerCase();
  }

  bool get isRaw => extension == 'nef' || extension == 'nrw';

  /// Nikon folders are PTP associations; their children must be requested with
  /// the folder handle as the third GetObjectHandles parameter.
  bool get isAssociation => format == 0x3001 || associationType != 0;

  bool get isImage {
    switch (extension) {
      case 'jpg':
      case 'jpeg':
      case 'nef':
      case 'nrw':
      case 'heif':
      case 'hif':
      case 'tif':
      case 'tiff':
        return true;
      default:
        return false;
    }
  }

  String get mimeType {
    switch (extension) {
      case 'nef':
      case 'nrw':
        return 'image/x-nikon-nef';
      case 'heif':
      case 'hif':
        return 'image/heic';
      case 'tif':
      case 'tiff':
        return 'image/tiff';
      default:
        return 'image/jpeg';
    }
  }

  DateTime? get capturedAt => parsePtpDate(captureDate);

  /// A stable date token for the album's existing date grouping.
  String? get dateToken {
    final date = capturedAt;
    if (date == null) return null;
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }
}

PtpIpObjectInfo parsePtpIpObjectInfo(Uint8List data) {
  final cursor = PtpIpCursor(data);
  final storageId = cursor.u32();
  final format = cursor.u16();
  final protection = cursor.u16();
  final size = cursor.u32();
  cursor.u16(); // thumb format
  final thumbSize = cursor.u32();
  cursor.u32(); // thumb width
  cursor.u32(); // thumb height
  cursor.u32(); // image width
  cursor.u32(); // image height
  cursor.u32(); // bit depth
  final parentHandle = cursor.u32();
  final associationType = cursor.u16();
  cursor.u32(); // association description
  cursor.u32(); // sequence number
  final filename = cursor.ptpString();
  final captureDate = cursor.ptpString();
  final modificationDate = cursor.ptpString();
  cursor.ptpString(); // keywords
  return PtpIpObjectInfo(
    storageId: storageId,
    format: format,
    protection: protection,
    size: size,
    thumbSize: thumbSize,
    parentHandle: parentHandle,
    associationType: associationType,
    filename: filename,
    captureDate: captureDate,
    modificationDate: modificationDate,
  );
}

/// Parses the `YYYYMMDDTHHMMSS` and ISO-like dates Nikon returns.
DateTime? parsePtpDate(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final digits = text.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length >= 14) {
    final year = int.tryParse(digits.substring(0, 4));
    final month = int.tryParse(digits.substring(4, 6));
    final day = int.tryParse(digits.substring(6, 8));
    final hour = int.tryParse(digits.substring(8, 10));
    final minute = int.tryParse(digits.substring(10, 12));
    final second = int.tryParse(digits.substring(12, 14));
    if (year != null &&
        month != null &&
        day != null &&
        hour != null &&
        minute != null &&
        second != null) {
      final date = DateTime(year, month, day, hour, minute, second);
      if (date.year == year && date.month == month && date.day == day) {
        return date;
      }
    }
  }
  return DateTime.tryParse(text);
}

class PtpIpStorageInfo {
  const PtpIpStorageInfo({
    required this.id,
    required this.description,
    required this.volumeLabel,
    required this.maxCapacity,
    required this.freeSpace,
  });

  final int id;
  final String description;
  final String volumeLabel;
  final int maxCapacity;
  final int freeSpace;

  String get title {
    if (description.trim().isNotEmpty) return description.trim();
    if (volumeLabel.trim().isNotEmpty) return volumeLabel.trim();
    return '相机存储卡';
  }
}

PtpIpStorageInfo parsePtpIpStorageInfo(int id, Uint8List data) {
  final cursor = PtpIpCursor(data);
  cursor.u16(); // storage type
  cursor.u16(); // filesystem type
  cursor.u16(); // access capability
  final maxCapacity = cursor.u64();
  final freeSpace = cursor.u64();
  cursor.u32(); // free space in images
  final description = cursor.ptpString();
  final volumeLabel = cursor.ptpString();
  return PtpIpStorageInfo(
    id: id,
    description: description,
    volumeLabel: volumeLabel,
    maxCapacity: maxCapacity,
    freeSpace: freeSpace,
  );
}

List<int> parseU32Array(Uint8List data) {
  if (data.length < 4) return const [];
  final count = readU32(data, 0);
  final values = <int>[];
  var offset = 4;
  for (var i = 0; i < count && offset + 4 <= data.length; i++) {
    values.add(readU32(data, offset));
    offset += 4;
  }
  return values;
}

/// One row of Nikon's gallery index (`0x9434`).
///
/// The index carries only what a transfer needs: the object handle, its size,
/// and the file name. Capture dates and thumbnails are not part of it, which is
/// why an indexed album sorts by handle (newest last) instead of by date.
class PtpIpIndexEntry {
  const PtpIpIndexEntry({
    required this.handle,
    required this.size,
    required this.name,
  });

  final int handle;
  final int size;
  final String name;

  @override
  String toString() =>
      '$name  ${(size / 1024 / 1024).toStringAsFixed(2)} MB  #$handle';
}

/// Parses the payload of `0x9434`.
///
/// Layout, as seen in SnapBridge traffic: a u32 preamble, a u32 object
/// count, then per object `[handle u32][size u32][name][secondary name]`. Each
/// name is a u8 length **without** the NUL followed by `length + 1` UTF-16LE
/// code units, which is not the standard PTP string encoding.
///
/// Bounds are checked per entry, so a truncated or unexpected reply yields a
/// [PtpIpException] instead of reading past the buffer.
List<PtpIpIndexEntry> parsePtpIpObjectIndex(Uint8List data) {
  if (data.length < 12) {
    throw PtpIpException('尼康图库索引过短：${data.length} 字节');
  }
  final count = readU32(data, 4);
  if (count > 1000000) {
    throw PtpIpException('尼康图库索引数量异常：$count');
  }
  var offset = 8;

  String readName() {
    if (offset >= data.length) {
      throw const PtpIpException('尼康图库索引字符串越界');
    }
    final length = data[offset++];
    // The length byte counts characters without the terminating NUL, unlike a
    // standard PTP string, so one extra unit has to be consumed.
    final units = length == 0 ? 0 : length + 1;
    final start = offset;
    final end = start + units * 2;
    if (end > data.length) {
      throw const PtpIpException('尼康图库索引字符串越界');
    }
    final buffer = StringBuffer();
    for (var index = 0; index < units; index++) {
      final unit = readU16(data, start + index * 2);
      if (unit == 0) break;
      buffer.writeCharCode(unit);
    }
    // Jump to the declared end even when a NUL appeared early; the next field
    // starts there, not after the NUL.
    offset = end;
    return buffer.toString();
  }

  final entries = <PtpIpIndexEntry>[];
  for (var index = 0; index < count; index++) {
    if (offset + 8 > data.length) {
      throw PtpIpException('尼康图库索引过早结束：$index / $count');
    }
    final handle = readU32(data, offset);
    offset += 4;
    final size = readU32(data, offset);
    offset += 4;
    final name = readName();
    // A secondary name follows every entry; it is not needed and may be absent
    // on the last row of some firmware builds.
    if (offset < data.length) readName();
    entries.add(PtpIpIndexEntry(handle: handle, size: size, name: name));
  }
  return entries;
}

/// Raised when the caller cancels between PTP partial-object chunks.
class PtpIpCanceledException extends PtpIpException {
  const PtpIpCanceledException() : super('下载已取消');
}
