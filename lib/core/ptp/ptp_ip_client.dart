import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../camera/camera_client.dart';
import '../dlna/dd.dart';
import '../dlna/models.dart';
import 'ptp_ip.dart';
import 'ptp_registry.dart';

/// A [CameraClient] backed by Nikon's PTP/IP transport.
///
/// The album layer still consumes [DlnaObject] values. Nikon objects are mapped
/// to that shape with `ptp://thumb/<handle>` and `ptp://object/<handle>` URLs;
/// the thumbnail and download layers dispatch on those URLs instead of making an
/// HTTP request to the camera.
///
/// The wire behaviour follows real-device traces (verified on a Z 30), not the PTP/IP
/// text book:
///
/// * enumeration prefers Nikon's gallery index (`0x9434`), because a SnapBridge
///   body answers `GetObjectInfo` with 0x2001 and no data at all;
/// * objects are read with `GetPartialObject` (`0x101B`, three parameters) and
///   fall back to Nikon's chunked read (`0x9431`) when the body refuses;
/// * an idle session is kept alive by a `GetStorageIDs` ping, but the ping is
///   suspended while an object is being read - the body answers an unrelated
///   operation in the middle of an object read by going silent for good.
class PtpIpClient implements CameraClient, PtpMediaSource, PtpSessionControl {
  PtpIpClient(Uri endpoint)
    : host = endpoint.host,
      port = endpoint.hasPort && endpoint.port > 0 ? endpoint.port : 15740;

  final String host;
  final int port;

  final PtpIpSession _session = PtpIpSession();
  List<DlnaObject>? _storageContainers;
  final Map<String, List<DlnaObject>> _objectsByStorage = {};

  /// Synthetic album container for the camera-wide gallery index.
  ///
  /// Nikon's index is one call for the whole camera, not one per storage slot,
  /// so the album shows a single card container while the index is available.
  /// Presenting one container per slot would repeat every photo once per card.
  static const String indexContainerId = 'index:card';

  /// Safety cap for one index reply. A 5 000-object card is already far beyond
  /// what one album session scrolls through, while the list itself is cheap:
  /// thumbnails are fetched lazily as tiles are built.
  static const int maxIndexedObjects = 5000;
  List<PtpIpIndexEntry>? _indexEntries;
  bool _indexAttempted = false;

  /// Set by the user's disconnect. A running transfer must not silently bring
  /// the camera back after that.
  bool _closedByUser = false;

  @override
  Future<DeviceDescription> connect() async {
    _closedByUser = false;
    final cameraName = await _session.connect(host, port);
    final description = DeviceDescription(
      friendlyName: cameraName,
      udn: 'ptp://$host:$port',
      manufacturer: 'Nikon',
      modelName: cameraName,
      modelNumber: '',
      serialNumber: '',
      deviceType: 'urn:schemas-upnp-org:device:Basic:1',
      extra: const <String, String>{'transport': 'ptpip', 'port': '15740'},
      services: const <DdService>[],
    );
    PtpRegistry.activate(this);
    return description;
  }

  @override
  Future<List<DlnaObject>> browseAll(String objectId, {int limit = 500}) async {
    if (objectId.isEmpty || objectId == '0') {
      return _storages();
    }
    if (objectId == indexContainerId) {
      // The index is one call for the whole camera, so there is no second page
      // to fetch later; returning a single page would hide every photo older
      // than the page size. The safety cap only guards against absurd payloads.
      return _indexedObjects();
    }
    if (objectId.startsWith('storage:')) {
      return _objectsForStorage(objectId, limit);
    }
    return const <DlnaObject>[];
  }

  @override
  Future<void> ping() => _session.probe();

  /// Drops the storage/object caches so a pull-to-refresh sees new captures.
  void invalidate() {
    _storageContainers = null;
    _objectsByStorage.clear();
    _indexEntries = null;
    _indexAttempted = false;
  }

  @override
  void close() {
    _closedByUser = true;
    PtpRegistry.deactivate(this);
    unawaited(_session.close());
  }

