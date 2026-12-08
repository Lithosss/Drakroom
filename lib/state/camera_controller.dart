import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/app_config.dart';
import '../core/camera/camera_client.dart';
import '../core/camera/camera_brand.dart';
import '../core/dlna/client.dart';
import '../core/ptp/ptp_ip.dart';
import '../core/ptp/ptp_ip_client.dart';
import '../core/dlna/dd.dart';
import '../core/dlna/models.dart';
import '../core/exif/exif.dart';
import '../core/exif/photo_meta_service.dart';
import '../core/notifications/download_notifier.dart';
import '../core/pairing/pairing_models.dart';
import '../core/pairing/pairing_parser.dart';
import '../core/pairing/pairing_service.dart';
import '../core/storage/photo_downloader.dart';
import '../core/storage/settings_store.dart';
import '../core/transfer/foreground_transfer.dart';
import '../core/wifi/wifi_name_service.dart';
import 'album_photo.dart';
import 'app_settings.dart';
import 'download_task.dart';

enum ConnectionPhase { idle, connecting, connected, error }

/// Pairing is a separate axis from the DLNA [ConnectionPhase]: a camera can be
/// remembered (paired) while the app is not currently connected to it.
enum PairingPhase {
  idle,
  scanningNfc,
  joiningWifi,
  connectingCamera,
  paired,
  manual,
  error;

  bool get isBusy =>
      this == PairingPhase.scanningNfc ||
      this == PairingPhase.joiningWifi ||
      this == PairingPhase.connectingCamera;
}

/// The three visible stages of "连接相机" (design §4.2): join the camera's
/// Wi-Fi, confirm its DLNA service, then read the newest photos.
enum ConnectionStep { wifi, service, album }

/// One UI concern that can change on its own.
///
/// A single [ChangeNotifier] for everything meant a download progress tick or a
/// selection change rebuilt the whole album grid. Pages now listen only to the
/// signals they paint; [CameraController] still notifies as a whole for tests
/// and for widgets that legitimately need every change (the header).
enum CameraChange { connection, album, selection, downloads, settings }

class _ChangeSignal extends ChangeNotifier {
  void signal() => notifyListeners();
}

class CameraController extends ChangeNotifier {
  CameraController({
    AppSettings? settings,
    SettingsStore? settingsStore,
    PhotoDownloader? downloader,
    DownloadNotifier? downloadNotifier,
    CameraClient Function(Uri url)? clientFactory,
    WifiNameService? wifiNameService,
    PairingService? pairingService,
    PhotoMetaService? photoMeta,
    ForegroundTransfer? foregroundTransfer,
  }) : _settings = settings ?? AppSettings(ddUrl: AppConfig.initialDdUrl),
       _settingsStore = settingsStore ?? createSettingsStore(),
       _downloader = downloader ?? createPhotoDownloader(),
       _downloadNotifier = downloadNotifier ?? createDownloadNotifier(),
       _clientFactory = clientFactory ?? _defaultClientFactory,
       _wifiNameService = wifiNameService ?? createWifiNameService(),
       _pairingService = pairingService ?? createPairingService(),
       _foregroundTransfer = foregroundTransfer ?? createForegroundTransfer(),
       photoMeta = photoMeta ?? PhotoMetaService();

  final SettingsStore _settingsStore;
  final PhotoDownloader _downloader;
  final DownloadNotifier _downloadNotifier;
  final CameraClient Function(Uri url) _clientFactory;
  final WifiNameService _wifiNameService;
  final PairingService _pairingService;
  final ForegroundTransfer _foregroundTransfer;

  /// Whether the platform transfer service is currently held.
  bool _foregroundRunning = false;

  /// EXIF of the camera previews, used by the poster's camera readout.
  final PhotoMetaService photoMeta;

  final _connectionChanges = _ChangeSignal();
  final _albumChanges = _ChangeSignal();
  final _selectionChanges = _ChangeSignal();
  final _downloadChanges = _ChangeSignal();
  final _settingsChanges = _ChangeSignal();

  /// Album page: connection state, album contents and selection.
  late final Listenable albumViewChanges = Listenable.merge([
    _connectionChanges,
    _albumChanges,
    _selectionChanges,
  ]);

  Listenable get selectionChanges => _selectionChanges;

  /// Connect page: connection state and the recent-shots list.
  /// Settings join for the active camera and saved devices.
  late final Listenable connectViewChanges = Listenable.merge([
    _connectionChanges,
    _albumChanges,
    _settingsChanges,
  ]);

  /// Settings page: preferences and the connected address.
  late final Listenable settingsViewChanges = Listenable.merge([
    _connectionChanges,
    _settingsChanges,
  ]);

  /// Download page and import state.
  late final Listenable transferViewChanges = Listenable.merge([
    _connectionChanges,
    _downloadChanges,
  ]);

  String? _wifiName;
  Future<void>? _wifiNameFuture;

  PairingCapabilities _pairingCapabilities = PairingCapabilities.unsupported;
  bool _pairingCapabilitiesLoaded = false;
  PairingPhase _pairingPhase = PairingPhase.idle;

  /// Bumped by [cancelConnection] so a DD probe that answers late is ignored.
  int _connectGeneration = 0;

  /// The in-flight DD probe client, closed immediately on [cancelConnection].
  CameraClient? _connectingClient;
  String? _pairingError;
  String? _pairingMessage;
  int _pairingRun = 0;

  /// The stage the last connection attempt stopped on, if it failed.
  ConnectionStep? _failedStep;

  /// Passwords read from (or written to) the platform secure store, keyed by
  /// camera SSID. An empty string means "known to be absent"; a missing key
  /// means "not read yet".
  final Map<String, String> _passwords = <String, String>{};
  final Map<String, Future<String?>> _passwordFutures =
      <String, Future<String?>>{};

  AppSettings _settings;
  ConnectionPhase _phase = ConnectionPhase.idle;
  CameraClient? _client;
  DeviceDescription? _device;
  String? _connectionError;
  String? _connectedDdUrl;

  /// True after the watchdog or a failed camera request notices that a live
  /// connection stopped working. It survives until the next successful connect
  /// or an explicit disconnect, so the UI can say "请重新连接" instead of
  /// blaming one failed album read.
  bool _connectionLost = false;

  /// Incremented once per detected loss. The shell watches this to show the
  /// reconnect prompt only once, even when several requests fail together.
  int _connectionLostSerial = 0;

  /// Transfers paused because the camera went away (§4.2 "Connection lost":
  /// running transfers pause, not fail). They resume on the next successful
  /// connection; an explicit disconnect forgets them.
  final Set<String> _pausedByLoss = {};
  bool _recoveringFromLoss = false;
  int _reconnectedSerial = 0;

  bool _watchdogInFlight = false;
  int _watchdogFailures = 0;

  static const int _watchdogFailureLimit = 2;

  List<AlbumPhoto> _photos = const [];
  List<AlbumPhoto> _recentPhotos = const [];
  List<_AlbumBucket> _buckets = const [];
  final Map<String, List<AlbumPhoto>> _itemsByBucket = {};
  final Map<String, Future<List<AlbumPhoto>>> _bucketRequests = {};
  bool _albumLoading = false;
  String? _albumError;
  int _loadedBuckets = 0;
  int _totalBuckets = 0;
  int _failedBuckets = 0;
  int _albumToken = 0;
  Future<void>? _albumFuture;

  /// Date folders read by the first pass. The newest dates fill the first
  /// screens; older folders are read when the grid nears its end, so opening
  /// the album no longer waits for every folder on the card.
  static const int _initialBucketPage = 3;
  static const int _bucketPage = 3;
  static const int _albumWorkers = 4;

  int _nextBucketIndex = 0;
  bool _albumHasMore = false;
  bool _loadingMoreBuckets = false;

  /// Optional date filter. When set, [photos] only contains that date's
  /// folders, which is also what the headline count and select-all use.
  DateTime? _selectedDate;
  bool _dateFilterLoading = false;
  String? _dateFilterError;

  /// A load that has been running for more than 10 seconds. The album page
  /// turns this into a one-shot "try searching by date" hint.
  bool _albumSlow = false;
  bool _albumSlowHintShown = false;
  Timer? _slowAlbumTimer;

  bool _selectionMode = false;
  final Map<String, AlbumPhoto> _pendingPhotos = {};

  final List<DownloadTask> _downloadTasks = <DownloadTask>[];
  final Map<String, DownloadResult> _downloads = {};
  final Set<String> _notificationTaskIds = <String>{};
  bool _processingDownloads = false;
  Completer<void>? _downloadWake;
  int _downloadSequence = 0;
  int _downloadGeneration = 0;
  DateTime? _lastDownloadNotify;
  DateTime? _lastNotificationUpdate;
  bool _notificationFinished = true;

  /// Throughput of the running transfers. Chunks are accumulated and turned
  /// into a rate once per [_downloadSpeedWindow] so the header does not
  /// flicker with every progress callback.
  double _downloadBytesPerSecond = 0;
  int _downloadSpeedWindowBytes = 0;
  DateTime? _downloadSpeedWindowStart;
  static const Duration _downloadSpeedWindow = Duration(milliseconds: 800);

  bool _initialized = false;
  bool _disposed = false;

  /// Seeds presentation state for widget tests and the screenshot preview.
  /// This never fakes a live camera client; remote operations stay unavailable.
  @visibleForTesting
  void debugSeed({
    ConnectionPhase? phase,
    DeviceDescription? device,
    List<AlbumPhoto>? photos,
    bool? albumLoading,
    String? albumError,
    int? loadedBuckets,
    int? totalBuckets,
    DateTime? selectedDate,
    bool? albumSlow,
    bool? albumHasMore,
  }) {
    if (phase != null) _phase = phase;
    if (device != null) _device = device;
    if (photos != null) {
      _photos = _recentPhotos = List.unmodifiable(photos);
    }
    if (albumLoading != null) _albumLoading = albumLoading;
    if (albumError != null) _albumError = albumError;
    if (loadedBuckets != null) _loadedBuckets = loadedBuckets;
    if (totalBuckets != null) _totalBuckets = totalBuckets;
    if (selectedDate != null) {
      _selectedDate = DateTime(
        selectedDate.year,
        selectedDate.month,
        selectedDate.day,
      );
    }
    if (albumSlow != null) _albumSlow = albumSlow;
    if (albumHasMore != null) _albumHasMore = albumHasMore;
    if (_phase == ConnectionPhase.connected) {
      _connectedDdUrl = _settings.ddUrl;
    }
    _notify();
  }

  @visibleForTesting
  void debugSeedDateGroups(Map<DateTime, List<AlbumPhoto>> photosByDate) {
    _buckets = const [];
    _itemsByBucket.clear();
    photosByDate.forEach((date, photos) {
      final normalized = DateTime(date.year, date.month, date.day);
      final id =
          'debug-date-${normalized.year}-${normalized.month}-${normalized.day}';
      _buckets = [
        ..._buckets,
        _AlbumBucket(
          id: id,
          title: '${normalized.year}-${normalized.month}-${normalized.day}',
          date: normalized,
        ),
      ];
      _itemsByBucket[id] = List<AlbumPhoto>.of(photos);
    });
    _buckets = _sortedBuckets(_buckets.toList());
    _albumLoading = false;
    _albumError = null;
    _rebuildPhotos();
    _notify();
  }

  AppSettings get settings => _settings;
  ConnectionPhase get phase => _phase;
  bool get isConnected => _phase == ConnectionPhase.connected;
  bool get isConnecting => _phase == ConnectionPhase.connecting;
  DeviceDescription? get device => _device;
  String? get connectionError => _connectionError;
  String get ddUrl => _settings.ddUrl;

  /// Whether a previously live camera connection was detected as lost.
  bool get connectionLost => _connectionLost;

  /// Serial used by the shell to show one reconnect prompt per loss.
  int get connectionLostSerial => _connectionLostSerial;

  /// Bumps once each time a connection comes back after a detected loss, so
  /// the shell can confirm it with one success toast.
  int get reconnectedSerial => _reconnectedSerial;

  List<AlbumPhoto> get photos => _photos;

  /// The newest indexed photos, independent of the album's date filter.
  List<AlbumPhoto> get recentPhotos => _recentPhotos;
  bool get albumLoading => _albumLoading;
  String? get albumError => _albumError;
  int get loadedBuckets => _loadedBuckets;
  int get totalBuckets => _totalBuckets;
  int get failedBuckets => _failedBuckets;

  /// Whether another page of date folders is waiting to be read.
  bool get albumHasMore => _albumHasMore;

  /// Whether a follow-up page is currently being read.
  bool get loadingMoreBuckets => _loadingMoreBuckets;

