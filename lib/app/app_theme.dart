import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

/// Darkroom design tokens.
///
/// One warm, dark surface family for every screen. The photograph is the only
/// saturated colour on screen; the chrome uses warm white ink at four
/// opacities, a "paper" fill for the single primary action, and three muted
/// status hues that only ever appear on dots, rings, icons and short words.
abstract final class AppColors {
  // ── Surfaces: elevation by lightness, not by shadow ──────────────────────
  static const canvas = Color(0xFF151311);
  static const raised = Color(0xFF1F1C19);
  static const raised2 = Color(0xFF2A2622);
  static const raised3 = Color(0xFF35302B);

  /// Hairlines inside groups (ink at 8 %).
  static const line = Color(0x14F3EEE8);

  /// Progress tracks, input outlines, the sheet grab handle (ink at 14 %).
  static const line2 = Color(0x24F3EEE8);

  /// D3: 40% scrim behind the independently tinted modal surface.
  static const scrimInk = Color(0xFF080706);
  static const scrim = Color(0x66080706);

  /// D3 surface over the defocused page (`raised` at 72%). Never raised for
  /// legibility: text on it is ink2 or brighter.
  static const modalFill = Color(0xB71F1C19);

  /// D3 surface when the page behind can't be defocused (94%).
  static const modalFillSolid = Color(0xF01F1C19);
  static const inputError = Color(0xFF44302B);

  /// D1/D2 tint over the material filter: 60%, so the photograph's
  /// colour comes through. [materialFilter] darkens what it lets through.
  static const glass = Color(0x99181513);

  /// Light glass for controls floating on a photograph (the poster): a warm
  /// white wash over the blurred photo, so the controls recede into it
  /// instead of sitting on it as dark discs.
  static const glassLight = Color(0x2EF3EEE8);

  /// Light glass without a backdrop filter: a dim tint, never a white disc.
  static const glassLightSolid = Color(0x8C181513);

  /// Glass without a backdrop filter (low-power builds): 88%.
  static const glassSolid = Color(0xE0181513);
  static const blurSigma = 24.0;

  /// Saturation 1.6, then brightness ×0.5 (§3.4). Blurring averages colours
  /// towards grey; the saturation restores them, and the darkening keeps
  /// ink2 readable when a white photo passes underneath.
  static final List<double> materialMatrix = _saturate(1.6, 0.5);

  /// Light glass keeps more of the photo's brightness.
  static final List<double> materialMatrixLight = _saturate(1.4, 0.85);

  static List<double> _saturate(double s, double brightness) {
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    List<double> row(double r, double g, double b) => [
      r * brightness,
      g * brightness,
      b * brightness,
      0,
      0,
    ];
    return [
      ...row(lr * (1 - s) + s, lg * (1 - s), lb * (1 - s)),
      ...row(lr * (1 - s), lg * (1 - s) + s, lb * (1 - s)),
      ...row(lr * (1 - s), lg * (1 - s), lb * (1 - s) + s),
      0,
      0,
      0,
      1,
      0,
    ];
  }

  /// The viewer's backdrop: a shade below the canvas so photos sit forward.
  static const viewer = Color(0xFF0A0908);

  // ── Ink: warm white at fixed opacities ──────────────────────────────────
  static const ink = Color(0xFFF3EEE8);
  static const ink2 = Color(0xBDF3EEE8); // 74 % — body
  static const ink3 = Color(0x8FF3EEE8); // 56 % — minimum for any text
  static const ink4 = Color(0x57F3EEE8); // 34 % — disabled / decorative only

  // ── Paper: the primary action ───────────────────────────────────────────
  static const paper = Color(0xFFF3EEE8);
  static const onPaper = Color(0xFF151311);
  static const paperPressed = Color(0xFFD9D3CC);

  // ── Status ──────────────────────────────────────────────────────────────
  static const live = Color(0xFF7FD1A0);
  static const warn = Color(0xFFF2B95C);
  static const danger = Color(0xFFFF7B6E);

  // Tinted fills behind status marks (status hue at ~12-14 %).
  static const liveSoft = Color(0x247FD1A0);
  static const dangerSoft = Color(0x1FFF7B6E);