  @override
  Future<bool> recover() async {
    if (_closedByUser) return false;
    try {
      await _session.reconnect();
      // Handles are stable across a reconnect on the same card, but the
      // storages/objects caches are not: caches survive a socket loss only in
      // name, so the album re-enumerates after a recovery.
      invalidate();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<DlnaObject>> _storages() async {
    final cached = _storageContainers;
    if (cached != null) return cached;
    if (await _loadIndex()) {
      _storageContainers = <DlnaObject>[
        const DlnaObject(
          kind: 'container',
          id: indexContainerId,
          parentId: '0',
          title: '相机存储卡',
          objectClass: 'object.container.storageFolder',
          childCount: null,
          res: <DlnaRes>[],
        ),
      ];
      return _storageContainers!;
    }
    final ids = await _session.getStorageIds();
    final containers = <DlnaObject>[];
    for (var index = 0; index < ids.length; index++) {
      final id = ids[index];
      PtpIpStorageInfo? info;
      try {
        info = await _session.getStorageInfo(id);
      } catch (_) {
        // A camera may reject GetStorageInfo for an empty slot; the storage ID
        // is still usable for GetObjectHandles.
      }
      final title = info?.title ?? '相机存储卡 ${index + 1}';
      containers.add(
        DlnaObject(
          kind: 'container',
          id: 'storage:${_hex32(id)}',
          parentId: '0',
          title: title,
          objectClass: 'object.container.storageFolder',
          childCount: null,
          res: const <DlnaRes>[],
        ),
      );
    }
    _storageContainers = List<DlnaObject>.unmodifiable(containers);
    return _storageContainers!;
  }

  Future<List<DlnaObject>> _objectsForStorage(
    String objectId,
    int limit,
  ) async {
    final cached = _objectsByStorage[objectId];
    if (cached != null) return cached.take(limit).toList(growable: false);

    final storageId = _parseStorageId(objectId);
    List<int> handles;
    try {
      handles = await _session.getObjectHandles(storageId);
    } catch (_) {
      // Some responders reject UINT32_MAX and use 0 for the storage root.
      handles = await _session.getObjectHandles(storageId, parentHandle: 0);
    }
    if (handles.isEmpty) {
      handles = await _session.getObjectHandles(storageId, parentHandle: 0);
    }

    final items = <DlnaObject>[];
    final pending = <int>[...handles.reversed];
    final visited = <int>{};
    final maxInspected = max(limit * 6, 2000);
    var inspected = 0;

    // Nikon stores photos inside DCIM/<folder> associations. Start with the
    // storage root and append children until the page budget is exhausted;
    // treating the first response as a flat photo list returns no images.
    for (
      var index = 0;
      index < pending.length && inspected < maxInspected;
      index++
    ) {
      final handle = pending[index];
      if (!visited.add(handle)) continue;
      inspected++;
      final PtpIpObjectInfo info;
      try {
        info = await _session.getObjectInfo(handle);
      } catch (_) {
        continue;
      }
      if (info.isAssociation) {
        try {
          final children = await _session.getObjectHandles(
            storageId,
            parentHandle: handle,
          );
          pending.addAll(
            children.reversed.where((child) => !visited.contains(child)),
          );
        } catch (_) {
          // A single unreadable folder must not hide the rest of the card.
        }
        continue;
      }
      if (!info.isImage) continue;
      items.add(_toDlnaObject(handle, storageId, info));
      if (items.length >= limit + 100) break;
    }

    items.sort((a, b) {
      final aDate = a.dateText ?? '';
      final bDate = b.dateText ?? '';
      final byDate = bDate.compareTo(aDate);
      if (byDate != 0) return byDate;
      return b.title.toLowerCase().compareTo(a.title.toLowerCase());
    });
    final result = List<DlnaObject>.unmodifiable(items);
    _objectsByStorage[objectId] = result;
    return result.take(limit).toList(growable: false);
  }

  /// Fetches Nikon's one-shot gallery index once per connection.
  ///
  /// This is the primary enumeration: one operation for the whole camera, and
  /// the only one that works in SnapBridge mode (there `GetObjectInfo` answers
  /// 0x2001 with no data phase, so a per-object walk yields nothing). A body
  /// without the vendor operation returns false and the caller keeps the
  /// storage-by-storage walk.
  Future<bool> _loadIndex() async {
    if (_indexAttempted) return _indexEntries != null;
    _indexAttempted = true;
    try {
      final entries = await _session.nikonObjectIndex();
      if (entries.isEmpty) return false;
      // A firmware whose index layout differs can still return the right entry
      // count with garbage names. Requiring one dotted name distinguishes
      // "parsed" from "misaligned" without rejecting a card that only holds
      // videos.
      if (!entries.any((entry) => entry.name.contains('.'))) {
        PtpIpSession.trace('index', '图库索引没有可识别的文件名，改用遍历');
        return false;
      }
      _indexEntries = entries;
      return true;
    } on PtpIpResponseException catch (error) {
      PtpIpSession.trace(
        'index',
        '图库索引不可用（0x${error.code.toRadixString(16)}），改用遍历',
      );
      return false;
    } on PtpIpException {
      // Parsing or transport failures drop the index but never the album: the
      // walk is still a valid fallback when the session survived.
      return false;
    }
  }

  Future<List<DlnaObject>> _indexedObjects() async {
    final cached = _objectsByStorage[indexContainerId];
    if (cached != null) return cached;
    final entries = _indexEntries;
    if (entries == null) return const <DlnaObject>[];
    final images = entries.where((entry) => _isImageName(entry.name)).toList()
      ..sort((a, b) => b.handle.compareTo(a.handle));
    final capped = images.length > maxIndexedObjects
        ? images.sublist(0, maxIndexedObjects)
        : images;
    final objects = <DlnaObject>[
      for (final entry in capped) _objectFromIndex(entry),
    ];
    final result = List<DlnaObject>.unmodifiable(objects);
    _objectsByStorage[indexContainerId] = result;
    return result;
  }

  DlnaObject _objectFromIndex(PtpIpIndexEntry entry) {
    final name = entry.name;
    return DlnaObject(
      kind: 'item',
      id: 'ptp:${_hex32(entry.handle)}',
      parentId: indexContainerId,
      title: name,
      objectClass: _isRawName(name)
          ? 'object.item.imageItem.raw'
          : 'object.item.imageItem.photo',
      childCount: null,
      res: <DlnaRes>[
        DlnaRes(
          url: 'ptp://thumb/${entry.handle}',
          protocolInfo: 'ptp-get:*:image/jpeg:DLNA.ORG_PN=JPEG_SM',
        ),
        DlnaRes(
          url: 'ptp://object/${entry.handle}',
          protocolInfo: 'ptp-get:*:${_mimeTypeFor(name)}:*',
          size: entry.size > 0 ? entry.size : null,
        ),
      ],
      dateText: null,
    );
  }

  DlnaObject _toDlnaObject(int handle, int storageId, PtpIpObjectInfo info) {
    final objectUrl = 'ptp://object/$handle';
    final thumbUrl = 'ptp://thumb/$handle';
    return DlnaObject(
      kind: 'item',
      id: 'ptp:${_hex32(handle)}',
      parentId: 'storage:${_hex32(storageId)}',
      title: info.filename.isEmpty
          ? 'DSC_${_hex32(handle)}.JPG'
          : info.filename,
      objectClass: info.isRaw
          ? 'object.item.imageItem.raw'
          : 'object.item.imageItem.photo',
      childCount: null,
      res: <DlnaRes>[
        DlnaRes(
          url: thumbUrl,
          protocolInfo: 'ptp-get:*:image/jpeg:DLNA.ORG_PN=JPEG_SM',
          size: info.thumbSize > 0 ? info.thumbSize : null,
        ),
        DlnaRes(
          url: objectUrl,
          protocolInfo: 'ptp-get:*:${info.mimeType}:*',
          size: info.size > 0 ? info.size : null,
        ),
      ],
      dateText: info.dateToken,
    );
  }

  static bool _isRawName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.nef') || lower.endsWith('.nrw');
  }

  static bool _isImageName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.nef') ||
        lower.endsWith('.nrw') ||
        lower.endsWith('.heif') ||
        lower.endsWith('.hif') ||
        lower.endsWith('.tif') ||
        lower.endsWith('.tiff');
  }