  /// Date folders discovered on the camera, newest first. The list grows while
  /// the album is loading, so the date sheet can be opened immediately.
  List<AlbumDateGroup> get albumDates {
    final byDate = <DateTime, List<_AlbumBucket>>{};
    for (final bucket in _buckets) {
      final date = bucket.date;
      if (date == null) continue;
      byDate.putIfAbsent(date, () => <_AlbumBucket>[]).add(bucket);
    }
    final groups = <AlbumDateGroup>[];
    byDate.forEach((date, buckets) {
      var count = 0;
      var loaded = true;
      for (final bucket in buckets) {
        final photos = _itemsByBucket[bucket.id];
        if (photos == null) {
          loaded = false;
        } else {
          count += photos.length;
        }
      }
      groups.add(
        AlbumDateGroup(
          date: date,
          photoCount: count,
          loaded: loaded,
          bucketIds: [for (final bucket in buckets) bucket.id],
        ),
      );
    });
    groups.sort((a, b) => b.date.compareTo(a.date));
    return groups;
  }

  DateTime? get selectedDate => _selectedDate;
  bool get hasDateFilter => _selectedDate != null;
  bool get dateFilterLoading => _dateFilterLoading;
  String? get dateFilterError => _dateFilterError;
  bool get albumSlow => _albumSlow;

  /// Returns true once per slow load, so the album page shows a single hint
  /// instead of one per rebuild.
  bool consumeAlbumSlowHint() {
    if (!_albumSlow || _albumSlowHintShown) return false;
    _albumSlowHintShown = true;
    return true;
  }

  bool get selectionMode => _selectionMode;
  int get selectedCount => _pendingPhotos.length;
  bool isPhotoSelected(String photoId) => _pendingPhotos.containsKey(photoId);

  /// The shared pending-download list, in the order photos were picked.
  List<AlbumPhoto> get selectedPhotos => _pendingPhotos.values.toList();

  bool get hasDownloadTasks => _downloadTasks.isNotEmpty;

  /// Queued, running, paused or failed: work that still needs the user.
  bool get hasUnfinishedDownloads => _downloadTasks.any(
    (task) =>
        task.status != DownloadStatus.completed &&
        task.status != DownloadStatus.canceled,
  );
  List<DownloadTask> get downloadTasks => List.unmodifiable(_downloadTasks);

  int get parallelDownloads => _settings.parallelDownloads;

  int get pendingDownloadCount =>
      _downloadTasks.where((task) => task.status.isActive).length;

  int get completedDownloadCount => _downloadTasks
      .where((task) => task.status == DownloadStatus.completed)
      .length;

  bool get isDownloading =>
      _downloadTasks.any((task) => task.status == DownloadStatus.downloading);

  /// Aggregate bytes per second across the transfers currently in flight.
  /// Zero once nothing is downloading, so idle states never show a stale rate.
  double get downloadBytesPerSecond =>
      isDownloading ? _downloadBytesPerSecond : 0;

  DownloadTask? get activeDownloadTask {
    for (final task in _downloadTasks) {
      if (task.status == DownloadStatus.downloading) return task;
    }
    return null;
  }

  DownloadTask? taskFor(String photoId) {
    for (final task in _downloadTasks.reversed) {
      if (task.photo.id == photoId) return task;
    }
    return null;
  }

  DownloadResult? downloadFor(String photoId) => _downloads[photoId];

  bool get hasPendingAddressChange =>
      isConnected &&
      _connectedDdUrl != null &&
      _connectedDdUrl != _settings.ddUrl.trim();

  /// Friendly name reported by the camera's DD, with the technical model as a
  /// fallback when the description omits it.
  String get cameraTitle {
    final description = _device;
    if (description == null) return 'Sony 相机';
    if (description.friendlyName.isNotEmpty) return description.friendlyName;
    if (description.modelLabel.isNotEmpty) return description.modelLabel;
    return 'Sony 相机';
  }

  String get deviceModel => _device?.modelLabel ?? '—';

  /// The network the phone is currently on. This is only used to check whether
  /// the saved camera Wi-Fi is already joined; it never identifies a camera.
  String? get wifiName => _wifiName;

  List<PairedCamera> get cameras => _settings.cameras;
  int get cameraCount => _settings.cameras.length;
  bool get hasCameras => _settings.cameras.isNotEmpty;
  PairedCamera? get activeCamera => _settings.activeCamera;
  PairedCamera? get pairedCamera => activeCamera;
  bool get isPaired => activeCamera != null;
  PairingPhase get pairingPhase => _pairingPhase;

  /// The network an NFC tag was just read for, while the page shows its
  /// confirmation; null otherwise. Cleared by [acknowledgeNfcRead].
  String? get nfcReadSsid => _nfcReadSsid;
  String? _nfcReadSsid;

  /// The page has shown the NFC read confirmation.
  void acknowledgeNfcRead() {
    if (_nfcReadSsid == null) return;
    _nfcReadSsid = null;
    _notify({CameraChange.connection});
  }

  /// The NFC sheet showed a failure in place and the user closed it: the
  /// error has been seen, so the guide behind it returns to its resting
  /// actions instead of repeating the message.
  void dismissPairingError() {
    if (_pairingPhase != PairingPhase.error) return;
    _pairingPhase = PairingPhase.idle;
    _pairingError = null;
    _pairingMessage = null;
    _failedStep = null;
    _notify({CameraChange.connection});
  }

  bool get isPairing => _pairingPhase.isBusy;
  String? get pairingError => _pairingError;
  String? get pairingMessage => _pairingMessage;
  PairingCapabilities get pairingCapabilities => _pairingCapabilities;
  bool get nfcSupported => _pairingCapabilities.nfc;
  bool get wifiJoinSupported => _pairingCapabilities.wifiJoin;

  /// Whether "打开 Wi-Fi 设置" can land on the Wi-Fi list (Android). False on
  /// iOS, where the user has to open Settings themselves.
  bool get wifiSettingsLinkSupported => _pairingCapabilities.wifiSettings;
  bool get pairingCapabilitiesLoaded => _pairingCapabilitiesLoaded;

  /// The stage a connection attempt is working on right now, or null when
  /// nothing is in flight. Reading the first photos counts as the last stage:
  /// the connect tab only becomes the poster once they land.
  ConnectionStep? get connectionStep {
    if (_pairingPhase == PairingPhase.joiningWifi) return ConnectionStep.wifi;
    if (_pairingPhase == PairingPhase.connectingCamera || isConnecting) {
      return ConnectionStep.service;
    }
    if (isConnected && _photos.isEmpty && _albumLoading) {
      return ConnectionStep.album;
    }
    return null;
  }

  /// The stage the last attempt failed on. Wi-Fi join errors (not found,
  /// password, permission, Wi-Fi off, VPN) stop on [ConnectionStep.wifi]; a
  /// camera that never answers on [ConnectionStep.service]; an album that
  /// cannot be read on [ConnectionStep.album].
  ConnectionStep? get failedConnectionStep {
    if (isConnected) {
      return _photos.isEmpty && !_albumLoading && _albumError != null
          ? ConnectionStep.album
          : null;
    }
    if (_pairingPhase == PairingPhase.error ||
        _phase == ConnectionPhase.error) {
      return _failedStep ?? ConnectionStep.service;
    }
    return null;
  }

  /// On iOS (and on a mobile device whose Wi-Fi bridge is unavailable) the
  /// user has to join the camera network in Settings. Desktop and web previews
  /// skip this gate and can reach a configured DD directly.
  bool get _mobileWifiPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  bool isPasswordKnownFor(PairedCamera camera) =>
      _passwords.containsKey(camera.ssid);

  bool hasSavedPasswordFor(PairedCamera camera) =>
      (_passwords[camera.ssid] ?? '').isNotEmpty;

  /// Reads a camera's password from the secure store if it has not been read
  /// yet, so a re-pair form can show the correct hint.
  Future<bool> ensurePasswordKnownFor(PairedCamera camera) async {
    final password = await _ensurePassword(camera.ssid);
    return password != null && password.isNotEmpty;
  }

  bool get hasSavedPassword {
    final camera = activeCamera;
    return camera != null && hasSavedPasswordFor(camera);
  }

  /// The connect card title: the connected camera's friendly name, otherwise
  /// the saved device's name. The current Wi-Fi SSID is deliberately not used
  /// here: being on a network does not tell us which camera it belongs to.
  String get deviceDisplayName {
    if (isConnected) return cameraTitle;
    final camera = activeCamera;
    if (camera != null) return camera.displayName;
    return 'Sony 相机';
  }

  /// Reads the current Wi-Fi name. Concurrent calls share one request. A
  /// missing or unreadable network clears the previous value so a stale SSID
  /// cannot make the app believe it is still joined to a camera.
  Future<void> refreshWifiName() {
    final existing = _wifiNameFuture;
    if (existing != null) return existing;
    final future = _loadWifiName();
    _wifiNameFuture = future;
    return future.whenComplete(() {
      if (identical(_wifiNameFuture, future)) _wifiNameFuture = null;
    });
  }

  Future<void> _loadWifiName() async {
    final override = AppConfig.wifiNameOverride.trim();
    if (override.isNotEmpty) {
      _setWifiName(normalizeWifiName(override));
      return;
    }

    try {
      final name = await _wifiNameService.currentWifiName();
      if (_disposed) return;
      _setWifiName(normalizeWifiName(name));
    } catch (_) {
      if (_disposed) return;
      _setWifiName(null);
    }
  }

