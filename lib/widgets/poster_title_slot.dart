import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Where the shell's header title sits while it floats on the poster.
///
/// The header lays the title out; the poster paints it, filled with the
/// photograph's own blurred colours (the same frosted fill as the poster
/// date). The header keeps its copy invisible, for layout and semantics.
@immutable
class PosterTitleSlot {
  const PosterTitleSlot({
    required this.text,
    required this.style,
    required this.rect,
  });

  final String text;
  final TextStyle style;

  /// Global rect of the header's title text.
  final Rect rect;

  @override
  bool operator ==(Object other) =>
      other is PosterTitleSlot &&
      other.text == text &&
      other.style == style &&
      other.rect == rect;

  @override
  int get hashCode => Object.hash(text, style, rect);
}

/// The current slot, or null when the header isn't over the poster.
final ValueNotifier<PosterTitleSlot?> posterTitleSlot = ValueNotifier(null);

/// Wraps the header title while it is over the poster: reports where the
/// title is laid out and hides the header's own glyphs.
class PosterTitleProbe extends StatefulWidget {
  const PosterTitleProbe({
    super.key,
    required this.text,
    required this.style,
    required this.child,
  });

  final String text;

  /// Final glyph style (size already scaled), without colour.
  final TextStyle style;
  final Widget child;

  @override
  State<PosterTitleProbe> createState() => _PosterTitleProbeState();
}

class _PosterTitleProbeState extends State<PosterTitleProbe> {
  @override
  void dispose() {
    // Defer: clearing during the tree's teardown would notify mid-build.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (posterTitleSlot.value?.text == widget.text) {
        posterTitleSlot.value = null;
      }
    });
    super.dispose();
  }

  void _report() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    // Every ancestor must be laid out before its transform can be read.
    for (RenderObject? node = box.parent; node != null; node = node.parent) {
      if (node is RenderBox && !node.hasSize) return;
    }
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final next = PosterTitleSlot(
      text: widget.text,
      style: widget.style,
      rect: rect,
    );
    if (posterTitleSlot.value != next) posterTitleSlot.value = next;
  }

  @override
  Widget build(BuildContext context) {
    SchedulerBinding.instance.addPostFrameCallback((_) => _report());
    return Opacity(
      opacity: 0,
      alwaysIncludeSemantics: true,
      child: widget.child,
    );
  }
}