  static String _mimeTypeFor(String name) {
    final lower = name.toLowerCase();
    if (_isRawName(lower)) return 'image/x-nikon-nef';
    if (lower.endsWith('.heif') || lower.endsWith('.hif')) return 'image/heic';
    if (lower.endsWith('.tif') || lower.endsWith('.tiff')) return 'image/tiff';
    return 'image/jpeg';
  }

  int _parseStorageId(String objectId) {
    final raw = objectId.substring('storage:'.length);
    return int.tryParse(raw.replaceFirst('0x', ''), radix: 16) ?? 0;
  }

  static String _hex32(int value) =>
      '0x${value.toRadixString(16).padLeft(8, '0').toUpperCase()}';

  @override
  Future<Uint8List> fetchThumbnail(int handle) => _session.getThumb(handle);

  @override
  Future<Uint8List> fetchObjectBytes(int handle, {int? maxBytes}) {
    return _session.getObjectBytes(
      handle,
      maxBytes: maxBytes ?? 32 * 1024 * 1024,
    );
  }

  @override
  Future<void> downloadObject(
    int handle,
    String filePath, {
    int? size,
    int startOffset = 0,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCanceled,
  }) {
    return _session.downloadObject(
      handle,
      filePath,
      size: size,
      startOffset: startOffset,
      onProgress: onProgress,
      isCanceled: isCanceled,
    );
  }
}

/// The socket-level PTP/IP session.
///
/// Command transactions are serialized. The event socket has exactly one
/// reader; it answers camera probes and completes the client's probe wait.
/// Object reads run exclusively: thumbnail and metadata requests wait until the
/// running transfer finishes, because a Nikon body treats an unrelated
/// operation in the middle of an object read as a fatal protocol violation.
class PtpIpSession {
  Socket? _command;
  Socket? _event;
  PtpIpPacketReader? _commandReader;
  PtpIpPacketReader? _eventReader;
  Future<void>? _eventLoop;
  final _AsyncLock _commandLock = _AsyncLock();
  Completer<void>? _probeCompleter;
  Object? _eventError;
  bool _closed = false;
  bool _sessionOpen = false;
  int _transactionId = 1;

  String? _host;
  int? _port;
  String _friendlyName = 'Relay';
  List<int>? _guid;

  Timer? _keepAliveTimer;
  bool _keepAliveBusy = false;
  DateTime _lastActivity = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _closing;
  bool _exclusive = false;
  final List<Completer<void>> _idleWaiters = <Completer<void>>[];

  /// Whether the Nikon 0x9431 chunked read has taken over from 0x101B.
  bool _useNikonRead = false;

  /// Set once both partial-read operations were refused.
  ///
  /// Old bodies only serve `GetObject`; remembering that avoids sending two
  /// doomed operations per file, and every rejected operation is one more
  /// chance for the body to go silent.
  bool _noPartialReads = false;

  static final Object _exclusiveZoneKey = Object();

  /// Receives transport-level tracing. Set by diagnostics code when needed.
  static void Function(String tag, String message)? tracer;

  static void trace(String tag, String message) => tracer?.call(tag, message);

  static const Duration _handshakeTimeout = Duration(seconds: 12);
  static const Duration _commandTimeout = Duration(seconds: 12);
  static const Duration _dataTimeout = Duration(seconds: 90);
  static const Duration _objectTimeout = Duration(minutes: 3);
  static const Duration _keepAliveInterval = Duration(seconds: 15);

  /// Bytes requested per partial read.
  ///
  /// A Z 30 measured about 3.3 MB/s with 1 MiB slices; 64 KiB
  /// slices wasted the round trip and 4 MiB slices risk a slow body filling the
  /// receive window on weak Wi-Fi.
  static const int objectChunkBytes = 1024 * 1024;

  /// Socket receive buffer.
  ///
  /// Without this the camera's send window closes part way through a
  /// multi-megabyte object and it simply stops sending, which is
  /// indistinguishable from a hung request.
  static const int _receiveBufferBytes = 4 * 1024 * 1024;

  bool get isConnected =>
      !_closed && _command != null && _event != null && _eventError == null;