  void _setWifiName(String? name) {
    if (name == _wifiName) return;
    _wifiName = name;
    _notify({CameraChange.connection});
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final stored = await _settingsStore.load();
      if (stored != null) _settings = stored;
    } catch (_) {
      // Defaults are fine when preferences cannot be read.
    }
    if (AppConfig.ddUrlOverride.isNotEmpty) {
      _settings = _settings.copyWith(ddUrl: AppConfig.initialDdUrl);
    }
    if (_settings.cameras.isEmpty) {
      final demoCamera = PairedCamera(
        ssid: 'DIRECT-Demo:ILCE-7M4',
        ddUrl: 'demo://camera',
        source: PairingSource.manual,
        pairedAt: DateTime(2026, 12, 8),
        modelName: 'ILCE-7M4',
        adapterId: CameraBrand.sony,
      );
      _settings = _settings.copyWith(
        cameras: [demoCamera],
        activeCameraSsid: demoCamera.ssid,
        ddUrl: demoCamera.ddUrl,
      );
    }
    if (_disposed) return;
    _notify();
    unawaited(refreshWifiName());
    unawaited(refreshPairingCapabilities());
    unawaited(_loadKnownPasswords());
    if (AppConfig.autoConnect && _phase == ConnectionPhase.idle) {
      unawaited(connect());
    }
  }

  static String? validateDdUrl(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return '请输入相机地址';
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return '请输入以 http://、https:// 或 ptp:// 开头的完整地址';
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'ptp') {
      if (uri.hasPort && uri.port <= 0) return '请输入有效的 PTP/IP 端口';
      return null;
    }
    if (scheme != 'http' && scheme != 'https') {
      return '请输入以 http://、https:// 或 ptp:// 开头的完整地址';
    }
    return null;
  }

  Future<void> connect() async {
    if (_disposed || _phase == ConnectionPhase.connecting) return;
    unawaited(refreshWifiName());

    final validation = validateDdUrl(_settings.ddUrl);
    if (validation != null) {
      _phase = ConnectionPhase.error;
      _connectionError = validation;
      _notify({CameraChange.connection});
      return;
    }

    _phase = ConnectionPhase.connecting;
    _connectionError = null;
    _connectionLost = false;
    final generation = ++_connectGeneration;
    _notify({CameraChange.connection});

    final uri = Uri.parse(_settings.ddUrl.trim());
    final client = _clientFactory(uri);
    _connectingClient = client;
    try {
      final description = await client.connect();
      if (identical(_connectingClient, client)) _connectingClient = null;
      // Cancelled while the camera was answering: drop the late reply.
      if (_disposed || generation != _connectGeneration) {
        client.close();
        return;
      }
      _client?.close();
      _client = client;
      _device = description;
      _connectedDdUrl = _settings.ddUrl.trim();
      _phase = ConnectionPhase.connected;
      if (_pairingPhase == PairingPhase.manual ||
          _pairingPhase == PairingPhase.error) {
        // The user completed a manual flow outside the app's Wi-Fi helper.
        _pairingPhase = PairingPhase.paired;
        _pairingMessage = null;
        _pairingError = null;
      }
      _rememberConnection(description);
      _watchdogFailures = 0;
      if (_recoveringFromLoss) {
        _recoveringFromLoss = false;
        _reconnectedSerial++;
        final resume = _downloadTasks
            .where((task) => _pausedByLoss.contains(task.id))
            .toList(growable: false);
        _pausedByLoss.clear();
        if (resume.isNotEmpty) resumeDownloads(resume);
      }
      _notify({CameraChange.connection});
      unawaited(loadAlbum());
    } catch (error) {
      if (identical(_connectingClient, client)) _connectingClient = null;
      client.close();
      if (_disposed || generation != _connectGeneration) return;
      _watchdogFailures = 0;
      _client = null;
      _device = null;
      _phase = ConnectionPhase.error;
      _failedStep = ConnectionStep.service;
      _connectionError = describeConnectionError(error);
      _connectionLost = false;
      _notify({CameraChange.connection});
    }
  }

  void disconnect() {
    // Capture the SSID before the session resets so the Wi-Fi cleanup below
    // still knows which access point to leave.
    final ssid = activeCamera?.ssid;
    _resetConnection();
    if (ssid != null) unawaited(_leaveCameraWifi(ssid));
  }

  /// Best-effort release of the Wi-Fi network the app joined for this camera.
  ///
  /// Android unregisters its `WifiNetworkSpecifier` request, which drops the
  /// camera AP and lets the phone fall back to the previous network. iOS cannot
  /// leave a network programmatically, so its bridge is a no-op and the user
  /// keeps the manual pairing flow.
  Future<void> _leaveCameraWifi(String ssid) async {
    try {
      final status = await _pairingService.currentWifiStatus();
      // Only release when the phone is actually on the camera's AP; being on
      // the home Wi-Fi must not trigger a disconnect.
      if (status.linkUp && (status.ssid == null || status.ssid == ssid)) {
        await _pairingService.disconnectCameraWifi();
      }
    } catch (_) {
      // A failed cleanup must never keep the user in the connected state.
    }
  }

  /// Reconnects the remembered camera after a detected disconnection.
  Future<void> reconnect() async {
    if (_disposed || isConnecting || _pairingPhase.isBusy) return;
    if (hasCameras) {
      await connectCamera();
    } else {
      await connect();
    }
  }

  /// Clears the live DLNA session but keeps the remembered cameras.
  ///
  /// [lost] turns a detected drop into the red "please reconnect" state; an
  /// explicit disconnect returns to idle instead.
  void _resetConnection({bool lost = false}) {
    if (lost) {
      final running = _downloadTasks
          .where(
            (task) =>
                task.status == DownloadStatus.queued ||
                task.status == DownloadStatus.downloading,
          )
          .toList(growable: false);
      _pausedByLoss.addAll(running.map((task) => task.id));
      _recoveringFromLoss = true;
      if (running.isNotEmpty) pauseDownloads(running);
    } else {
      _pausedByLoss.clear();
      _recoveringFromLoss = false;
    }
    _watchdogFailures = 0;
    _watchdogInFlight = false;
    _albumToken++;
    _albumFuture = null;
    _client?.close();
    _client = null;
    _device = null;
    _connectedDdUrl = null;
    _phase = lost ? ConnectionPhase.error : ConnectionPhase.idle;
    _connectionError = lost ? '与相机的连接已断开，请重新连接。' : null;
    _connectionLost = lost;
    if (lost) _connectionLostSerial++;
    _photos = const [];
    _recentPhotos = const [];
    _buckets = const [];
    _itemsByBucket.clear();
    _bucketRequests.clear();
    _albumLoading = false;
    _albumError = null;
    _loadedBuckets = 0;
    _totalBuckets = 0;
    _failedBuckets = 0;
    _nextBucketIndex = 0;
    _albumHasMore = false;
    _loadingMoreBuckets = false;
    _selectedDate = null;
    _dateFilterLoading = false;
    _dateFilterError = null;
    _albumSlow = false;
    _albumSlowHintShown = false;
    _slowAlbumTimer?.cancel();
    _slowAlbumTimer = null;
    _selectionMode = false;
    _pendingPhotos.clear();
    _pairingPhase = PairingPhase.idle;
    _pairingMessage = null;
    _pairingError = null;
    _downloads.clear();
    _downloadGeneration++;
    for (final task in _downloadTasks) {
      if (task.status.isActive) {
        task.cancellation?.cancel();
        task
          ..status = DownloadStatus.failed
          ..error = lost ? '与相机的连接已断开，请重新连接。' : '已断开相机连接'
          ..complete();
      }
    }
    _notify();
  }

  /// Pings the camera once. The shell calls this while the phase says
  /// connected; two consecutive failures mark the connection as lost.
  Future<void> verifyConnection() async {
    if (_disposed || !isConnected || _watchdogInFlight) return;
    if (_connectedDdUrl == 'demo://camera') {
      _watchdogFailures = 0;
      return;
    }
    if (isDownloading) {
      // A running transfer is the liveness proof: the camera serves DLNA over a
      // single connection, so a 5 s ping issued while four imports are open can
      // time out on a healthy link — and a false "lost" cancels the batch.
      // Real failures still surface through the transfer error path.
      _watchdogFailures = 0;
      return;
    }
    final client = _client;
    if (client == null) return;
    _watchdogInFlight = true;
    try {
      await client.ping();
      if (_disposed || !isConnected || !identical(_client, client)) return;
      _watchdogFailures = 0;
    } catch (_) {
      if (_disposed || !isConnected || !identical(_client, client)) return;
      _watchdogFailures++;
      if (_watchdogFailures >= _watchdogFailureLimit) {
        _handleConnectionLost();
      }
    } finally {
      _watchdogInFlight = false;
    }
  }

  /// Marks a live connection as dropped and notifies the shell once.
  void _handleConnectionLost() {
    if (_disposed || !isConnected) return;
    _resetConnection(lost: true);
  }

  /// Network-shaped failures mean the camera stopped answering; protocol or
  /// parse failures do not, so those keep the connection and its retry UI.
  ///
  /// A PTP/IP session is only dropped when its transport failed. A rejected
  /// operation or a short read is a per-file problem: the socket is still in
  /// step, and the next photo should get its own chance.
  static bool _looksLikeConnectionLoss(Object error) {
    if (error is PtpIpConnectionException) return true;
    if (error is PtpIpException) return false;
    if (error is TimeoutException) return true;
    final raw = error.toString();
    return raw.contains('SocketException') ||
        raw.contains('ClientException') ||
        raw.contains('Failed host lookup') ||
        raw.contains('Connection refused') ||
        raw.contains('Connection reset') ||
        raw.contains('Connection closed') ||
        raw.contains('Broken pipe') ||
        raw.contains('Failed to fetch');
  }

  /// Re-reads the album without clearing what is on screen: the old grid stays
  /// visible (and interactive) until the refreshed folders arrive.
  Future<void> refreshAlbum() => loadAlbum(refresh: true);

  Future<void> loadAlbum({bool refresh = false}) {
    if (refresh) {
      final client = _client;
      if (client is PtpIpClient) client.invalidate();
    }
    final future = _loadAlbum(refresh: refresh);
    _albumFuture = future;
    return future;
  }

  /// Completes when the most recently started album load settles. Useful for
  /// tests and the preview harness; the UI does not need to await this.
  Future<void> waitForAlbum() => _albumFuture ?? Future<void>.value();

  /// Filters the album to one camera date. [date] is normalized to a calendar
  /// day; `null` shows every date again. Folders for that day are read on
  /// demand, so the selector also works before the full album has loaded.
  Future<void> selectAlbumDate(DateTime? date) async {
    final normalized = date == null
        ? null
        : DateTime(date.year, date.month, date.day);
    if (normalized == _selectedDate) return;
    _selectedDate = normalized;
    _dateFilterError = null;
    _selectionMode = false;
    _rebuildPhotos();
    _notify({CameraChange.album, CameraChange.selection});
    if (normalized != null) await _loadDateBuckets(normalized);
  }

  void clearAlbumDateFilter() {
    if (_selectedDate == null) return;
    _selectedDate = null;
    _dateFilterError = null;
    _dateFilterLoading = false;
    _selectionMode = false;
    _rebuildPhotos();
    _notify({CameraChange.album, CameraChange.selection});
  }

  Future<void> retrySelectedDate() async {
    final date = _selectedDate;
    if (date == null) return;
    _dateFilterError = null;
    await _loadDateBuckets(date);
  }

  void _startSlowAlbumTimer(int token) {
    _slowAlbumTimer?.cancel();
    _albumSlow = false;
    _albumSlowHintShown = false;
    _slowAlbumTimer = Timer(const Duration(seconds: 10), () {
      if (!_isCurrent(token) || !_albumLoading) return;
      _albumSlow = true;
      _notify({CameraChange.album});
    });
  }

  void _stopSlowAlbumTimer() {
    _slowAlbumTimer?.cancel();
    _slowAlbumTimer = null;
  }

  void _rebuildPhotos() {
    final recent = <AlbumPhoto>[];
    final seenRecent = <String>{};
    final date = _selectedDate;
    final filtered = date == null ? null : <AlbumPhoto>[];
    final seenFiltered = date == null ? null : <String>{};
    for (final bucket in _buckets) {
      final inDate = date != null && bucket.date == date;
      for (final photo in _itemsByBucket[bucket.id] ?? const <AlbumPhoto>[]) {
        if (seenRecent.add(photo.id)) recent.add(photo);
        if (inDate && seenFiltered!.add(photo.id)) filtered!.add(photo);
      }
    }
    _recentPhotos = List.unmodifiable(recent);
    _photos = filtered ?? _recentPhotos;
  }

  /// Reads one folder, sharing an in-flight request between the full-album
  /// worker pool and the on-demand date loader.
  Future<List<AlbumPhoto>> _fetchBucket(_AlbumBucket bucket, int token) {
    if (bucket.directItems.isNotEmpty) {
      return Future.value(_photosFrom(bucket, bucket.directItems));
    }
    return _bucketRequests
        .putIfAbsent(bucket.id, () async {
          final client = _client;
          if (client == null) throw StateError('尚未连接');
          final children = await client.browseAll(bucket.id);
          if (!_isCurrent(token)) throw StateError('相册已重新加载');
          return _photosFrom(
            bucket,
            children.where((object) => !object.isContainer),
          );
        })
        .whenComplete(() => _bucketRequests.remove(bucket.id));
  }

  Future<void> _loadDateBuckets(DateTime date) async {
    final token = _albumToken;
    final pending = <_AlbumBucket>[
      for (final bucket in _buckets)
        if (bucket.date == date && !_itemsByBucket.containsKey(bucket.id))
          bucket,
    ];
    if (pending.isEmpty || _client == null) return;

    _dateFilterLoading = true;
    _notify({CameraChange.album});
    var failed = 0;
    try {
      for (final bucket in pending) {
        if (!_isCurrent(token)) return;
        try {
          final found = await _fetchBucket(bucket, token);
          if (!_isCurrent(token)) return;
          _itemsByBucket[bucket.id] = found;
          _rebuildPhotos();
          _notify({CameraChange.album});
        } catch (error) {
          if (!_isCurrent(token)) return;
          if (_looksLikeConnectionLoss(error)) {
            _handleConnectionLost();
            return;
          }
          failed++;
        }
      }
      if (!_isCurrent(token)) return;
      if (failed > 0) {
        _dateFilterError = '这一天的部分照片读取失败，请重试。';
      }
    } finally {
      if (_isCurrent(token)) {
        _dateFilterLoading = false;
        _notify({CameraChange.album});
      }
    }
  }

  /// Discovers the date folders and reads the newest page of them. Older
  /// folders stay untouched until [loadMoreBuckets] is called from the grid,
  /// which keeps a 27-date card from costing 27 round trips before the first
  /// screen appears.
  ///
  /// With [refresh] the existing grid is kept on screen while the folders that
  /// were already read are fetched again.
  Future<void> _loadAlbum({bool refresh = false}) async {
    final client = _client;
    if (client == null) return;

    final token = ++_albumToken;
    final previousLoaded = refresh ? _nextBucketIndex : 0;

    _albumLoading = true;
    _albumError = null;
    _bucketRequests.clear();
    _loadedBuckets = 0;
    _totalBuckets = 0;
    _failedBuckets = 0;
    _dateFilterError = null;
    _dateFilterLoading = false;
    _albumHasMore = false;
    _loadingMoreBuckets = false;
    _nextBucketIndex = 0;
    if (!refresh) {
      _photos = const [];
      _recentPhotos = const [];
      _buckets = const [];
      _itemsByBucket.clear();
    }
    _startSlowAlbumTimer(token);
    _notify({CameraChange.album});

    try {
      final buckets = await _discoverBuckets(client);
      if (!_isCurrent(token)) return;
      _buckets = buckets;
      _totalBuckets = buckets.length;
      final liveIds = {for (final bucket in buckets) bucket.id};
      _itemsByBucket.removeWhere((id, _) => !liveIds.contains(id));
      _rebuildPhotos();
      _notify({CameraChange.album});

      if (buckets.isEmpty) {
        _albumLoading = false;
        _albumHasMore = false;
        _stopSlowAlbumTimer();
        _albumSlow = false;
        _notify({CameraChange.album});
        return;
      }

      var pageEnd = math.min(
        math.max(previousLoaded, _initialBucketPage),
        buckets.length,
      );
      var failed = (await _loadBucketRange(0, pageEnd, token)).failed;
      if (!_isCurrent(token)) return;

      // Empty newest dates (formatted card, folders that only hold videos)
      // would otherwise look like an empty album. Keep reading until the first
      // page with photos, or until the card runs out.
      while (_isCurrent(token) &&
          pageEnd < buckets.length &&
          failed == 0 &&
          !_itemsByBucket.values.any((items) => items.isNotEmpty)) {
        final nextEnd = math.min(pageEnd + _bucketPage, buckets.length);
        failed += (await _loadBucketRange(pageEnd, nextEnd, token)).failed;
        pageEnd = nextEnd;
      }
      if (!_isCurrent(token)) return;

      _nextBucketIndex = pageEnd;
      _albumHasMore = pageEnd < buckets.length;
      _albumLoading = false;
      _stopSlowAlbumTimer();
      _albumSlow = false;
      final hasAnyPhotos = _itemsByBucket.values.any(
        (items) => items.isNotEmpty,
      );
      if (!hasAnyPhotos && failed > 0) {
        _albumError = '相册读取失败，请确认相机 Wi-Fi 连接后重试。';
      }
      _notify({CameraChange.album});
    } catch (error) {
      if (!_isCurrent(token)) return;
      if (_looksLikeConnectionLoss(error)) {
        _handleConnectionLost();
        return;
      }
      _albumLoading = false;
      _albumHasMore = false;
      _albumSlow = false;
      _stopSlowAlbumTimer();
      _albumError = describeAlbumError(error);
      _notify({CameraChange.album});
    }
  }

  /// Reads the next page of date folders, newest first.
  ///
  /// Triggered when the grid gets close to its end, or when the loaded photos
  /// do not fill the viewport (so the user can never scroll to trigger it).
  Future<void> loadMoreBuckets() async {
    if (_loadingMoreBuckets || !_albumHasMore || !isConnected) return;
    // Nothing discovered yet (or the card is empty): leave the flag alone so a
    // later load can page normally.
    if (_buckets.isEmpty) return;
    final token = _albumToken;
    final start = _nextBucketIndex;
    final end = math.min(start + _bucketPage, _buckets.length);
    if (start >= end) {
      _albumHasMore = false;
      _notify({CameraChange.album});
      return;
    }

    _loadingMoreBuckets = true;
    _notify({CameraChange.album});
    try {
      await _loadBucketRange(start, end, token);
      if (_isCurrent(token)) {
        _nextBucketIndex = end;
        _albumHasMore = end < _buckets.length;
      }
    } finally {
      _loadingMoreBuckets = false;
      if (!_disposed) _notify({CameraChange.album});
    }
  }

  /// Reads older folders only when the recent strip asks for another batch.
  Future<void> loadRecentPhotoIndex(int targetCount) async {
    final token = _albumToken;
    while (_isCurrent(token) &&
        _albumHasMore &&
        !_loadingMoreBuckets &&
        _recentPhotos.length < targetCount) {
      final previous = _nextBucketIndex;
      await loadMoreBuckets();
      if (_nextBucketIndex <= previous) break;
    }
  }

  /// Reads buckets `[start, end)` with the shared worker pool and publishes
  /// each folder as it lands. Callers own the cursor (`_nextBucketIndex`).
  Future<({int failed})> _loadBucketRange(int start, int end, int token) async {
    var cursor = start;
    var failed = 0;

    Future<void> worker() async {
      while (true) {
        if (!_isCurrent(token)) return;
        final index = cursor;
        cursor++;
        if (index >= end) return;

        final bucket = _buckets[index];
        try {
          final found = await _fetchBucket(bucket, token);
          if (!_isCurrent(token)) return;
          _itemsByBucket[bucket.id] = found;
        } catch (error) {
          if (!_isCurrent(token)) return;
          if (_looksLikeConnectionLoss(error)) {
            _handleConnectionLost();
            return;
          }
          failed++;
          _failedBuckets++;
        }

        _loadedBuckets = _itemsByBucket.length;
        _rebuildPhotos();
        _notify({CameraChange.album});
      }
    }

    final workers = math.min(_albumWorkers, end - start);
    if (workers > 0) {
      await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    }
    return (failed: failed);
  }

  static CameraClient _defaultClientFactory(Uri url) {
    if (url.scheme.toLowerCase() == 'ptp') return PtpIpClient(url);
    return DlnaClient(url);
  }

  Future<List<_AlbumBucket>> _discoverBuckets(CameraClient client) async {
    if (client is PtpIpClient) {
      final root = await client.browseAll('0');
      return [
        for (final container in root.where((object) => object.isContainer))
          _AlbumBucket(
            id: container.id,
            title: _safeTitle(container),
            date: null,
          ),
      ];
    }

    final root = await client.browseAll('0');
    final rootContainers = root.where((o) => o.isContainer).toList();
    final rootItems = root.where((o) => !o.isContainer).toList();
    if (rootContainers.isEmpty) {
      if (rootItems.isEmpty) return const [];
      return [
        _AlbumBucket(
          id: '0',
          title: '相机相册',
          date: null,
          directItems: rootItems,
        ),
      ];
    }

    final photoRoot =
        _pickContainer(rootContainers, const ['photoroot', 'photo']) ??
        rootContainers.first;
    final level1 = await client.browseAll(photoRoot.id);
    final l1Containers = level1.where((o) => o.isContainer).toList();
    final l1Items = level1.where((o) => !o.isContainer).toList();

    if (l1Containers.isEmpty) {
      if (l1Items.isEmpty) return const [];
      return [
        _AlbumBucket(
          id: photoRoot.id,
          title: _safeTitle(photoRoot),
          date: null,
          directItems: l1Items,
        ),
      ];
    }

    final dateNode =
        _pickContainer(l1Containers, const ['date', '日期']) ??
        (l1Containers.length == 1 ? l1Containers.first : null);

    final buckets = <_AlbumBucket>[];
    if (l1Items.isNotEmpty) {
      buckets.add(
        _AlbumBucket(
          id: photoRoot.id,
          title: _safeTitle(photoRoot),
          date: null,
          directItems: l1Items,
        ),
      );
    }

    if (dateNode == null) {
      for (final container in l1Containers) {
        buckets.add(
          _AlbumBucket(
            id: container.id,
            title: _safeTitle(container),
            date: AlbumPhoto.dateFromBucketTitle(container.title),
          ),
        );
      }
      return _sortedBuckets(buckets);
    }

    final level2 = await client.browseAll(dateNode.id);
    final l2Containers = level2.where((o) => o.isContainer).toList();
    final l2Items = level2.where((o) => !o.isContainer).toList();

    if (l2Containers.isEmpty) {
      if (l2Items.isNotEmpty) {
        buckets.add(
          _AlbumBucket(
            id: dateNode.id,
            title: _safeTitle(dateNode),
            date: null,
            directItems: l2Items,
          ),
        );
      }
      return _sortedBuckets(buckets);
    }

    for (final container in l2Containers) {
      buckets.add(
        _AlbumBucket(
          id: container.id,
          title: _safeTitle(container),
          date: AlbumPhoto.dateFromBucketTitle(container.title),
        ),
      );
    }
    return _sortedBuckets(buckets);
  }

  List<_AlbumBucket> _sortedBuckets(List<_AlbumBucket> buckets) {
    buckets.sort((a, b) {
      final aDate = a.date;
      final bDate = b.date;
      if (aDate != null && bDate != null && aDate != bDate) {
        return bDate.compareTo(aDate);
      }
      if (aDate != null && bDate == null) return -1;
      if (aDate == null && bDate != null) return 1;
      return 0;
    });
    return buckets;
  }

  DlnaObject? _pickContainer(List<DlnaObject> containers, List<String> tokens) {
    for (final container in containers) {
      final haystack = '${container.id} ${container.title}'.toLowerCase();
      if (tokens.any(haystack.contains)) return container;
    }
    return null;
  }

  String _safeTitle(DlnaObject object) =>
      object.title.trim().isEmpty ? object.id : object.title.trim();

  List<AlbumPhoto> _photosFrom(
    _AlbumBucket bucket,
    Iterable<DlnaObject> items,
  ) {
    final photos = items
        .map(
          (object) => AlbumPhoto(
            object: object,
            bucketId: bucket.id,
            bucketTitle: bucket.title,
            bucketDate: bucket.date,
          ),
        )
        .toList();
    photos.sort(
      (a, b) => b.filename.toLowerCase().compareTo(a.filename.toLowerCase()),
    );
    return photos;
  }

  bool _isCurrent(int token) => token == _albumToken && _client != null;

  // ---------------------------------------------------------------------------
  // Photo selection
  // ---------------------------------------------------------------------------

  void enterSelectionMode([AlbumPhoto? photo]) {
    if (!isConnected) return;
    _selectionMode = true;
    if (photo != null) _pendingPhotos[photo.id] = photo;
    _notify({CameraChange.selection});
  }

  void exitSelectionMode() {
    if (!_selectionMode) return;
    _selectionMode = false;
    _notify({CameraChange.selection});
  }

  void togglePhotoSelection(AlbumPhoto photo) {
    if (!isConnected) return;
    if (_pendingPhotos.remove(photo.id) == null) {
      _pendingPhotos[photo.id] = photo;
    }
    _notify({CameraChange.selection});
  }

  void removePhotoSelection(String photoId) {
    if (_pendingPhotos.remove(photoId) != null) {
      _notify({CameraChange.selection});
    }
  }

  void selectAllPhotos() {
    if (!isConnected || _photos.isEmpty) return;
    final entering = !_selectionMode;
    _selectionMode = true;
    final changed = _setPendingPhotos(_photos, selected: true);
    if (entering || changed) _notify({CameraChange.selection});
  }

  /// Applies one selection state to [photos] and notifies once. The album's
  /// drag gesture uses this to select a whole run without per-photo rebuilds.
  void setPhotosSelection(
    Iterable<AlbumPhoto> photos, {
    required bool selected,
  }) {
    if (!isConnected || !_setPendingPhotos(photos, selected: selected)) return;
    _notify({CameraChange.selection});
  }

  bool _setPendingPhotos(
    Iterable<AlbumPhoto> photos, {
    required bool selected,
  }) {
    var changed = false;
    for (final photo in photos) {
      if (selected) {
        if (!_pendingPhotos.containsKey(photo.id)) changed = true;
        _pendingPhotos[photo.id] = photo;
      } else if (_pendingPhotos.remove(photo.id) != null) {
        changed = true;
      }
    }
    return changed;
  }

  void clearPhotoSelection() {
    if (_pendingPhotos.isEmpty) return;
    _pendingPhotos.clear();
    _notify({CameraChange.selection});
  }

  // ---------------------------------------------------------------------------
  // Download queue
  // ---------------------------------------------------------------------------

  /// Queues [photos] in the supplied order and starts the parallel worker pool.
  /// Returns a user-facing error when nothing could be queued.
  String? enqueueDownloads(Iterable<AlbumPhoto> photos) {
    if (_client == null || !isConnected) return '请先连接相机';
    final requested = photos.toList();
    if (requested.isEmpty) return '请先选择照片';

    final activeIds = _downloadTasks
        .where((task) => task.isActive)
        .map((task) => task.photo.id)
        .toSet();

    var added = 0;
    var selectionChanged = false;
    var missingAddress = 0;
    for (final photo in requested) {
      if (activeIds.contains(photo.id)) continue;
      final res = photo.importResFor(_settings);
      if (res == null) {
        missingAddress++;
        continue;
      }
      final task = DownloadTask(
        id: 'download-${_downloadSequence++}',
        photo: photo,
        res: res,
      );
      if (added == 0 && !_downloadTasks.any((existing) => existing.isActive)) {
        // Starting a fresh batch: the previous notification may still be on
        // screen as a completed summary.
        _notificationTaskIds.clear();
        _notificationFinished = false;
        _lastNotificationUpdate = null;
      }
      _downloadTasks.add(task);
      if (_pendingPhotos.remove(photo.id) != null) selectionChanged = true;
      _notificationTaskIds.add(task.id);
      activeIds.add(photo.id);
      added++;
    }

    if (added == 0) {
      if (requested.every((photo) => activeIds.contains(photo.id))) {
        return '所选照片已在下载队列中';
      }
      return missingAddress > 0 ? '所选照片没有可用的下载地址' : '没有可下载的照片';
    }

    _updateDownloadNotification(force: true);
    _notify({
      CameraChange.downloads,
      if (selectionChanged) CameraChange.selection,
    });
    _wakeDownloadQueue();
    unawaited(_processDownloadQueue());
    return null;
  }

  /// Convenience for a single photo; resolves when the task settles.
  Future<void> importPhoto(AlbumPhoto photo) async {
    enqueueDownloads([photo]);
    await taskFor(photo.id)?.done;
  }

  void retryDownload(DownloadTask task) {
    if (task.status == DownloadStatus.paused) {
      resumeDownload(task);
      return;
    }
    if (!task.status.canRetry) return;
    if (!_downloadTasks.contains(task)) return;
    if (!_prepareTaskForQueue(task)) return;
    _startQueueAfterChange();
  }

  void resumeDownload(DownloadTask task) {
    if (task.status != DownloadStatus.paused) return;
    if (!_downloadTasks.contains(task)) return;
    if (!_prepareTaskForQueue(task)) return;
    _startQueueAfterChange();
  }

  void retryDownloads(Iterable<DownloadTask> tasks) {
    var changed = false;
    for (final task in tasks.toList(growable: false)) {
      if (!task.status.canRetry && task.status != DownloadStatus.paused) {
        continue;
      }
      if (!_downloadTasks.contains(task)) continue;
      changed = _prepareTaskForQueue(task) || changed;
    }
    if (changed) _startQueueAfterChange();
  }

  void resumeDownloads(Iterable<DownloadTask> tasks) {
    var changed = false;
    for (final task in tasks.toList(growable: false)) {
      if (task.status != DownloadStatus.paused) continue;
      if (!_downloadTasks.contains(task)) continue;
      changed = _prepareTaskForQueue(task) || changed;
    }
    if (changed) _startQueueAfterChange();
  }

  /// Stops selected queued/downloading tasks without discarding them. A
  /// running transfer is aborted; the task can be resumed later.
  void pauseDownloads(Iterable<DownloadTask> tasks) {
    var changed = false;
    for (final task in tasks.toList(growable: false)) {
      if (!_downloadTasks.contains(task)) continue;
      if (task.status != DownloadStatus.queued &&
          task.status != DownloadStatus.downloading) {
        continue;
      }
      task.cancellation?.cancel();
      task
        ..status = DownloadStatus.paused
        ..error = null;
      _notificationTaskIds.remove(task.id);
      // A queued task has no worker to call complete(), and a paused task is
      // no longer waiting on the original import future.
      task.complete();
      changed = true;
    }
    if (!changed) return;
    _lastNotificationUpdate = null;
    _notify({CameraChange.downloads});
    _updateDownloadNotification(force: true);
    _wakeDownloadQueue();
  }

  /// Cancels selected queued/downloading/paused tasks. They remain in the list
  /// as canceled records so they can be retried or removed.
  void cancelDownloads(Iterable<DownloadTask> tasks) {
    var changed = false;
    for (final task in tasks.toList(growable: false)) {
      if (!_downloadTasks.contains(task)) continue;
      if (!task.status.isActive && task.status != DownloadStatus.paused) {
        continue;
      }
      task.cancellation?.cancel();
      task
        ..status = DownloadStatus.canceled
        ..error = '已取消'
        ..progress = null;
      _notificationTaskIds.remove(task.id);
      // Queued/paused tasks have no running worker to call complete().
      task.complete();
      changed = true;
    }
    if (!changed) return;
    _lastNotificationUpdate = null;
    _notify({CameraChange.downloads});
    _updateDownloadNotification(force: true);
    _wakeDownloadQueue();
  }

  bool _prepareTaskForQueue(DownloadTask task) {
    task
      ..runGeneration = task.runGeneration + 1
      ..status = DownloadStatus.queued
      ..progress = null
      ..received = 0
      ..total = task.res.size
      ..error = null
      ..result = null
      ..cancellation = null;
    _notificationTaskIds.add(task.id);
    return true;
  }

  void _startQueueAfterChange() {
    _notificationFinished = false;
    _lastNotificationUpdate = null;
    _updateDownloadNotification(force: true);
    _notify({CameraChange.downloads});
    _wakeDownloadQueue();
    unawaited(_processDownloadQueue());
  }

  void removeDownloadTask(DownloadTask task) {
    if (task.isActive) return;
    if (_downloadTasks.remove(task)) {
      task.complete();
      _notify({CameraChange.downloads});
    }
  }

  void clearFinishedDownloads() {
    final removed = _downloadTasks
        .where(
          (task) =>
              task.status == DownloadStatus.completed ||
              task.status == DownloadStatus.failed ||
              task.status == DownloadStatus.canceled,
        )
        .toList(growable: false);
    if (removed.isEmpty) return;
    _downloadTasks.removeWhere(
      (task) =>
          task.status == DownloadStatus.completed ||
          task.status == DownloadStatus.failed ||
          task.status == DownloadStatus.canceled,
    );
    for (final task in removed) {
      task.complete();
    }
    _notify({CameraChange.downloads});
  }

  /// Seeds the queue for widget tests without a camera or a downloader.
  @visibleForTesting
  void debugSeedDownloadTasks(List<DownloadTask> tasks) {
    _downloadTasks
      ..clear()
      ..addAll(tasks);
    _notify({CameraChange.downloads});
  }

  void _wakeDownloadQueue() {
    final wake = _downloadWake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  /// Holds the Android foreground service for as long as a download queue is
  /// active.
  ///
  /// The service keeps the process alive with the screen off and holds the
  /// partial wake lock and the high-performance Wi-Fi lock. It is toggled
  /// synchronously with the queue instead of on a grace timer: the platform
  /// calls are ordered, so a batch that grows again starts the service back up,
  /// and a widget test never leaves a timer pending after the queue drains.
  void _syncForegroundTransfer() {
    if (_disposed) return;
    final wants = _downloadTasks.any(
      (task) =>
          task.status == DownloadStatus.queued ||
          task.status == DownloadStatus.downloading,
    );
    if (wants == _foregroundRunning) return;
    _foregroundRunning = wants;
    unawaited(wants ? _foregroundTransfer.start() : _foregroundTransfer.stop());
  }

  Future<void> _processDownloadQueue() async {
    if (_processingDownloads) return;
    _processingDownloads = true;
    _notify({CameraChange.downloads});

    final active = <Future<void>>[];
    try {
      while (!_disposed) {
        // One PTP/IP socket serves one object at a time: interleaving two
        // transfers would interleave their chunk requests, and a single failed
        // read tears the socket down for both. This client holds one session for
        // the whole batch for the same reason.
        final limit = _client is PtpIpClient ? 1 : _settings.parallelDownloads;
        // Hand the rest of the queue to the platform downloader. iOS runs it
        // in a background URLSession, so leaving the app cannot stall the
        // import; elsewhere this is a no-op.
        _primeBackgroundQueue(limit);
        while (active.length < limit) {
          final task = _nextQueuedDownload();
          if (task == null) break;
          final future = _runDownloadTask(task);
          active.add(future);
          unawaited(future.whenComplete(() => active.remove(future)));
        }
        if (active.isEmpty) break;

        // Wake early when the queue grows or the concurrency setting changes,
        // so newly available slots are used without waiting for a finish.
        final wake = Completer<void>();
        _downloadWake = wake;
        await Future.any<void>([Future.any<void>(active), wake.future]);
        if (identical(_downloadWake, wake)) _downloadWake = null;
      }
    } finally {
      _downloadWake = null;
      _processingDownloads = false;
      _lastDownloadNotify = null;
      _resetDownloadSpeed();
      _notify({CameraChange.downloads});
      _finishDownloadNotification();
    }
  }

  /// Routes each progress callback's byte delta into the current speed window.
  /// Deltas are added, never subtracted, so a finished or paused task cannot
  /// drag the aggregate rate down.
  void _sampleDownloadBytes(int bytes) {
    final now = DateTime.now();
    final start = _downloadSpeedWindowStart;
    if (start == null) {
      _downloadSpeedWindowStart = now;
      _downloadSpeedWindowBytes = bytes;
      return;
    }
    _downloadSpeedWindowBytes += bytes;
    final elapsed = now.difference(start);
    if (elapsed < _downloadSpeedWindow) return;
    _downloadBytesPerSecond =
        _downloadSpeedWindowBytes / (elapsed.inMicroseconds / 1000000);
    _downloadSpeedWindowStart = now;
    _downloadSpeedWindowBytes = 0;
  }

  void _resetDownloadSpeed() {
    _downloadBytesPerSecond = 0;
    _downloadSpeedWindowBytes = 0;
    _downloadSpeedWindowStart = null;
  }

  DownloadTask? _nextQueuedDownload() {
    for (final task in _downloadTasks) {
      if (task.status == DownloadStatus.queued) return task;
    }
    return null;
  }

  /// Hands the photos that are still queued for the current batch to the
  /// platform downloader, which may own a background session (iOS). Tasks from
  /// an earlier batch are excluded so its total cannot swallow this one's.
  void _primeBackgroundQueue(int concurrency) {
    final queued = <PrimedDownload>[];
    for (final task in _downloadTasks) {
      if (task.status != DownloadStatus.queued) continue;
      if (!_notificationTaskIds.contains(task.id)) continue;
      queued.add(
        PrimedDownload(
          ticket: DownloadTicket(
            queueId: task.id,
            thumbnailUrl: task.photo.preview?.url,
          ),
          res: task.res,
          fileName: task.photo.filename,
          profile: task.res.profile,
        ),
      );
    }
    final downloader = _downloader;
    if (downloader is QueuePrimingDownloader) {
      downloader.primeQueue(
        queued,
        concurrency: concurrency,
        batchTotal: _notificationTaskIds.length,
      );
    }
  }

  Future<void> _runDownloadTask(DownloadTask task) async {
    final generation = _downloadGeneration;
    final cancellation = DownloadCancellation();
    final run = task.runGeneration + 1;
    // A fresh burst starts from zero instead of inheriting the previous run's
    // rate; other live transfers keep feeding the current window.
    if (!_downloadTasks.any(
      (other) => other != task && other.status == DownloadStatus.downloading,
    )) {
      _resetDownloadSpeed();
    }
    task
      ..runGeneration = run
      ..cancellation = cancellation
      ..status = DownloadStatus.downloading
      ..progress = 0
      ..received = 0
      ..total = task.res.size
      ..error = null;
    _notify({CameraChange.downloads});
    _updateDownloadNotification(force: true);

    try {
      final DownloadResult result;
      if (task.res.url.startsWith('asset://')) {
        final totalBytes = task.res.size ?? 16 * 1024 * 1024;
        for (var step = 1; step <= 5; step++) {
          await Future<void>.delayed(const Duration(milliseconds: 220));
          if (cancellation.isCanceled) {
            throw const DownloadCanceledException();
          }
          if (generation != _downloadGeneration ||
              task.runGeneration != run ||
              task.status != DownloadStatus.downloading) {
            return;
          }
          final received = (totalBytes * step / 5).round();
          _sampleDownloadBytes((totalBytes / 5).round());
          task
            ..received = received
            ..total = totalBytes
            ..progress = step / 5;
          _notify({CameraChange.downloads});
        }
        result = DownloadResult(
          path: task.res.url,
          displayPath: '相册 / Darkroom',
          bytes: totalBytes,
          fileName: task.photo.filename,
          profile: task.res.profile,
        );
      } else {
        result = await _downloader.download(
          task.res,
          fileName: task.photo.filename,
          profile: task.res.profile,
          // The same id the queue was primed with: native may already be
          // running this transfer while Flutter was suspended.
          ticket: DownloadTicket(
            queueId: task.id,
            thumbnailUrl: task.photo.preview?.url,
          ),
          cancellation: cancellation,
          onProgress: (received, total) {
            if (generation != _downloadGeneration) return;
            if (task.runGeneration != run) return;
            if (task.status != DownloadStatus.downloading) return;
            final delta = received - task.received;
            if (delta > 0) _sampleDownloadBytes(delta);
            task
              ..received = received
              ..total = total ?? task.total;
            final now = DateTime.now();
            final shouldNotify =
                _lastDownloadNotify == null ||
                now.difference(_lastDownloadNotify!) >
                    const Duration(milliseconds: 120);
            if (!shouldNotify) return;
            _lastDownloadNotify = now;
            final resolvedTotal = task.total;
            task.progress = resolvedTotal != null && resolvedTotal > 0
                ? (received / resolvedTotal).clamp(0.0, 1.0).toDouble()
                : null;
            _notify({CameraChange.downloads});
            _updateDownloadNotification();
          },
        );
      }

      if (task.runGeneration != run) return;
      if (task.status == DownloadStatus.paused ||
          task.status == DownloadStatus.canceled) {
        // The user paused/canceled just as the transfer finished.
      } else if (generation != _downloadGeneration || _disposed) {
        task
          ..status = DownloadStatus.failed
          ..error = '已断开相机连接';
      } else {
        task
          ..result = result
          ..status = DownloadStatus.completed
          ..progress = 1
          ..error = null;
        _downloads[task.photo.id] = result;
      }
    } on DownloadCanceledException {
      if (task.runGeneration == run &&
          task.status != DownloadStatus.paused &&
          task.status != DownloadStatus.canceled) {
        task
          ..status = DownloadStatus.canceled
          ..error = '已取消';
        task.progress = null;
      }
    } catch (error) {
      if (task.runGeneration == run &&
          task.status != DownloadStatus.paused &&
          task.status != DownloadStatus.canceled) {
        task
          ..status = DownloadStatus.failed
          ..progress = null
          ..error = describeImportError(error);
      }
      if (_looksLikeConnectionLoss(error)) _handleConnectionLost();
    } finally {
      if (task.runGeneration == run) {
        task.cancellation = null;
        task.complete();
      }
      _notify({CameraChange.downloads});
      _updateDownloadNotification(force: true);
    }
  }

  /// Mirrors the current batch into the Android progress notification.
  /// Progress snapshots are throttled; status changes pass `force`.
  void _updateDownloadNotification({bool force = false}) {
    if (_notificationFinished || _notificationTaskIds.isEmpty) return;
    final tasks = _downloadTasks
        .where((task) => _notificationTaskIds.contains(task.id))
        .toList(growable: false);
    if (tasks.isEmpty) return;

    final total = tasks.length;
    var completed = 0;
    var failed = 0;
    var activeFraction = 0.0;
    for (final task in tasks) {
      if (task.status == DownloadStatus.completed) {
        completed++;
      } else if (task.status == DownloadStatus.failed) {
        failed++;
      } else if (task.status == DownloadStatus.downloading) {
        activeFraction += (task.progress ?? 0).clamp(0.0, 1.0).toDouble();
      }
    }

    final percent = (((completed + failed + activeFraction) / total) * 100)
        .round()
        .clamp(0, 100)
        .toInt();
    final now = DateTime.now();
    if (!force &&
        _lastNotificationUpdate != null &&
        now.difference(_lastNotificationUpdate!) <
            const Duration(milliseconds: 500)) {
      return;
    }
    _lastNotificationUpdate = now;
    _downloadNotifier.showProgress(
      completed: completed,
      total: total,
      percent: percent,
      failed: failed,
    );
  }

  void _finishDownloadNotification() {
    if (_notificationFinished || _notificationTaskIds.isEmpty) return;
    final tasks = _downloadTasks
        .where((task) => _notificationTaskIds.contains(task.id))
        .toList(growable: false);
    _notificationFinished = true;
    _notificationTaskIds.clear();
    _lastNotificationUpdate = null;
    if (tasks.isEmpty) {
      _downloadNotifier.cancel();
      return;
    }
    final total = tasks.length;
    final completed = tasks
        .where((task) => task.status == DownloadStatus.completed)
        .length;
    final failed = tasks
        .where((task) => task.status == DownloadStatus.failed)
        .length;
    _downloadNotifier.complete(
      completed: completed,
      total: total,
      failed: failed,
    );
  }

  void setQuality(TransferQuality value) =>
      _updateSettings(_settings.copyWith(quality: value));

  bool get showTabLabels => _settings.showTabLabels;

  void setShowTabLabels(bool value) {
    if (value == _settings.showTabLabels) return;
    _updateSettings(_settings.copyWith(showTabLabels: value));
  }

  void setParallelDownloads(int value) {
    final next = AppSettings.clampParallelDownloads(value);
    if (next == _settings.parallelDownloads) return;
    _updateSettings(_settings.copyWith(parallelDownloads: next));
    _wakeDownloadQueue();
  }

  /// Updates the connection address. With an active camera the address belongs
  /// to that device, so the device record is updated as well; otherwise it
  /// becomes the default address used for the next added camera.
  void setDdUrl(String value) {
    if (validateDdUrl(value) != null) return;
    final address = value.trim();
    final camera = activeCamera;
    if (camera == null) {
      _updateSettings(_settings.copyWith(ddUrl: address));
      return;
    }
    final updated = camera.copyWith(ddUrl: address);
    _updateSettings(
      _settings.copyWith(
        cameras: _replaceCameraInList(_settings.cameras, updated),
        ddUrl: address,
      ),
    );
  }

  void resetDdUrl() => setDdUrl(AppConfig.defaultDdUrl);

  static List<PairedCamera> _replaceCameraInList(
    List<PairedCamera> cameras,
    PairedCamera camera,
  ) {
    return [
      for (final existing in cameras)
        if (existing.ssid == camera.ssid) camera else existing,
    ];
  }

  void _updateSettings(AppSettings next, {bool persist = true}) {
    _settings = next;
    _notify({CameraChange.settings});
    if (persist) unawaited(_settingsStore.save(next));
  }

  // ---------------------------------------------------------------------------
  // Camera pairing
  // ---------------------------------------------------------------------------

  /// Loads platform capabilities once (NFC radio, automatic Wi-Fi joining,
  /// secure credential storage). Missing plugin implementations degrade to
  /// "unsupported" rather than failing the page.
  Future<void> refreshPairingCapabilities({bool force = false}) async {
    if (_disposed) return;
    if (_pairingCapabilitiesLoaded && !force) return;
    try {
      final capabilities = await _pairingService.capabilities();
      if (_disposed) return;
      _pairingCapabilities = capabilities;
    } catch (_) {
      if (_disposed) return;
      _pairingCapabilities = PairingCapabilities.unsupported;
    }
    _pairingCapabilitiesLoaded = true;
    _notify({CameraChange.connection});
  }

  Future<void> _loadKnownPasswords() async {
    for (final camera in _settings.cameras) {
      await _ensurePassword(camera.ssid);
      if (_disposed) return;
    }
  }

  /// Returns the saved password for [ssid], reading the platform secure store
  /// once per SSID. An empty string means the password is known to be absent.
  Future<String?> _ensurePassword(String ssid) {
    final cached = _passwords[ssid];
    if (cached != null) return Future<String?>.value(cached);
    final pending = _passwordFutures[ssid];
    if (pending != null) return pending;
    final future = _readPassword(ssid);
    _passwordFutures[ssid] = future;
    return future.whenComplete(() {
      if (identical(_passwordFutures[ssid], future)) {
        _passwordFutures.remove(ssid);
      }
    });
  }

  Future<String?> _readPassword(String ssid) async {
    try {
      final stored = await _pairingService.loadPassword(ssid);
      if (_disposed) return null;
      final password = stored?.trim() ?? '';
      _passwords[ssid] = password;
      _notify({CameraChange.connection});
      return password;
    } catch (_) {
      if (!_disposed) _passwords[ssid] = '';
      return null;
    }
  }

  /// Opens the native NFC reader and pairs with the tag it reads.
  Future<void> startNfcPairing() async {
    if (_disposed || _pairingPhase.isBusy) return;
    await refreshPairingCapabilities();
    if (_disposed) return;
    if (!_pairingCapabilities.nfc) {
      _pairingPhase = PairingPhase.error;
      _pairingMessage = null;
      _pairingError = '当前设备不支持 NFC 配对，请使用手动配对。';
      _notify({CameraChange.connection});
      return;
    }

    final run = ++_pairingRun;
    _nfcReadSsid = null;
    _pairingPhase = PairingPhase.scanningNfc;
    _pairingError = null;
    _pairingMessage = '请将手机靠近相机的 NFC 标记';
    _notify({CameraChange.connection});

    try {
      final payload = await _pairingService.readNfcTag();
      if (!_pairingRunActive(run)) return;
      if (payload == null) {
        _pairingPhase = PairingPhase.idle;
        _pairingMessage = '已取消 NFC 配对';
        _pairingError = null;
        _notify({CameraChange.connection});
        return;
      }
      final credentials = PairingParser.parseTagPayload(
        payload.text,
        pmmHex: payload.pmmHex,
      );
      if (credentials == null) {
        _pairingPhase = PairingPhase.error;
        _pairingMessage = null;
        _pairingError = '没有从 NFC 标签读到相机 Wi-Fi 信息，请手动配对。';
        _notify({CameraChange.connection});
        return;
      }
      final error = await addCamera(credentials);
      if (!_pairingRunActive(run)) return;
      if (error != null) {
        _failPairing(error);
      } else {
        // §4.2 step 3: hold the read confirmation briefly so the page can
        // show the live check and the network it read before swapping to the
        // saved state.
        _nfcReadSsid = PairingParser.normalizeSsid(credentials.ssid);
        _notify({CameraChange.connection});
      }
    } on PairingException catch (error) {
      if (!_pairingRunActive(run)) return;
      _pairingPhase = PairingPhase.error;
      _pairingMessage = null;
      _pairingError = error.message;
      _notify({CameraChange.connection});
    } catch (error) {
      if (!_pairingRunActive(run)) return;
      _pairingPhase = PairingPhase.error;
      _pairingMessage = null;
      _pairingError = '读取 NFC 标签失败，请重试或手动配对。';
      _notify({CameraChange.connection});
    }
  }

  /// Stops a connection attempt in flight (§4.2 "Cancel is available while
  /// connecting"): the Wi-Fi join and the DD probes are abandoned and the
  /// panel returns to its saved state without reporting a failure.
  void cancelConnection() {
    final busy =
        _pairingPhase == PairingPhase.joiningWifi ||
        _pairingPhase == PairingPhase.connectingCamera ||
        _phase == ConnectionPhase.connecting;
    if (!busy) return;
    final wasJoiningWifi = _pairingPhase == PairingPhase.joiningWifi;
    _pairingRun++;
    _connectGeneration++;
    _connectingClient?.close();
    _connectingClient = null;
    _pairingPhase = PairingPhase.idle;
    _pairingMessage = null;
    _pairingError = null;
    _failedStep = null;
    if (_phase == ConnectionPhase.connecting) {
      _phase = ConnectionPhase.idle;
      _connectionError = null;
    }
    if (wasJoiningWifi) {
      // Release the native Wi-Fi join request so an immediate retry is not
      // rejected as BUSY while the abandoned request waits for its timeout.
      unawaited(_pairingService.disconnectCameraWifi());
    }
    _notify({CameraChange.connection});
  }

  /// Aborts an in-flight NFC scan. A Wi-Fi join already handed to the system
  /// keeps running; the page simply stops showing progress.
  void cancelPairing() {
    if (!_pairingPhase.isBusy) return;
    _pairingRun++;
    unawaited(_pairingService.cancelNfcRead());
    _pairingPhase = PairingPhase.idle;
    _pairingMessage = null;
    _pairingError = null;
    _notify({CameraChange.connection});
  }

  /// Saves a camera and its Wi-Fi password without joining the network or
  /// connecting to the camera. Returns a user-facing error, or null on success.
  ///
  /// Adding a device is intentionally independent of the current network: the
  /// camera's SSID and password are taken from the form (or NFC tag) and stored
  /// for the later "连接相机" action.
  Future<String?> addCamera(
    CameraCredentials credentials, {
    PairedCamera? replacing,
  }) async {
    if (_disposed) return '应用已关闭';
    final validation = PairingParser.validateSsid(credentials.ssid);
    if (validation != null) return validation;

    final ssid = PairingParser.normalizeSsid(credentials.ssid);
    final previous = replacing ?? _settings.cameraForSsid(ssid);
    final typedPassword = PairingParser.normalizePassword(credentials.password);
    var password = typedPassword;
    if (password.isEmpty) {
      password = await _ensurePassword(ssid) ?? '';
      if (_disposed) return '应用已关闭';
    }
    if (password.isEmpty) return '请输入相机 Wi-Fi 密码';

    final adapterId =
        credentials.adapterId ?? previous?.adapterId ?? CameraBrand.sony;
    final isNikon = adapterId == CameraBrand.nikon;
    final model = credentials.modelName?.trim();
    final typedAddress = credentials.ddUrl?.trim();
    final previousAddress = previous?.adapterId == adapterId
        ? previous?.ddUrl.trim()
        : null;
    final address = typedAddress != null && typedAddress.isNotEmpty
        ? typedAddress
        : (previousAddress != null && previousAddress.isNotEmpty
              ? previousAddress
              : (isNikon ? '' : AppConfig.initialDdUrl));
    if (address.isEmpty) {
      return '请输入尼康相机的 PTP/IP 地址（如 ptp://192.168.1.1:15740）';
    }
    final addressError = validateDdUrl(address);
    if (addressError != null) return addressError;

    final camera = PairedCamera(
      ssid: ssid,
      ddUrl: address,
      source: credentials.source,
      pairedAt: previous?.pairedAt ?? DateTime.now(),
      modelName: model != null && model.isNotEmpty
          ? model
          : previous?.modelName,
      adapterId: adapterId,
    );

    try {
      await _pairingService.savePassword(ssid, password);
    } catch (_) {
      // The in-memory cache still covers this run; unsupported platforms have
      // no secure store to write to.
    }
    if (_disposed) return '应用已关闭';
    _passwords[ssid] = password;

    // Re-pairing can change the SSID. Drop the previous record and password
    // instead of leaving a dead camera in the list.
    final removedSsid = previous != null && previous.ssid != ssid
        ? previous.ssid
        : null;
    if (removedSsid != null) {
      try {
        await _pairingService.deletePassword(removedSsid);
      } catch (_) {
        // The old record is gone even if the secure store is unavailable.
      }
      _passwords.remove(removedSsid);
    }

    final active = _settings.activeCamera;
    final replacesActive = active != null && active.ssid == ssid;
    if (isConnected && !replacesActive) {
      // Adding another camera makes it the selected device; do not leave the UI
      // connected to a different camera.
      disconnect();
    }

    final cameras = <PairedCamera>[
      for (final existing in _settings.cameras)
        if (existing.ssid != ssid && existing.ssid != removedSsid) existing,
    ];
    if (previous != null) {
      final index = _settings.cameras.indexWhere(
        (existing) => existing.ssid == previous.ssid,
      );
      if (index >= 0 && index <= cameras.length) {
        cameras.insert(index, camera);
      } else {
        cameras.add(camera);
      }
    } else {
      cameras.add(camera);
    }

    _pairingPhase = PairingPhase.paired;
    _pairingMessage = null;
    _pairingError = null;
    if (!isConnected) {
      // A fresh device (or updated credentials) starts from a clean slate
      // instead of inheriting the previous camera's failure banner.
      _phase = ConnectionPhase.idle;
      _connectionError = null;
      _connectionLost = false;
    }
    _updateSettings(
      _settings.copyWith(
        cameras: List<PairedCamera>.unmodifiable(cameras),
        activeCameraSsid: ssid,
        ddUrl: address,
      ),
    );
    _notify({CameraChange.connection, CameraChange.settings});
    return null;
  }

  /// Compatibility entry point used by older callers. New code should use
  /// [addCamera] so it can show the returned validation message.
  Future<void> pairWithCredentials(CameraCredentials credentials) async {
    if (_disposed || _pairingPhase.isBusy) return;
    await refreshPairingCapabilities();
    if (_disposed) return;
    final error = await addCamera(credentials);
    if (error != null) _failPairing(error);
  }

  /// Makes [camera] the selected device. The caller decides when to connect;
  /// switching only changes the remembered target and its address.
  bool selectCamera(PairedCamera camera) {
    if (_disposed || _pairingPhase.isBusy || isConnecting) return false;
    final active = _settings.activeCamera;
    if (active?.ssid == camera.ssid) return true;

    if (isConnected) disconnect();
    _pairingRun++;
    _phase = ConnectionPhase.idle;
    _connectionError = null;
    _connectionLost = false;
    _pairingPhase = PairingPhase.idle;
    _pairingMessage = null;
    _pairingError = null;
    final address = camera.ddUrl.trim().isNotEmpty
        ? camera.ddUrl.trim()
        : AppConfig.initialDdUrl;
    _updateSettings(
      _settings.copyWith(activeCameraSsid: camera.ssid, ddUrl: address),
    );
    _notify({CameraChange.connection, CameraChange.settings});
    unawaited(_ensurePassword(camera.ssid));
    return true;
  }

  /// Joins the active camera's saved Wi-Fi (when the platform supports it) and
  /// then connects to that camera's DLNA endpoint.
  ///
  /// [force] skips the "not on the saved network" check, which is used by the
  /// iOS join guide once the camera has answered (see [checkManualJoin]).
  Future<void> connectCamera({bool force = false}) async {
    if (_disposed || _pairingPhase.isBusy || isConnecting) return;
    final camera = activeCamera;
    if (camera == null) {
      _failPairing('还没有添加相机，请先在设备列表中添加相机。');
      return;
    }

    if (camera.ddUrl == 'demo://camera') {
      await _connectDemoCamera(camera);
      return;
    }

    await refreshPairingCapabilities();
    if (_disposed) return;
    if (isConnected && _connectedDdUrl == _settings.ddUrl.trim()) {
      _pairingPhase = PairingPhase.paired;
      _pairingMessage = null;
      _pairingError = null;
      _notify({CameraChange.connection});
      return;
    }

    final manualWifiRequired =
        !_pairingCapabilities.wifiJoin && _mobileWifiPlatform;
    final run = ++_pairingRun;
    _pairingError = null;
    _failedStep = null;
    _pairingPhase = PairingPhase.joiningWifi;
    _pairingMessage = _pairingCapabilities.wifiJoin
        ? '正在连接 ${camera.ssid}…'
        : '正在检查相机连接…';
    _notify({CameraChange.connection});

    final onCameraWifi = await _isOnCameraWifi(camera.ssid);
    if (!_pairingRunActive(run)) return;

    if (!onCameraWifi) {
      if (_pairingCapabilities.wifiJoin) {
        final password = await _ensurePassword(camera.ssid);
        if (!_pairingRunActive(run)) return;
        if (password == null || password.isEmpty) {
          _failPairing('没有保存「${camera.ssid}」的 Wi-Fi 密码，请重新添加这台相机。');
          return;
        }
        final result = await _pairingService.joinCameraWifi(
          ssid: camera.ssid,
          password: password,
        );
        if (!_pairingRunActive(run)) return;
        if (!result.ok) {
          _failPairing(_joinErrorMessage(result));
          return;
        }
      } else if (!force && manualWifiRequired) {
        // iOS cannot read the current network without an extra entitlement,
        // so "not on the camera Wi-Fi" is often just "unknown". Ask the camera
        // directly first: a phone already on its network connects in one tap
        // instead of being sent to Settings for nothing.
        if (!await _quickProbe()) {
          if (!_pairingRunActive(run)) return;
          _parkManual(camera, missed: false);
          return;
        }
        if (!_pairingRunActive(run)) return;
      }
    }

    _pairingPhase = PairingPhase.connectingCamera;
    _pairingMessage = '正在连接相机…';
    _notify({CameraChange.connection});
    await _connectWithRetries(run);
    if (!_pairingRunActive(run)) return;
    if (isConnected) {
      _pairingPhase = PairingPhase.paired;
      _pairingMessage = null;
      _pairingError = null;
      _manualJoinMissed = false;
    } else if (manualWifiRequired && !onCameraWifi) {
      // Manual mobile platforms: keep the actionable Wi-Fi guidance instead of
      // a generic connection error, and say the camera was not found.
      _phase = ConnectionPhase.idle;
      _connectionError = null;
      _pairingPhase = PairingPhase.manual;
      _manualJoinMissed = true;
      _pairingMessage = _manualMessage(camera, missed: true);
      _pairingError = null;
    } else {
      _pairingPhase = PairingPhase.error;
      _pairingMessage = null;
      _failedStep = ConnectionStep.service;
      _pairingError = _connectionError ?? 'Wi-Fi 已连接，但相机没有响应。请确认相机处于发送图片界面。';
    }
    _notify({CameraChange.connection});
  }

  Future<void> _connectDemoCamera(PairedCamera camera) async {
    final run = ++_pairingRun;
    _pairingError = null;
    _failedStep = null;
    _connectionError = null;
    _connectionLost = false;
    _pairingPhase = PairingPhase.joiningWifi;
    _pairingMessage = '正在连接 ${camera.ssid}…';
    _notify({CameraChange.connection});

    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (!_pairingRunActive(run)) return;

    _phase = ConnectionPhase.connecting;
    _pairingPhase = PairingPhase.connectingCamera;
    _pairingMessage = '正在连接相机…';
    _notify({CameraChange.connection});

    await Future<void>.delayed(const Duration(milliseconds: 650));
    if (!_pairingRunActive(run)) return;

    const specs = [
      (
        id: 'demo-01',
        name: 'DSC04821.JPG',
        asset: 'asset://assets/samples/sample_01.png',
        res: '4000x6000',
        size: 18420000,
        date: '2026-12-08',
        lens: 'FE 35mm F1.4 GM',
        focal: 35.0,
        f: 1.4,
        shutter: 1 / 500,
        iso: 100,
      ),
      (
        id: 'demo-02',
        name: 'DSC04819.JPG',
        asset: 'asset://assets/samples/sample_02.png',
        res: '6000x4000',
        size: 21350000,
        date: '2026-12-08',
        lens: 'FE 24-70mm F2.8 GM II',
        focal: 50.0,
        f: 2.8,
        shutter: 1 / 250,
        iso: 200,
      ),
      (
        id: 'demo-03',
        name: 'DSC04814.ARW',
        asset: 'asset://assets/samples/sample_03.png',
        res: '4000x6000',
        size: 36800000,
        date: '2026-12-08',
        lens: 'FE 85mm F1.4 GM',
        focal: 85.0,
        f: 1.4,
        shutter: 1 / 1000,
        iso: 100,
      ),
      (
        id: 'demo-04',
        name: 'DSC04802.JPG',
        asset: 'asset://assets/samples/sample_04.png',
        res: '4000x6000',
        size: 16900000,
        date: '2026-12-08',
        lens: 'FE 35mm F1.4 GM',
        focal: 35.0,
        f: 2.0,
        shutter: 1 / 125,
        iso: 640,
      ),
      (
        id: 'demo-05',
        name: 'DSC04788.JPG',
        asset: 'asset://assets/samples/sample_05.png',
        res: '6000x4000',
        size: 19200000,
        date: '2026-12-06',
        lens: 'FE 24-70mm F2.8 GM II',
        focal: 28.0,
        f: 4.0,
        shutter: 1 / 320,
        iso: 160,
      ),
      (
        id: 'demo-06',
        name: 'DSC04775.JPG',
        asset: 'asset://assets/samples/sample_06.png',
        res: '4000x6000',
        size: 15400000,
        date: '2026-12-06',
        lens: 'FE 50mm F1.2 GM',
        focal: 50.0,
        f: 1.2,
        shutter: 1 / 800,
        iso: 100,
      ),
      (
        id: 'demo-07',
        name: 'DSC04760.JPG',
        asset: 'asset://assets/samples/sample_01.png',
        res: '4000x6000',
        size: 17800000,
        date: '2026-12-06',
        lens: 'FE 35mm F1.4 GM',
        focal: 35.0,
        f: 1.8,
        shutter: 1 / 400,
        iso: 125,
      ),
      (
        id: 'demo-08',
        name: 'DSC04741.JPG',
        asset: 'asset://assets/samples/sample_03.png',
        res: '4000x6000',
        size: 20100000,
        date: '2026-12-01',
        lens: 'FE 85mm F1.4 GM',
        focal: 85.0,
        f: 2.0,
        shutter: 1 / 640,
        iso: 100,
      ),
      (
        id: 'demo-09',
        name: 'DSC04729.JPG',
        asset: 'asset://assets/samples/sample_02.png',
        res: '6000x4000',
        size: 18750000,
        date: '2026-12-01',
        lens: 'FE 24-70mm F2.8 GM II',
        focal: 24.0,
        f: 5.6,
        shutter: 1 / 200,
        iso: 100,
      ),
      (
        id: 'demo-10',
        name: 'DSC04718.JPG',
        asset: 'asset://assets/samples/sample_04.png',
        res: '4000x6000',
        size: 16200000,
        date: '2026-12-01',
        lens: 'FE 35mm F1.4 GM',
        focal: 35.0,
        f: 1.4,
        shutter: 1 / 160,
        iso: 800,
      ),
    ];

    final byDate = <DateTime, List<AlbumPhoto>>{};
    for (final item in specs) {
      final dt = DateTime.parse(item.date);
      final obj = DlnaObject(
        kind: 'item',
        id: item.id,
        parentId: 'demo-${item.date}',
        title: item.name,
        objectClass: item.name.endsWith('.ARW')
            ? 'object.item.imageItem.photo.raw'
            : 'object.item.imageItem.photo',
        childCount: null,
        dateText: item.date,
        res: [
          DlnaRes(
            url: item.asset,
            protocolInfo: 'http-get:*:image/jpeg:DLNA.ORG_PN=JPEG_SM',
            size: 240000,
            resolution: item.res,
          ),
          DlnaRes(
            url: item.asset,
            protocolInfo: 'http-get:*:image/jpeg:DLNA.ORG_PN=JPEG_LRG',
            size: 1800000,
            resolution: item.res,
          ),
          DlnaRes(
            url: item.asset,
            protocolInfo: 'http-get:*:image/jpeg:ORG',
            size: item.size,
            resolution: item.res,
          ),
        ],
      );
      final photo = AlbumPhoto(
        object: obj,
        bucketId: 'demo-${item.date}',
        bucketTitle: item.date,
        bucketDate: dt,
      );
      byDate.putIfAbsent(dt, () => <AlbumPhoto>[]).add(photo);
      photoMeta.seedExif(
        '${item.id}|JPEG_SM',
        PhotoExif(
          takenAt: dt.add(const Duration(hours: 17, minutes: 32)),
          iso: item.iso,
          aperture: item.f,
          shutterSeconds: item.shutter,
          focalMillimeters: item.focal,
          lensModel: item.lens,
          cameraModel: 'ILCE-7M4',
        ),
      );
    }

    _device = const DeviceDescription(
      friendlyName: 'ILCE-7M4',
      udn: 'uuid:demo-ilce-7m4',
      manufacturer: 'Sony Corporation',
      modelName: 'ILCE-7M4',
      modelNumber: 'ILCE-7M4',
      serialNumber: '3849201',
      deviceType: 'urn:schemas-upnp-org:device:MediaServer:1',
      extra: {},
      services: [],
    );
    _connectedDdUrl = camera.ddUrl;
    _phase = ConnectionPhase.connected;
    _pairingPhase = PairingPhase.paired;
    _pairingMessage = null;
    _pairingError = null;
    _manualJoinMissed = false;
    debugSeedDateGroups(byDate);
    _notify({CameraChange.connection, CameraChange.album});
  }

  /// The join guide (iOS) is waiting for the user to come back from Settings.
  bool get awaitingManualJoin => _pairingPhase == PairingPhase.manual;

  /// The last look for the camera after a Settings trip found nothing.
  bool get manualJoinMissed => _manualJoinMissed;
  bool _manualJoinMissed = false;

  /// The active camera's saved Wi-Fi password, for the join guide's copy
  /// action. Null when none is saved.
  Future<String?> activeCameraPassword() async {
    final camera = activeCamera;
    if (camera == null) return null;
    final password = await _ensurePassword(camera.ssid);
    return password == null || password.isEmpty ? null : password;
  }

  /// Called when the app returns to the foreground while the join guide is
  /// showing: looks for the camera once, briefly, and connects when it
  /// answers. A miss returns to the guide and says so, instead of making the
  /// user find and press a confirm button.
  Future<void> checkManualJoin() async {
    if (_disposed || _pairingPhase != PairingPhase.manual || isConnecting) {
      return;
    }
    final camera = activeCamera;
    if (camera == null) return;
    final run = ++_pairingRun;
    _pairingPhase = PairingPhase.joiningWifi;
    _pairingMessage = '正在查找 ${camera.ssid}…';
    _notify({CameraChange.connection});
    final found = await _quickProbe();
    if (!_pairingRunActive(run)) return;
    if (!found) {
      _parkManual(camera, missed: true);
      return;
    }
    _pairingPhase = PairingPhase.manual;
    await connectCamera(force: true);
  }

  void _parkManual(PairedCamera camera, {required bool missed}) {
    _pairingPhase = PairingPhase.manual;
    _failedStep = null;
    _manualJoinMissed = missed;
    _pairingMessage = _manualMessage(camera, missed: missed);
    _pairingError = null;
    _notify({CameraChange.connection});
  }

  static String _manualMessage(PairedCamera camera, {required bool missed}) =>
      missed
      ? '还没有连上 ${camera.ssid}。确认在设置里选中了它，且相机仍显示 Wi-Fi 信息。'
      : 'iOS 不能在 App 里切换网络。按下面的步骤在「设置」里加入相机 Wi-Fi，回到这里会自动连接。';

  /// One short look for the camera at the saved address. Used where the
  /// network cannot be read (iOS): reaching the camera is the proof of being
  /// on its Wi-Fi. Kept brief so a miss does not hold the user up.
  ///
  /// Two tries: right after iOS joins the network the camera can take a
  /// moment to hand out an address.
  Future<bool> _quickProbe() async {
    final validation = validateDdUrl(_settings.ddUrl);
    if (validation != null) return false;
    final run = _pairingRun;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (!_pairingRunActive(run)) return false;
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (!_pairingRunActive(run)) return false;
      }
      final client = _clientFactory(Uri.parse(_settings.ddUrl.trim()));
      _connectingClient = client;
      try {
        await client.connect().timeout(const Duration(milliseconds: 2500));
        return _pairingRunActive(run);
      } catch (_) {
        // Not reachable yet; the second try or the caller decides.
      } finally {
        if (identical(_connectingClient, client)) _connectingClient = null;
        client.close();
      }
    }
    return false;
  }

  /// Compatibility alias for the previous single-camera API.
  Future<void> connectWithPairedCamera() => connectCamera();

  /// Forgets one camera. Only the active camera releases the app-private Wi-Fi
  /// network; other saved cameras leave the current connection alone.
  Future<void> forgetCamera(PairedCamera camera) async {
    if (_disposed) return;
    final active = _settings.activeCamera;
    final wasActive = active?.ssid == camera.ssid;
    _pairingRun++;
    if (wasActive) {
      if (isConnected) disconnect();
      try {
        await _pairingService.disconnectCameraWifi();
      } catch (_) {
        // Best effort.
      }
    }
    try {
      await _pairingService.deletePassword(camera.ssid);
    } catch (_) {
      // The record is gone even if the secure store is unavailable.
    }
    _passwords.remove(camera.ssid);

    final remaining = <PairedCamera>[
      for (final existing in _settings.cameras)
        if (existing.ssid != camera.ssid) existing,
    ];
    var activeSsid = _settings.activeCameraSsid;
    if (wasActive ||
        !remaining.any((existing) => existing.ssid == activeSsid)) {
      activeSsid = remaining.isEmpty ? null : remaining.first.ssid;
    }
    PairedCamera? nextActive;
    for (final existing in remaining) {
      if (existing.ssid == activeSsid) {
        nextActive = existing;
        break;
      }
    }
    final address = nextActive != null && nextActive.ddUrl.trim().isNotEmpty
        ? nextActive.ddUrl.trim()
        : AppConfig.initialDdUrl;

    _phase = wasActive ? ConnectionPhase.idle : _phase;
    if (wasActive) {
      _connectionError = null;
      _pairingPhase = PairingPhase.idle;
      _pairingMessage = null;
      _pairingError = null;
    }
    _updateSettings(
      _settings.copyWith(
        cameras: List<PairedCamera>.unmodifiable(remaining),
        activeCameraSsid: activeSsid,
        ddUrl: address,
      ),
    );
    _notify({CameraChange.connection, CameraChange.settings});
  }

  /// Forgets the currently selected camera.
  Future<void> forgetPairedCamera() async {
    final camera = activeCamera;
    if (camera == null) return;
    await forgetCamera(camera);
  }

  /// Opens the system Wi-Fi list. Used when the platform cannot join a network
  /// from inside the app (iOS, or a denied permission on Android).
  Future<void> openWifiSettings() => _pairingService.openWifiSettings();

  /// Opens the Settings app at its main screen (iOS join guide). False when
  /// the platform refused.
  Future<bool> openSettingsHome() => _pairingService.openSettingsHome();

  bool _pairingRunActive(int run) => !_disposed && run == _pairingRun;

  /// The camera's DHCP/HTTP service can take a moment to come up after the
  /// system joins its Wi-Fi, so a freshly joined network gets a few probes.
  Future<bool> _connectWithRetries(int run, {int attempts = 3}) async {
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (!_pairingRunActive(run)) return false;
      await connect();
      if (!_pairingRunActive(run)) return false;
      if (isConnected) return true;
      if (attempt < attempts - 1) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
    }
    return isConnected;
  }

  Future<bool> _isOnCameraWifi(String ssid) async {
    // Re-read the current SSID so a stale value cannot skip the join request.
    await refreshWifiName();
    // The SSID reader works on platforms where the Wi-Fi status channel is not
    // available (for example iOS with the Wi-Fi Info entitlement).
    if (_sameSsid(_wifiName ?? '', ssid)) return true;
    try {
      final status = await _pairingService.currentWifiStatus();
      if (!status.linkUp || status.ssid == null) return false;
      return _sameSsid(status.ssid!, ssid);
    } catch (_) {
      return false;
    }
  }

  bool _sameSsid(String a, String b) {
    final left = PairingParser.normalizeSsid(a);
    final right = PairingParser.normalizeSsid(b);
    return left.isNotEmpty && right.isNotEmpty && left == right;
  }

  void _failPairing(String message) {
    _failedStep = ConnectionStep.wifi;
    _pairingPhase = PairingPhase.error;
    _pairingMessage = null;
    _pairingError = message;
    _notify({CameraChange.connection});
  }

  String _joinErrorMessage(WifiJoinResult result) {
    final code = result.errorCode?.toUpperCase();
    final fallback = result.message?.trim();
    return switch (code) {
      'WIFI_DISABLED' => '请先在系统设置中打开 Wi-Fi，再重新配对。',
      'NETWORK_STATE_PERMISSION_DENIED' => '当前安装包缺少网络连接权限，请安装最新版本后重试。',
      'LOCATION_DISABLED' => '请先打开系统定位服务，再连接相机 Wi-Fi。',
      'LOCATION_PERMISSION_DENIED' => '请把本应用的位置权限设为“精确位置”，再连接相机 Wi-Fi。',
      'NEARBY_PERMISSION_DENIED' => '请在系统设置中允许本应用使用“附近的设备”，再连接相机 Wi-Fi。',
      'PERMISSION_DENIED' => '系统拒绝了 Wi-Fi 连接请求，请检查附近设备、精确位置和定位服务是否已开启。',
      'SSID_NOT_FOUND' => '没有找到相机 Wi-Fi。请确认相机已打开「发送到智能手机」。',
      'USER_CANCELLED' => '未能加入相机 Wi-Fi（可能已取消或没找到相机），请重试。',
      'AUTH_FAILED' => 'Wi-Fi 密码可能不正确，请核对相机屏幕上的密码。',
      'TIMEOUT' => '连接相机 Wi-Fi 超时，请靠近相机后重试。',
      'VPN_ACTIVE' => '请先关闭 VPN 或代理，再连接相机 Wi-Fi。',
      'UNSUPPORTED' => fallback ?? '当前平台不支持自动连接相机 Wi-Fi。',
      'INVALID_PASSWORD' => '相机 Wi-Fi 密码格式不正确，请重新核对。',
      _ => fallback?.isNotEmpty == true ? fallback! : '连接相机 Wi-Fi 失败，请重试。',
    };
  }

  /// After a successful connection, refresh the active camera's model name and
  /// address from the DD.
  ///
  /// The current Wi-Fi SSID is deliberately not used to create a camera: only
  /// devices the user explicitly added are remembered, so being on a network
  /// never silently turns it into a "camera Wi-Fi".
  void _rememberConnection(DeviceDescription description) {
    final active = _settings.activeCamera;
    if (active == null) return;
    final name = description.friendlyName.trim().isNotEmpty
        ? description.friendlyName.trim()
        : description.modelLabel.trim();
    final ddUrl = _settings.ddUrl.trim();
    final nextModel = name.isEmpty ? active.modelName : name;
    final nextAddress = ddUrl.isEmpty ? active.ddUrl : ddUrl;
    if (nextModel == active.modelName && nextAddress == active.ddUrl) return;

    final updated = active.copyWith(modelName: nextModel, ddUrl: nextAddress);
    _updateSettings(
      _settings.copyWith(
        cameras: _replaceCameraInList(_settings.cameras, updated),
        ddUrl: nextAddress,
      ),
    );
    _notify({CameraChange.connection, CameraChange.settings});
  }

  String describeConnectionError(Object error) {
    final raw = error.toString();
    if (error is TimeoutException) {
      return '连接超时。请确认手机已连接相机 Wi-Fi，并关闭 VPN 后重试。';
    }
    if (raw.contains('DD HTTP')) {
      return '相机返回异常（$raw），请重试。';
    }
    if (raw.contains('ContentDirectory')) {
      return '这台设备没有提供 DLNA 相册服务。';
    }
    if (raw.contains('SocketException') ||
        raw.contains('ClientException') ||
        raw.contains('Failed host lookup') ||
        raw.contains('Connection refused') ||
        raw.contains('Failed to fetch')) {
      return '无法连接到相机。请先在系统设置中连接相机的 DIRECT-xxxx Wi-Fi，再重试。';
    }
    if (raw.contains('XmlParser') || raw.contains('FormatException')) {
      return '相机返回的数据无法解析，请稍后重试。';
    }
    return raw.replaceFirst(RegExp(r'^(Exception|DlnaException):\s*'), '');
  }

  String describeAlbumError(Object error) {
    final raw = error.toString();
    if (error is TimeoutException || raw.contains('超时')) {
      return '读取相册超时，请保持相机 Wi-Fi 连接后重试。';
    }
    if (raw.contains('SocketException') ||
        raw.contains('ClientException') ||
        raw.contains('Failed to fetch')) {
      return '与相机的连接中断了，请重新连接后重试。';
    }
    return '相册读取失败，请重试。';
  }

  String describeImportError(Object error) {
    if (error is UnsupportedError) {
      return error.message?.toString() ?? '当前平台暂不支持保存照片';
    }
    if (error is FormatException) {
      return '照片地址无效，无法下载。';
    }
    if (error is TimeoutException) {
      return '导入超时，请保持相机 Wi-Fi 连接后重试。';
    }
    final raw = error.toString();
    if (raw.contains('HTTP 404') || raw.contains('HTTP 500')) {
      return '相机暂时无法提供这张照片，请稍后重试。';
    }
    if (raw.contains('SocketException') || raw.contains('Failed to fetch')) {
      return '导入中断，请确认相机 Wi-Fi 仍然连接。';
    }
    return raw.replaceFirst(RegExp(r'^(Exception|DlnaException):\s*'), '');
  }

  /// Publishes state changes to the domains in [changes], or to every domain
  /// when it is omitted.
  ///
  /// Pages listen to a merged view of the domains they paint, so download
  /// progress no longer rebuilds the album grid. Several signals in one frame
  /// still produce a single build, because listeners only mark their element
  /// dirty; there is no need to defer them.
  void _notify([Set<CameraChange>? changes]) {
    if (_disposed) return;
    if (changes == null || changes.contains(CameraChange.connection)) {
      _connectionChanges.signal();
    }
    if (changes == null || changes.contains(CameraChange.album)) {
      _albumChanges.signal();
    }
    if (changes == null || changes.contains(CameraChange.selection)) {
      _selectionChanges.signal();
    }
    if (changes == null || changes.contains(CameraChange.downloads)) {
      _downloadChanges.signal();
      _syncForegroundTransfer();
    }
    if (changes == null || changes.contains(CameraChange.settings)) {
      _settingsChanges.signal();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_foregroundRunning) {
      _foregroundRunning = false;
      unawaited(_foregroundTransfer.stop());
    }
    _albumToken++;
    _slowAlbumTimer?.cancel();
    _slowAlbumTimer = null;
    _watchdogFailures = 0;
    _downloadGeneration++;
    _wakeDownloadQueue();
    for (final task in _downloadTasks) {
      task.complete();
    }
    _connectingClient?.close();
    _connectingClient = null;
    _client?.close();
    _client = null;
    _downloadNotifier.cancel();
    unawaited(_downloader.dispose());
    photoMeta.dispose();
    super.dispose();
  }
}

class _AlbumBucket {
  const _AlbumBucket({
    required this.id,
    required this.title,
    required this.date,
    this.directItems = const [],
  });

  final String id;
  final String title;
  final DateTime? date;
  final List<DlnaObject> directItems;
}
