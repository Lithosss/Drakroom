import 'package:flutter/widgets.dart';

/// The app's single stroke icon set.
///
/// Every glyph is drawn on a 24-unit grid with a 1.8 stroke and round caps
/// and joins, matching the custom tab glyphs in `app_icons.dart`. The set
/// covers the navigation and controls, plus a few states beyond them
/// (Wi-Fi off, broken image, search, clock, visibility, chevrons, cancel).
///
/// Sizes: 24 tab bar, 20 header actions, 19 row icons and buttons,
/// 16 inline.
enum AppGlyph {
  camera([
    _P(
      'M4 8.6A2.6 2.6 0 0 1 6.6 6h1.5l1.5-2.1h4.8L15.9 6h1.5A2.6 2.6 0 0 1 '
      '20 8.6v8a2.6 2.6 0 0 1-2.6 2.6H6.6A2.6 2.6 0 0 1 4 16.6z',
    ),
    _C(12, 12.4, 3.6),
  ]),
  album([
    _R(3.5, 4.8, 17, 14.4, 2.6),
    _P('M3.8 15.6l4.6-4.4 4 3.9 2.9-2.7 4.9 4.6'),
    _C(15.6, 9.4, 1.4),
  ]),
  imageOff([
    _R(3.5, 4.8, 17, 14.4, 2.6),
    _P('M3.8 15.6l4.6-4.4 4 3.9 2.9-2.7 4.9 4.6'),
    _P('M4.5 4.5l15 15'),
  ]),
  settings([
    _P('M4 7.5h8.5M17.5 7.5H20M4 16.5h2.5M11.5 16.5H20'),
    _C(15, 7.5, 2.4),
    _C(9, 16.5, 2.4),
  ]),
  plus([_P('M12 5v14M5 12h14')]),
  minus([_P('M5 12h14')]),
  more([
    _C(6, 12, 1.3, fill: true),
    _C(12, 12, 1.3, fill: true),
    _C(18, 12, 1.3, fill: true),
  ]),
  calendar([_R(4, 5.5, 16, 14.5, 2.6), _P('M4 10.2h16M8.5 3.5v4M15.5 3.5v4')]),
  select([_C(12, 12, 8.5), _P('M8.4 12.2l2.5 2.5 4.8-5')]),
  close([_P('M6.5 6.5l11 11M17.5 6.5l-11 11')]),

  /// Download: arrow into a tray.
  download([_P('M12 4.5v11.5M6.8 11l5.2 5.2 5.2-5.2M5.5 20h13')]),

  downloadQueue([_P('M4 5h16M4 10h16M4 15h5M15 14v6M12 17l3 3 3-3')]),

  /// A plain downward arrow (the import pill, the poster).
  arrow([_P('M12 5v14M6 13l6 6 6-6')]),
  chevron([_P('M9.5 6l6 6-6 6')]),
  chevronUp([_P('M6 14.5l6-6 6 6')]),
  chevronDown([_P('M6 9.5l6 6 6-6')]),
  back([_P('M14.5 5.5L8 12l6.5 6.5')]),
  check([_P('M5 12.5l4.5 4.5L19 7.5')]),
  wifi([
    _P(
      'M3 9.2a13.5 13.5 0 0 1 18 0M6 12.6a9 9 0 0 1 12 0M9 16a4.6 4.6 0 0 1 6 0',
    ),
    _C(12, 19, 1, fill: true),
  ]),
  wifiOff([
    _P(
      'M3 9.2a13.5 13.5 0 0 1 18 0M6 12.6a9 9 0 0 1 12 0M9 16a4.6 4.6 0 0 1 6 0',
    ),
    _C(12, 19, 1, fill: true),
    _P('M4.5 4.5l15 15'),
  ]),
  nfc([
    _P(
      'M6.5 6.5a8 8 0 0 0 0 11M9.5 9a4.5 4.5 0 0 0 0 6M17.5 6.5a8 8 0 0 1 0 '
      '11M14.5 9a4.5 4.5 0 0 1 0 6',
    ),
  ]),
  pause([_P('M9 6.5v11M15 6.5v11')]),
  play([_P('M8.5 6v12l9.5-6z')]),
  stop([_R(6.5, 6.5, 11, 11, 2)]),
  retry([_P('M5 12a7 7 0 1 0 2.1-5M5 4.5V9h4.5')]),
  swap([_P('M5 8.5h13l-3.5-3.5M19 15.5H6l3.5 3.5')]),
  unlink([
    _P(
      'M10 7.5l1.2-1.2a4 4 0 0 1 5.6 5.6L15.5 13M14 16.5l-1.2 1.2a4 4 0 0 '
      '1-5.6-5.6L8.5 11M4.5 4.5l15 15',
    ),
  ]),
  pair([_P('M4 12h3.5L10 6l4 12 2.5-6H20')]),
  trash([_P('M5 7h14M10 7V4.8h4V7M7 7l.9 12.2h8.2L17 7')]),
  copy([
    _R(8.5, 8.5, 11, 11, 2.5),
    _P('M15.5 8.5V6.5a2 2 0 0 0-2-2h-7a2 2 0 0 0-2 2v7a2 2 0 0 0 2 2h2'),
  ]),
  alert([_C(12, 12, 8.6), _P('M12 7.6v5.2M12 16.3v.01')]),
  info([_C(12, 12, 8.6), _P('M12 11v5.2M12 7.7v.01')]),

  /// Success: a ring with a check.
  okCircle([_C(12, 12, 8.6), _P('M8.2 12.3l2.6 2.6 5-5.2')]),