  Future<String> connect(
    String host,
    int port, {
    String friendlyName = 'Relay',
    List<int>? guid,
  }) async {
    if (host.trim().isEmpty) throw const PtpIpException('相机 IP 地址为空');
    _closed = false;
    _eventError = null;
    _transactionId = 1;
    _sessionOpen = false;
    // _useNikonRead stays sticky across a reconnect: the same body that
    // refused 0x101B before the drop will refuse it again, and one rejected
    // operation is enough to lose the session on some firmware.
    _host = host;
    _port = port;
    _friendlyName = friendlyName;
    _guid = guid ?? _randomGuid();
    try {
      final command = await Socket.connect(
        host,
        port,
        timeout: _handshakeTimeout,
      );
      command.setOption(SocketOption.tcpNoDelay, true);
      _applyReceiveBuffer(command);
      _command = command;
      _commandReader = PtpIpPacketReader(
        StreamIterator<Uint8List>(command),
        label: 'PTP/IP command',
      );

      // PTP/IP Init Command Request: a 16-byte GUID, the initiator name as a
      // length-prefixed UTF-16 string, then the protocol version. The length
      // byte is easy to miss - without it the camera parses the first UTF-16
      // unit as the name length and the rest of the handshake is garbage.
      final nameUnits = _utf16(friendlyName);
      final initPayload = <int>[
        ..._guid!,
        nameUnits.length ~/ 2,
        ...nameUnits,
        ..._u32Bytes(0x00010000),
      ];
      await _send(command, PtpIpType.initCommandRequest, initPayload);
      final ack = await _readWithTimeout(
        _commandReader!,
        _handshakeTimeout,
        '等待 PTP/IP 握手',
      );
      if (ack.type != PtpIpType.initCommandAck || ack.payload.length < 4) {
        throw const PtpIpException('相机返回了无效的 PTP/IP 握手响应');
      }
      final connectionNumber = readU32(ack.payload, 0);
      final cameraName = ack.payload.length > 20
          ? _decodeCameraName(ack.payload, 20)
          : 'PTP/IP Camera';

      final event = await Socket.connect(
        host,
        port,
        timeout: _handshakeTimeout,
      );
      event.setOption(SocketOption.tcpNoDelay, true);
      _event = event;
      _eventReader = PtpIpPacketReader(
        StreamIterator<Uint8List>(event),
        label: 'PTP/IP event',
      );
      await _send(
        event,
        PtpIpType.initEventRequest,
        _u32Bytes(connectionNumber),
      );
      final eventAck = await _readWithTimeout(
        _eventReader!,
        _handshakeTimeout,
        '等待 PTP/IP 事件握手',
      );
      if (eventAck.type != PtpIpType.initEventAck) {
        throw const PtpIpException('相机拒绝了 PTP/IP 事件通道');
      }

      // The event reader has to be running before OpenSession: a Z body sends a
      // probe as soon as the session is open and a client that does not answer
      // leaves the handshake half done.
      _eventLoop = _runEventLoop();
      await _openSession();
      startKeepAlive();
      trace('ptp', '会话已建立：$host:$port');
      return cameraName.trim().isEmpty ? 'PTP/IP Camera' : cameraName.trim();
    } catch (error) {
      trace('ptp', '连接失败：$error');
      await close();
      if (error is PtpIpException) rethrow;
      if (error is SocketException) {
        throw PtpIpConnectionException(
          '无法连接相机 PTP/IP（$host:$port）：${error.message}',
        );
      }
      throw PtpIpConnectionException('PTP/IP 连接失败：$error');
    }
  }