  /// Fill of a control resting on canvas (ink at 8 %).
  static const fill = Color(0x14F3EEE8);

  /// Behind the centred phone frame on wide screens.
  static const pageBackdrop = Color(0xFF0B0A09);
}

/// Corner radii (§3.4). Radius scales with the element; nothing else is
/// allowed.
abstract final class AppRadius {
  static const double xs = 4;
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double xl = 28;

  /// Large (52 dp) buttons.
  static const double button = 16;
}

abstract final class AppSizes {
  /// Height of the tab header's title row, under the status bar. Title (28)
  /// + 4 + subtitle (13) fit with room for the 1.3 text-scale ceiling.
  static const headerHeight = 64.0;

  /// Breathing room between the status bar and the header's title row. Every
  /// overlaid header (tabs and transfers) adds it below `MediaQuery.paddingOf`.
  static const headerTopGap = 8.0;

  /// Size of the round actions in the tab header.
  static const headerActionSize = 44.0;

  /// The transfers route uses the same title row as the tabs.
  static const downloadHeaderHeight = headerHeight;
  static const downloadBatchBarHeight = 104.0;

  /// Gap between the header and the first content row on the connect tab.
  static const contentTopGap = 12.0;

  /// The album's first row keeps more air under the title than the other
  /// tabs: the date heading is a chapter, not a caption on the header.
  static const albumContentTopGap = 20.0;

  /// Settings' first section head carries its own 4 dp, so the list itself
  /// starts a little closer.
  static const settingsContentTopGap = 8.0;

  /// Shared horizontal gutter: header text, content, tab bar and toasts.
  static const pageHorizontalPadding = 20.0;

  static const pagePadding = EdgeInsets.fromLTRB(
    pageHorizontalPadding,
    20,
    pageHorizontalPadding,
    18,
  );

  /// Height taken by the overlaid app header, including the status bar.
  static double contentTopInset(BuildContext context) =>
      MediaQuery.paddingOf(context).top + headerTopGap + headerHeight;

  /// The floating tab bar capsule (56 dp when labels are hidden).
  static const floatingNavHeight = 64.0;
  static const floatingNavHeightIconOnly = 56.0;
  static const floatingNavSideMargin = pageHorizontalPadding;
  static const floatingNavTopGap = 8.0;
  static const floatingNavBottomGap = 10.0;

  /// Space the floating tab bar occupies over the page. Pages add this
  /// themselves because the bar is an overlay, not a scaffold slot.
  static double bottomNavInset(BuildContext context) =>
      MediaQuery.paddingOf(context).bottom +
      floatingNavTopGap +
      floatingNavHeight +
      floatingNavBottomGap +
      4;

  /// Shared height of the import and download pills.
  static const transferPillHeight = 44.0;
}

/// Respect Reduce Motion, with an explicit switch for constrained devices.
abstract final class DepthEffects {
  static const lowPower = bool.fromEnvironment('RELAY_LOW_POWER_UI');

  /// Animated defocus (route and modal transitions). Off under Reduce Motion.
  static bool blur(BuildContext context) =>
      !lowPower && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);

  /// Static frosted material. It isn't motion, so Reduce Motion keeps it;
  /// only low-power builds drop it.
  static bool frost(BuildContext context) => !lowPower;
}

const kPosterSerifFamily = 'Didot';

/// Latin comes from Prata; CJK from the bundled Relay Song SemiBold first, so
/// iOS and Android get the same weight. System Song faces only fill glyphs
/// the subset lacks.
const kPosterSerifFallback = [
  'PosterSerif',
  'Relay Song',
  'Songti SC',
  'Noto Serif CJK SC',
  'Noto Serif SC',
  'serif',
];

/// Type roles (§3.2). No other sizes are used.
abstract final class AppText {
  static const _tabular = [FontFeature.tabularFigures()];

  static const title = TextStyle(
    fontSize: 26,
    fontWeight: FontWeight.w700,
    height: 1.15,
    letterSpacing: -0.4,
    color: AppColors.ink,
  );
  static const serifTitle = TextStyle(
    fontFamily: kPosterSerifFamily,
    fontFamilyFallback: kPosterSerifFallback,
    fontSize: 28,
    fontWeight: FontWeight.w400,
    height: 1.15,
    color: AppColors.ink,
  );

