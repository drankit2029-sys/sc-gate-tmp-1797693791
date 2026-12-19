/// Small semantics wrappers shared across screens.
///
/// A plain [Text] is silent to assistive tech: a section title is not
/// navigable as a heading and an error that only paints red is never
/// announced. Both were done ad hoc (two screens for headings, two for live
/// regions), so the same fix had to land again on every new screen (r95
/// panel, WCAG 1.3.1 and 4.1.3).
library;

import 'package:material_ui/material_ui.dart';

/// A section title that TalkBack/VoiceOver can navigate by.
class Heading extends StatelessWidget {
  const Heading(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(text, style: style),
  );
}

/// A status or error line announced when it appears or changes.
class LiveStatus extends StatelessWidget {
  const LiveStatus(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(text, style: style),
  );
}
