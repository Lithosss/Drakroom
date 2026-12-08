import 'ptp_diagnostics_base.dart';
import 'ptp_diagnostics_stub.dart'
    if (dart.library.io) 'ptp_diagnostics_io.dart'
    as platform;

export 'ptp_diagnostics_base.dart';

PtpDiagnostics? _instance;

/// Process-wide diagnostics sink. The first access decides web vs file.
PtpDiagnostics get ptpDiagnostics =>
    _instance ??= platform.createPtpDiagnostics();