  /// Every title below the page title is sans.
  static const sheetTitle = TextStyle(
    fontSize: 20,
    fontWeight: FontWeight.w600,
    height: 1.3,
    color: AppColors.ink,
  );
  static const heading = TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w600,
    height: 1.35,
    color: AppColors.ink,
  );
  static const body = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w400,
    height: 1.45,
    color: AppColors.ink2,
  );
  static const rowTitle = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w500,
    height: 1.35,
    color: AppColors.ink,
  );
  static const secondary = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: AppColors.ink3,
  );

  /// [secondary] on a translucent surface (glass, header band, modal card),
  /// where ink2 is the minimum.
  static const secondaryOnGlass = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 1.5,
    color: AppColors.ink2,
  );
  static const meta = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 1.35,
    color: AppColors.ink3,
    fontFeatures: _tabular,
  );
  static const tabLabel = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.1,
    letterSpacing: 0.2,
  );
  static const button = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );
  static const buttonMedium = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );
  static const buttonSmall = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );
  static const tabular = _tabular;
}

/// The only system-bar style the app uses: light glyphs on the canvas.
const SystemUiOverlayStyle kAppSystemUiStyle = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarColor: AppColors.canvas,
  systemNavigationBarIconBrightness: Brightness.light,
);

ThemeData buildAppTheme({bool highContrast = false}) {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: const ColorScheme.dark(
      primary: AppColors.paper,
      onPrimary: AppColors.onPaper,
      secondary: AppColors.ink2,
      onSecondary: AppColors.onPaper,
      surface: AppColors.raised,
      onSurface: AppColors.ink,
      surfaceContainerHighest: AppColors.raised2,
      error: AppColors.danger,
      onError: AppColors.onPaper,
      outline: AppColors.line2,
    ),
    scaffoldBackgroundColor: AppColors.canvas,
    canvasColor: AppColors.canvas,
    splashFactory: NoSplash.splashFactory,
  );

  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: highContrast
        ? const BorderSide(color: AppColors.line2)
        : BorderSide.none,
  );

  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: AppColors.ink,
      displayColor: AppColors.ink,
    ),
    dividerColor: AppColors.line,
    splashColor: Colors.transparent,
    highlightColor: Colors.transparent,
    hoverColor: Colors.transparent,
    iconTheme: const IconThemeData(color: AppColors.ink, size: 20),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: AppColors.paper,
      selectionColor: Color(0x52F3EEE8),
      selectionHandleColor: AppColors.paper,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.paper,
      linearTrackColor: AppColors.line2,
      circularTrackColor: Colors.transparent,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.raised,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: AppColors.raised,
      modalBarrierColor: AppColors.scrim,
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: AppColors.raised2,
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: const PopupMenuThemeData(
      color: AppColors.raised3,
      surfaceTintColor: Colors.transparent,
      textStyle: TextStyle(fontSize: 15, color: AppColors.ink),
    ),
    tooltipTheme: const TooltipThemeData(
      decoration: BoxDecoration(
        color: AppColors.raised3,
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
      textStyle: TextStyle(fontSize: 12, color: AppColors.ink),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.ink,
        splashFactory: NoSplash.splashFactory,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: WidgetStateColor.resolveWith((states) {
        if (states.contains(WidgetState.error)) return AppColors.inputError;
        if (states.contains(WidgetState.focused)) return AppColors.raised3;
        return AppColors.raised2;
      }),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      hintStyle: AppText.body.copyWith(color: AppColors.ink3),
      errorStyle: const TextStyle(fontSize: 12, color: AppColors.danger),
      border: inputBorder,
      enabledBorder: inputBorder,
      disabledBorder: inputBorder,
      focusedBorder: inputBorder,
      errorBorder: inputBorder,
      focusedErrorBorder: inputBorder,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppColors.raised3,
      contentTextStyle: const TextStyle(
        fontSize: 14,
        color: AppColors.ink,
        height: 1.4,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      insetPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
    ),
  );
}
