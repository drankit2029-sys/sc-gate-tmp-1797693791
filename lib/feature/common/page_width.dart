/// A readable width cap for pushed routes on wide windows.
///
/// The shell caps tab content at 840 px ("not a stretched phone"), but every
/// pushed route spanned the whole window: at 1280 px body text ran ~1248 px
/// (r96 panel). Phone widths are unaffected - the cap only kicks in past it.
library;

import 'package:material_ui/material_ui.dart';

/// Centers [child] at [maxWidth] while keeping the incoming height tight, so
/// a body with [Expanded] children still lays out.
class PageWidth extends StatelessWidget {
  const PageWidth({super.key, required this.child, this.maxWidth = 840});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth <= maxWidth) return child;
        return Center(
          child: SizedBox(
            width: maxWidth,
            // Re-tighten the height that Center loosened.
            height: constraints.maxHeight.isFinite
                ? constraints.maxHeight
                : null,
            child: child,
          ),
        );
      },
    );
  }
}