  /// Cancelled: a ring with a cross.
  cancelCircle([_C(12, 12, 8.6), _P('M9.2 9.2l5.6 5.6M14.8 9.2l-5.6 5.6')]),
  search([_C(10.8, 10.8, 6.3), _P('M15.6 15.6L20 20')]),
  clock([_C(12, 12, 8.6), _P('M12 7.6V12l3 2')]),
  eye([
    _P('M2.8 12a10.4 10.4 0 0 1 18.4 0a10.4 10.4 0 0 1-18.4 0z'),
    _C(12, 12, 2.8),
  ]),
  eyeOff([
    _P('M2.8 12a10.4 10.4 0 0 1 18.4 0a10.4 10.4 0 0 1-18.4 0z'),
    _C(12, 12, 2.8),
    _P('M4.5 4.5l15 15'),
  ]);

  const AppGlyph(this._parts);

  final List<_Part> _parts;
}

/// Paints an [AppGlyph]. Size and colour default to the ambient [IconTheme],
/// so it drops in wherever an [Icon] was used, including inside buttons that
/// merge an icon theme for their state.
class GlyphIcon extends StatelessWidget {
  const GlyphIcon(
    this.glyph, {
    super.key,
    this.size,
    this.color,
    this.strokeWidth = 1.8,
    this.semanticLabel,
  });

  final AppGlyph glyph;
  final double? size;
  final Color? color;

  /// Stroke on the 24-unit grid; scales with [size].
  final double strokeWidth;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final side = size ?? theme.size ?? 24;
    final ink = color ?? theme.color ?? const Color(0xFFF3EEE8);
    final opacity = theme.opacity ?? 1;
    // Like [Icon]: keep the glyph at its own size and centre it when a parent
    // forces a larger box (discs, buttons, rows), instead of scaling with it.
    final paint = SizedBox.square(
      dimension: side,
      child: Center(
        child: SizedBox.square(
          dimension: side,
          child: CustomPaint(
            painter: _GlyphPainter(
              glyph,
              opacity < 1 ? ink.withValues(alpha: ink.a * opacity) : ink,
              strokeWidth,
            ),
          ),
        ),
      ),
    );
    if (semanticLabel == null) return ExcludeSemantics(child: paint);
    return Semantics(label: semanticLabel, child: paint);
  }
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.glyph, this.color, this.strokeWidth);

  final AppGlyph glyph;
  final Color color;
  final double strokeWidth;

  static final Map<AppGlyph, List<(Path, bool)>> _cache = {};

  @override
  void paint(Canvas canvas, Size size) {
    final parts = _cache.putIfAbsent(
      glyph,
      () => [for (final part in glyph._parts) (part.path(), part.fill)],
    );
    final scale = size.shortestSide / 24;
    canvas.save();
    canvas.scale(scale);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    for (final (path, filled) in parts) {
      canvas.drawPath(path, filled ? fill : stroke);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph ||
      old.color != color ||
      old.strokeWidth != strokeWidth;
}

sealed class _Part {
  const _Part();

  bool get fill => false;
  Path path();
}

/// An SVG path in the app's own dialect: M L H V A Z, absolute and
/// relative.
class _P extends _Part {
  const _P(this.d);

  final String d;

  @override
  Path path() => parseSvgPath(d);
}

class _C extends _Part {
  const _C(this.cx, this.cy, this.r, {this.fill = false});

  final double cx;
  final double cy;
  final double r;
  @override
  final bool fill;

  @override
  Path path() =>
      Path()..addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r));
}

class _R extends _Part {
  const _R(this.x, this.y, this.w, this.h, this.r);

  final double x;
  final double y;
  final double w;
  final double h;
  final double r;

  @override
  Path path() => Path()
    ..addRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
    );
}

/// Parses the subset of SVG path data the icon set uses: moveto, lineto,
/// horizontal/vertical lineto, elliptical arc and closepath, in absolute and
/// relative form, with implicit command repetition.
@visibleForTesting
Path parseSvgPath(String d) {
  final tokens = RegExp(
    r'-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?|[A-Za-z]',
  ).allMatches(d).map((m) => m.group(0)!).toList();
  final path = Path();
  var i = 0;
  var command = '';
  var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0;

  bool isCommand(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
  double next() => double.parse(tokens[i++]);

  while (i < tokens.length) {
    if (isCommand(tokens[i])) {
      command = tokens[i++];
    } else if (command == 'M') {
      command = 'L';
    } else if (command == 'm') {
      command = 'l';
    }
    final relative = command == command.toLowerCase();
    switch (command.toUpperCase()) {
      case 'M':
        final nx = next(), ny = next();
        x = relative ? x + nx : nx;
        y = relative ? y + ny : ny;
        startX = x;
        startY = y;
        path.moveTo(x, y);
      case 'L':
        final nx = next(), ny = next();
        x = relative ? x + nx : nx;
        y = relative ? y + ny : ny;
        path.lineTo(x, y);
      case 'H':
        final nx = next();
        x = relative ? x + nx : nx;
        path.lineTo(x, y);
      case 'V':
        final ny = next();
        y = relative ? y + ny : ny;
        path.lineTo(x, y);
      case 'A':
        final rx = next(), ry = next(), rotation = next();
        final large = next() != 0, sweep = next() != 0;
        final nx = next(), ny = next();
        x = relative ? x + nx : nx;
        y = relative ? y + ny : ny;
        path.arcToPoint(
          Offset(x, y),
          radius: Radius.elliptical(rx, ry),
          rotation: rotation, // degrees, as in SVG
          largeArc: large,
          clockwise: sweep,
        );
      case 'Z':
        path.close();
        x = startX;
        y = startY;
      default:
        throw FormatException('Unsupported path command $command in "$d"');
    }
  }
  return path;
}