  /// Drops the socket and establishes a fresh session.
  ///
  /// A body that stopped serving an object read leaves unread packets on the
  /// stream, so only a new socket guarantees a clean protocol state. The body
  /// needs about two seconds to release the previous session.
  Future<void> reconnect() async {
    final host = _host;
    final port = _port;
    if (host == null || port == null) {
      throw const PtpIpConnectionException('PTP/IP 尚未连接');
    }
    _stopKeepAlive();
    await close();
    Object? lastError;
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        await Future<void>.delayed(const Duration(seconds: 2));
        await connect(host, port, friendlyName: _friendlyName, guid: _guid);
        trace('session', '重连成功（第 $attempt 次）');
        return;
      } catch (error) {
        lastError = error;
        trace('session', '重连失败（第 $attempt 次）：$error');
      }
    }
    throw PtpIpConnectionException('无法重新连接相机：$lastError');
  }

  Future<void> _openSession() async {
    await _commandLock.synchronized(() async {
      // OpenSession has no data phase (DataPhaseInfo 0) and always uses
      // transaction 0; the next transaction starts at 1.
      await _sendRequest(
        opcode: PtpIpOperation.openSession,
        transaction: 0,
        params: const <int>[1],
        dataPhase: 0,
      );
      final response = await _readWithTimeout(
        _commandReader!,
        _commandTimeout,
        '等待 OpenSession',
      );
      _checkResponse(response, 0, expectOk: true);
    });
    _transactionId = 1;
    _sessionOpen = true;
  }

  Future<void> _runEventLoop() async {
    final reader = _eventReader;
    if (reader == null) return;
    try {
      while (!_closed) {
        final packet = await reader.readPacket();
        switch (packet.type) {
          case PtpIpType.probeRequest:
            final event = _event;
            if (event != null) {
              await _send(event, PtpIpType.probeResponse, const <int>[]);
            }
            break;
          case PtpIpType.probeResponse:
            final completer = _probeCompleter;
            _probeCompleter = null;
            if (completer != null && !completer.isCompleted) {
              completer.complete();
            }
            break;
          case PtpIpType.event:
            // ObjectAdded/DevicePropChanged are not required for the first
            // transfer milestone; the album re-enumerates explicitly.
            break;
        }
      }
    } catch (error) {
      if (_closed) return;
      _eventError = error;
      final completer = _probeCompleter;
      _probeCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(
          const PtpIpConnectionException('PTP/IP 事件通道已断开'),
        );
      }
    }
  }

  Future<void> probe({Duration timeout = const Duration(seconds: 3)}) async {
    final event = _event;
    final error = _eventError;
    if (event == null || _closed) {
      throw const PtpIpConnectionException('PTP/IP 尚未连接');
    }
    if (error != null) {
      throw const PtpIpConnectionException('PTP/IP 事件通道已断开');
    }
    final completer = Completer<void>();
    _probeCompleter = completer;
    try {
      await _send(event, PtpIpType.probeRequest, const <int>[]);
      await completer.future.timeout(timeout);
    } on TimeoutException {
      throw const PtpIpConnectionException('PTP/IP 心跳超时');
    } finally {
      if (identical(_probeCompleter, completer)) _probeCompleter = null;
    }
  }

  Future<List<int>> getStorageIds() async {
    final data = await dataRequest(PtpIpOperation.getStorageIds, const <int>[]);
    return parseU32Array(data);
  }

  Future<PtpIpStorageInfo> getStorageInfo(int storageId) async {
    final data = await dataRequest(PtpIpOperation.getStorageInfo, <int>[
      storageId,
    ]);
    return parsePtpIpStorageInfo(storageId, data);
  }

  Future<List<int>> getObjectHandles(
    int storageId, {
    int parentHandle = 0xffffffff,
  }) async {
    final data = await dataRequest(PtpIpOperation.getObjectHandles, <int>[
      storageId,
      0,
      parentHandle,
    ]);
    return parseU32Array(data);
  }

  Future<PtpIpObjectInfo> getObjectInfo(int handle) async {
    final data = await dataRequest(PtpIpOperation.getObjectInfo, <int>[handle]);
    return parsePtpIpObjectInfo(data);
  }

  Future<Uint8List> getThumb(int handle) {
    return dataRequest(PtpIpOperation.getThumb, <int>[
      handle,
    ], maxBytes: 8 * 1024 * 1024);
  }

  /// `GetPartialObject` (0x101B): object handle, **32-bit** offset, length.
  ///
  /// Nikon bodies accept three parameters here (a whole Z 30 card reads fine
  /// with them). An earlier revision sent four - the offset split into low
  /// and high words - which the camera rejects before sending any data.
  Future<Uint8List> getPartialObject(int handle, int offset, int maxBytes) {
    return dataRequest(
      PtpIpOperation.getPartialObject,
      <int>[handle, offset & 0xffffffff, maxBytes],
      maxBytes: maxBytes + 4096,
      timeout: _dataTimeout,
    );
  }

  /// Nikon's own chunked read (0x9431), used when `0x101B` is refused.
  ///
  /// Five 32-bit words: handle, offset low, offset high, length, 0. The 64-bit
  /// offset means a file larger than 4 GiB still addresses correctly.
  Future<Uint8List> readPartialNikon(int handle, int offset, int maxBytes) {
    final low = offset & 0xffffffff;
    final high = (offset >> 32) & 0xffffffff;
    return dataRequest(
      PtpIpOperation.nikonPartialRead,
      <int>[handle, low, high, maxBytes, 0],
      maxBytes: maxBytes + 4096,
      timeout: _dataTimeout,
    );
  }

  /// Reads one slice with the first read method that this body accepts.
  ///
  /// Starts with the standard `0x101B` and switches to `0x9431` when the body
  /// answers 0x200F, remembering the choice for the rest of the session.
  Future<Uint8List> readObjectChunk(int handle, int offset, int want) async {
    if (_useNikonRead) {
      try {
        return await readPartialNikon(handle, offset, want);
      } on PtpIpResponseException catch (error) {
        if (!error.partialReadUnavailable) rethrow;
        _useNikonRead = false;
        trace(
          'chunk',
          '0x9431 被拒（0x${error.code.toRadixString(16)}），回退 0x101B',
        );
      }
    }
    if (offset > 0xffffffff) {
      // A 32-bit offset cannot address this slice; the vendor read can.
      _useNikonRead = true;
      return readPartialNikon(handle, offset, want);
    }
    try {
      return await getPartialObject(handle, offset, want);
    } on PtpIpResponseException catch (error) {
      if (error.partialReadUnavailable) {
        _useNikonRead = true;
        trace(
          'chunk',
          '0x101B 不可用（0x${error.code.toRadixString(16)}），改用 0x9431',
        );
        return readPartialNikon(handle, offset, want);
      }
      rethrow;
    }
  }

  /// Nikon's gallery index, one operation for the whole card.
  Future<List<PtpIpIndexEntry>> nikonObjectIndex() async {
    // The native session handle goes here; 1 is the session id
    // this client opened with.
    final data = await dataRequest(
      PtpIpOperation.nikonObjectIndex,
      const <int>[1, 0, 0],
      maxBytes: 32 * 1024 * 1024,
      timeout: _dataTimeout,
    );
    return parsePtpIpObjectIndex(data);
  }

  Future<Uint8List> getObjectBytes(int handle, {required int maxBytes}) async {
    if (!_noPartialReads) {
      final builder = BytesBuilder(copy: false);
      var offset = 0;
      while (offset < maxBytes) {
        final Uint8List chunk;
        try {
          chunk = await readObjectChunk(
            handle,
            offset,
            min(objectChunkBytes, maxBytes - offset),
          );
        } on PtpIpResponseException catch (error) {
          if (!error.partialReadUnavailable) rethrow;
          _noPartialReads = true;
          break;
        }
        if (chunk.isEmpty) break;
        builder.add(chunk);
        offset += chunk.length;
      }
      if (offset > 0) return builder.takeBytes();
    }
    return dataRequest(
      PtpIpOperation.getObject,
      <int>[handle],
      maxBytes: maxBytes,
      timeout: _dataTimeout,
    );
  }

  /// Downloads one object, resuming at [startOffset] of [filePath].
  ///
  /// The partial file is left in place on any failure so the next attempt can
  /// continue; the caller owns its lifecycle. Object reads run exclusively, so
  /// a thumbnail request from the grid cannot land between two chunks.
  Future<void> downloadObject(
    int handle,
    String filePath, {
    int? size,
    int startOffset = 0,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCanceled,
  }) async {
    final total = size ?? (await getObjectInfo(handle)).size;
    if (total <= 0) {
      throw const PtpIpException('相机没有返回文件大小');
    }
    final file = File(filePath);
    await file.parent.create(recursive: true);
    // FileMode.write truncates, which would delete the `.part` prefix this call
    // is supposed to resume. Append mode keeps the existing bytes; the position
    // is then clamped to the real length so nothing is written past a gap.
    final raf = await file.open(mode: FileMode.append);
    var offset = startOffset;
    if (offset < 0) offset = 0;
    if (offset > total) offset = total;
    final existing = await raf.length();
    if (offset > existing) offset = existing;
    if (offset < existing) {
      // A stale prefix that does not match the requested resume point is cut
      // back instead of being overwritten from the middle.
      await raf.truncate(offset);
    }
    await raf.setPosition(offset);
    onProgress?.call(offset, total);

    var usePartial = !_noPartialReads;
    try {
      await runExclusive(() async {
        while (offset < total) {
          if (isCanceled?.call() ?? false) {
            throw const PtpIpCanceledException();
          }
          if (usePartial) {
            try {
              final chunk = await readObjectChunk(
                handle,
                offset,
                min(objectChunkBytes, total - offset),
              );
              if (chunk.isEmpty) break;
              await raf.writeFrom(chunk);
              offset += chunk.length;
              onProgress?.call(offset, total);
              continue;
            } on PtpIpResponseException catch (error) {
              if (error.isDeviceBusy) {
                await _retryBusy(isCanceled: isCanceled);
                continue;
              }
              if (error.partialReadUnavailable) {
                // A whole-object read cannot skip ahead, so an interrupted
                // resume restarts from zero instead of appending the object to
                // its own prefix.
                usePartial = false;
                _noPartialReads = true;
                trace('chunk', '分块读取不可用，改用 GetObject');
                if (offset > 0) {
                  offset = 0;
                  await raf.truncate(0);
                  await raf.setPosition(0);
                  onProgress?.call(0, total);
                }
                continue;
              }
              rethrow;
            }
          }

          final code = await _dataIn(
            PtpIpOperation.getObject,
            <int>[handle],
            timeout: _objectTimeout,
            maxBytes: total + 1024,
            onData: (data) async {
              if (isCanceled?.call() ?? false) {
                throw const PtpIpCanceledException();
              }
              offset += data.length;
              if (offset > total) {
                throw const PtpIpException('相机返回的数据超过文件大小');
              }
              await raf.writeFrom(data);
              onProgress?.call(offset, total);
            },
          );
          if (code != PtpIpResponse.ok) {
            throw PtpIpResponseException(code);
          }
          break;
        }
      });
      await raf.flush();
      if (offset != total) {
        trace('chunk', '下载不完整：$offset / $total 字节');
        throw PtpIpException('下载不完整：$offset / $total 字节');
      }
    } on PtpIpCanceledException {
      // Cancelling a whole-object read leaves unread packets on the socket, so
      // the session is torn down; between partial chunks nothing is in flight
      // and the session stays usable.
      if (!usePartial) await close();
      rethrow;
    } finally {
      await raf.close();
    }
  }

  Future<void> _retryBusy({bool Function()? isCanceled}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    var delay = 300;
    while (DateTime.now().isBefore(deadline)) {
      if (isCanceled?.call() ?? false) {
        throw const PtpIpCanceledException();
      }
      await Future<void>.delayed(Duration(milliseconds: delay));
      delay = min(delay * 2, 4000);
    }
  }

  Future<int> commandRequest(int opcode, List<int> params, {int? transaction}) {
    return _commandLock.synchronized(() async {
      final tx = transaction ?? _nextTransaction();
      await _sendRequest(
        opcode: opcode,
        transaction: tx,
        params: params,
        dataPhase: 0,
      );
      final response = await _readWithTimeout(
        _commandReader!,
        _commandTimeout,
        '等待 PTP 响应',
      );
      return _checkResponse(response, tx);
    });
  }

  Future<Uint8List> dataRequest(
    int opcode,
    List<int> params, {
    int maxBytes = 32 * 1024 * 1024,
    Duration timeout = _commandTimeout,
  }) async {
    final builder = BytesBuilder(copy: false);
    final code = await _dataIn(
      opcode,
      params,
      timeout: timeout,
      maxBytes: maxBytes,
      onData: builder.add,
    );
    if (code != PtpIpResponse.ok) {
      throw PtpIpResponseException(code);
    }
    return builder.takeBytes();
  }

  Future<int> _dataIn(
    int opcode,
    List<int> params, {
    required FutureOr<void> Function(Uint8List data) onData,
    required int maxBytes,
    required Duration timeout,
  }) async {
    await _awaitIdle();
    return _commandLock.synchronized(() async {
      final tx = _nextTransaction();
      try {
        await _sendRequest(
          opcode: opcode,
          transaction: tx,
          params: params,
          // DataPhaseInfo 2 = data-in. The old value (1 = data-out) described
          // the wrong direction for every read this client makes.
          dataPhase: 2,
        );
        var received = 0;
        while (true) {
          final packet = await _readWithTimeout(
            _commandReader!,
            timeout,
            '等待 PTP 数据',
          );
          if (packet.type == PtpIpType.operationResponse) {
            final code = _checkResponse(packet, tx);
            // 0x2003 / 0x2004 / 0x201E mean the PTP session itself is gone.
            // The socket is still up but every later operation would fail, so
            // report a transport failure and let the caller rebuild.
            if (code == PtpIpResponse.sessionNotOpen ||
                code == PtpIpResponse.invalidTransactionId ||
                code == PtpIpResponse.sessionAlreadyOpen) {
              await close();
              throw PtpIpConnectionException(
                'PTP 会话失效（0x${code.toRadixString(16)}）',
              );
            }
            return code;
          }
          if (packet.type == PtpIpType.event) continue;
          if (packet.type == PtpIpType.startData) {
            if (packet.payload.length >= 4) {
              final startTx = readU32(packet.payload, 0);
              if (startTx != tx) {
                // Some bodies stamp the start packet with 0 instead of the
                // operation's transaction. The packet type is unambiguous, so
                // this is recorded but not treated as a desync; the response
                // transaction below is still enforced.
                trace('ptp', 'StartData 事务号 $startTx / $tx');
              }
            }
            // The u64 total is advisory: Nikon does not always report it
            // accurately, so the received byte count is what the caller checks.
            continue;
          }
          if (packet.type == PtpIpType.data ||
              packet.type == PtpIpType.endData ||
              // Nikon Z bodies also carry object data in type-12 packets.
              packet.type == PtpIpType.cancel) {
            final data = packet.payload.length > 4
                ? packet.payload.sublist(4)
                : Uint8List(0);
            received += data.length;
            if (received > maxBytes) {
              throw const PtpIpException('相机返回的数据超过安全上限');
            }
            if (data.isNotEmpty) await onData(data);
            continue;
          }
          throw PtpIpException('PTP 数据阶段收到未知包：${packet.type}');
        }
      } on PtpIpResponseException {
        // The camera answered the operation; the stream is still in step and
        // the caller decides whether to degrade or fail.
        rethrow;
      } on PtpIpCanceledException {
        rethrow;
      } on PtpIpConnectionException {
        rethrow;
      } on PtpIpException catch (error) {
        // Framing/parse failures leave unread packets behind: the session
        // cannot be reused, so it is reported as a transport failure.
        await close();
        throw PtpIpConnectionException(error.message);
      }
    });
  }

  Future<void> _sendRequest({
    required int opcode,
    required int transaction,
    required List<int> params,
    required int dataPhase,
  }) async {
    final payload = <int>[];
    writeU32(payload, dataPhase);
    writeU16(payload, opcode);
    writeU32(payload, transaction);
    for (final param in params) {
      writeU32(payload, param);
    }
    final command = _command;
    if (command == null) throw const PtpIpConnectionException('PTP/IP 尚未连接');
    await _send(command, PtpIpType.operationRequest, payload);
    _lastActivity = DateTime.now();
  }

  int _checkResponse(
    PtpIpPacket packet,
    int transaction, {
    bool expectOk = false,
  }) {
    if (packet.type != PtpIpType.operationResponse ||
        packet.payload.length < 6) {
      throw const PtpIpException('相机返回了无效的 PTP 响应');
    }
    final code = readU16(packet.payload, 0);
    final responseTx = readU32(packet.payload, 2);
    if (responseTx != transaction) {
      throw PtpIpException('PTP 事务不匹配：$responseTx / $transaction');
    }
    if (expectOk && code != PtpIpResponse.ok) {
      throw PtpIpResponseException(code);
    }
    return code;
  }

  int _nextTransaction() {
    final value = _transactionId;
    _transactionId = (_transactionId + 1) & 0xffffffff;
    if (_transactionId == 0) _transactionId = 1;
    return value;
  }

  Future<PtpIpPacket> _readWithTimeout(
    PtpIpPacketReader reader,
    Duration timeout,
    String label,
  ) {
    final future = reader.readPacket();
    // The timeout branch leaves the socket read pending; attach a no-op
    // handler so a later socket error is not reported as unhandled.
    unawaited(future.then<void>((_) {}, onError: (_) {}));
    return future.timeout(
      timeout,
      onTimeout: () {
        trace('ptp', '$label 超时（${timeout.inSeconds}s）');
        unawaited(close());
        throw PtpIpConnectionException('$label超时');
      },
    );
  }

  Future<void> _send(Socket socket, int type, List<int> payload) async {
    socket.add(buildPtpIpPacket(type, payload));
    // Bounded: a body that stops reading fills the send buffer and leaves
    // flush pending forever. The bound has to clear a whole object read, so it
    // is longer than a single chunk's round trip.
    await socket.flush().timeout(
      const Duration(seconds: 60),
      onTimeout: () => throw const PtpIpConnectionException('写入 PTP 请求超时'),
    );
  }

  /// Applies a 4 MiB receive buffer to the command socket.
  ///
  /// `dart:io` does not expose `SO_RCVBUF` by name; on Linux/Android
  /// `SOL_SOCKET = 1` and `SO_RCVBUF = 8`.
  void _applyReceiveBuffer(Socket socket) {
    try {
      socket.setRawOption(RawSocketOption.fromInt(1, 8, _receiveBufferSize));
    } catch (error) {
      trace('ptp', '设置接收缓冲区失败：$error');
    }
  }

  static const int _receiveBufferSize = _receiveBufferBytes;

  // ---------------------------------------------------------------- keepalive

  /// Pings the operation channel so the camera does not recycle an idle
  /// session.
  ///
  /// Nikon drops an unused session after roughly a minute (measured: ~57 s on a
  /// Z 30), which is shorter than a whole-card walk or a long album session.
  void startKeepAlive({Duration interval = _keepAliveInterval}) {
    _stopKeepAlive();
    _lastActivity = DateTime.now();
    _keepAliveBusy = false;
    _keepAliveTimer = Timer.periodic(
      interval,
      (_) => unawaited(_keepAliveTick(interval)),
    );
  }

  void _stopKeepAlive() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _keepAliveBusy = false;
  }

  Future<void> _keepAliveTick(Duration interval) async {
    if (_closed || _exclusive || !_sessionOpen || _keepAliveBusy) return;
    if (DateTime.now().difference(_lastActivity) < interval) return;
    _keepAliveBusy = true;
    try {
      await _commandLock.synchronized(() async {
        // Re-checked under the lock: a transfer may have started after the
        // check above, and a ping between two chunks is what kills the object
        // read.
        if (_closed || _exclusive || !_sessionOpen) return;
        try {
          final tx = _nextTransaction();
          await _sendRequest(
            opcode: PtpIpOperation.getStorageIds,
            transaction: tx,
            params: const <int>[],
            dataPhase: 2,
          );
          while (true) {
            final packet = await _readWithTimeout(
              _commandReader!,
              _commandTimeout,
              'PTP 保活',
            );
            if (packet.type == PtpIpType.operationResponse) break;
          }
          _lastActivity = DateTime.now();
        } catch (_) {
          // A failed ping is not reported here: the next real request surfaces
          // the error, or the connection watchdog reconnects.
        }
      });
    } finally {
      _keepAliveBusy = false;
    }
  }

  // -------------------------------------------------------------- exclusivity

  /// Runs [body] while every non-transfer operation waits.
  ///
  /// Called by [downloadObject]; nested operations (chunk reads, object info)
  /// are detected through a zone value, so they never wait on themselves.
  Future<T> runExclusive<T>(Future<T> Function() body) async {
    final wasActive = _exclusive;
    _exclusive = true;
    final zone = Zone.current.fork(
      zoneValues: <Object, Object>{_exclusiveZoneKey: true},
    );
    try {
      return await zone.run(body);
    } finally {
      if (!wasActive) {
        _exclusive = false;
        _releaseIdleWaiters();
      }
    }
  }

  bool get _insideExclusive => Zone.current[_exclusiveZoneKey] == true;

  Future<void> _awaitIdle() async {
    if (!_exclusive || _insideExclusive) return;
    final completer = Completer<void>();
    _idleWaiters.add(completer);
    await completer.future;
  }

  void _releaseIdleWaiters() {
    if (_idleWaiters.isEmpty) return;
    final waiters = List<Completer<void>>.of(_idleWaiters);
    _idleWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  /// Closes the sockets; concurrent and repeated calls share one teardown.
  ///
  /// The shared future matters for recovery: a timeout closes the session while
  /// a caller is already asking for a reconnect, and a second, overlapping
  /// teardown would capture the *new* sockets and close them.
  Future<void> close() {
    final pending = _closing;
    if (pending != null) return pending;
    if (_closed) return Future<void>.value();
    final future = _closeInternal();
    _closing = future;
    return future.whenComplete(() {
      if (identical(_closing, future)) _closing = null;
    });
  }

  Future<void> _closeInternal() async {
    _closed = true;
    _sessionOpen = false;
    _stopKeepAlive();
    _releaseIdleWaiters();
    final probe = _probeCompleter;
    _probeCompleter = null;
    if (probe != null && !probe.isCompleted) {
      probe.completeError(const PtpIpConnectionException('PTP/IP 连接已关闭'));
    }
    final eventReader = _eventReader;
    final commandReader = _commandReader;
    _eventReader = null;
    _commandReader = null;
    await eventReader?.cancel();
    await commandReader?.cancel();
    final event = _event;
    final command = _command;
    _event = null;
    _command = null;
    try {
      await event?.close();
    } catch (_) {}
    try {
      await command?.close();
    } catch (_) {}
    await _eventLoop;
  }

  static List<int> _randomGuid() {
    final random = Random.secure();
    return List<int>.generate(16, (_) => random.nextInt(256));
  }

  static List<int> _u32Bytes(int value) {
    final bytes = Uint8List(4);
    ByteData.sublistView(bytes).setUint32(0, value, Endian.little);
    return bytes;
  }

  static List<int> _utf16(String value) {
    final units = <int>[];
    for (final unit in value.codeUnits) {
      units.add(unit & 0xff);
      units.add((unit >> 8) & 0xff);
    }
    return units;
  }

  /// Decodes the FriendlyName field of an Init Command Ack.
  ///
  /// The spec calls it a PTP string (`[u8 length][UTF-16]`), while some bodies
  /// (and the test fake) write the raw UTF-16 name without the length byte.
  /// The length is only trusted when it fits inside the packet, so both shapes
  /// decode correctly.
  static String _decodeCameraName(Uint8List data, int offset) {
    if (data.length <= offset) return '';
    final length = data[offset];
    if (length > 0 && length < 128 && offset + 1 + length * 2 <= data.length) {
      final withLength = _decodeUtf16(data, offset + 1);
      if (withLength.trim().isNotEmpty) return withLength;
    }
    return _decodeUtf16(data, offset);
  }

  static String _decodeUtf16(Uint8List data, int offset) {
    final units = <int>[];
    for (var index = offset; index + 1 < data.length; index += 2) {
      final unit = data[index] | (data[index + 1] << 8);
      if (unit == 0) break;
      units.add(unit);
    }
    return String.fromCharCodes(units);
  }
}

class _AsyncLock {
  Future<void> _tail = Future<void>.value();

  Future<T> synchronized<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }
}
