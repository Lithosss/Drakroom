import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'app/app_surface.dart';
import 'app/app_theme.dart';
import 'app/home_shell.dart';
import 'core/app_config.dart';
import 'core/diagnostics/ptp_diagnostics.dart';
import 'state/camera_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Route the Nikon transport trace into the file the Settings page can copy.
  ptpDiagnostics.install();
  _registerBundledFontLicense();
  // The progressive header/caption blur uses the package's shaders.
  // Pre-warm them before the first frame; switches are borderless native fills.
  await LiquidGlassWidgets.initialize();
  runApp(const IemApp());
}

/// The bundled fonts ship under the OFL, which asks for the licence text to
/// travel with it. A licence page reads this through [LicenseRegistry].
void _registerBundledFontLicense() {
  LicenseRegistry.addLicense(() async* {
    final license = await rootBundle.loadString('assets/fonts/Prata-OFL.txt');
    yield LicenseEntryWithLineBreaks(['Prata'], license);
    final songLicense = await rootBundle.loadString(
      'assets/fonts/NotoSerifSC-OFL.txt',
    );
    yield LicenseEntryWithLineBreaks(['Relay Song'], songLicense);
  });
}

class IemApp extends StatefulWidget {
  const IemApp({super.key, this.controller});

  /// Injectable for tests and previews; the app owns the controller otherwise.
  final CameraController? controller;

  @override
  State<IemApp> createState() => _IemAppState();
}

class _IemAppState extends State<IemApp> {
  late final CameraController _controller =
      widget.controller ?? CameraController();
  late final bool _ownsController = widget.controller == null;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.init());
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LiquidGlassWidgets.wrap(
      // The package blur follows the app theme rather than OS brightness.
      brightnessResolver: Theme.maybeBrightnessOf,
      child: MaterialApp(
        title: AppConfig.appName,
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(),
        highContrastTheme: buildAppTheme(highContrast: true),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 1,
          maxScaleFactor: 1.3,
          child: child!,
        ),
        home: AppSurface(child: HomeShell(controller: _controller)),
      ),
    );
  }
}
