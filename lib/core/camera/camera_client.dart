import '../dlna/dd.dart';
import '../dlna/models.dart';

/// Transport-neutral camera session used by the controller and album.
///
/// Sony cameras implement this with [DlnaClient]; Nikon cameras use PTP/IP.
/// Both expose the same DLNA-shaped media listing so the existing album and
/// download queue can stay transport-agnostic.
abstract interface class CameraClient {
  Future<DeviceDescription> connect();

  Future<void> ping();

  Future<List<DlnaObject>> browseAll(String objectId, {int limit = 500});

  void close();
}
