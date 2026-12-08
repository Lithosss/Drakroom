import 'thumb_cache_base.dart';
import 'thumb_cache_stub.dart'
    if (dart.library.io) 'thumb_cache_io.dart'
    as platform;

export 'thumb_cache_base.dart';

ThumbCache? _shared;

/// Process-wide thumbnail cache. Lazily opens its directory on first use.
ThumbCache get thumbCache => _shared ??= platform.createThumbCache();
