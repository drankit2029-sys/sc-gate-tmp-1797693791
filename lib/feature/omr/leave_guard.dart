/// The "leave the live sitting?" confirmation shared by the NEET OMR and JEE
/// CBT shells.
///
/// Both attempt screens had the same PopScope + dialog + draft-flush block
/// copied line for line (r92/r93 code-structure panel); the only difference
/// is the test-key prefix.
library;

import 'package:material_ui/material_ui.dart';

/// Asks before a back gesture abandons a live sitting.
///
/// [active] is true while the sitting is live ([child] then refuses to pop
/// without confirmation). Confirming flushes the draft ([draftFlusher])
/// before the route is removed - removal, not pop, because the dialog is
/// still finishing its exit animation and a pop could target it instead.
class AttemptLeaveGuard extends StatelessWidget {
  const AttemptLeaveGuard({
    super.key,
    required this.active,
    required this.draftFlusher,
    required this.prefix,
    required this.child,
  });

  /// True while leaving would abandon a live sitting.
  final bool active;

  /// Persists the attempt draft; awaited before the route is removed.
  final Future<void> Function() draftFlusher;

  /// Key prefix for the dialog buttons (`<prefix>-leave-stay/confirm`).
  final String prefix;

  final Widget child;

  Future<bool?> _confirm(BuildContext context) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Leave the test?'),
      content: const Text(
        'Your answers are kept as a draft, but the timer keeps running '
        'until you come back.',
      ),
      actions: [
        TextButton(
          key: ValueKey('$prefix-leave-stay'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Stay'),
        ),
        FilledButton(
          key: ValueKey('$prefix-leave-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Leave'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    return PopScope(
      canPop: !active,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await _confirm(context);
        if (leave != true || !context.mounted || route == null) return;
        await draftFlusher();
        if (context.mounted) navigator.removeRoute(route);
      },
      child: child,
    );
  }
}
