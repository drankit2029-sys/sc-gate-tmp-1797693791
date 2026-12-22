part of 'omr_screen.dart';

/// Pre-start summary for a bank mock.
///
/// Shows what the paper asks for, what the bank can actually supply per
/// section, and the seed behind the sample (with a shuffle control). The
/// brief requires this before a mock starts (full-mock brief §3); the
/// shortfall used to surface as a snackbar only after the paper was already
/// built (r97 panel).
///
/// Pops with the chosen seed, or null when dismissed.
///
/// The coverage numbers are subject-and-type counts, the same filters the
/// sampler applies. They are an upper bound, not a promise: the spread
/// sampler and the difficulty mix can still fall short, which the built
/// paper reports honestly after Start.
class MockPrestartSheet extends StatefulWidget {
  const MockPrestartSheet({
    super.key,
    required this.pattern,
    required this.coverage,
    required this.initialSeed,
  });

  final MockPattern pattern;

  /// Bank questions available per section, parallel to
  /// [MockPattern.sections].
  final List<int> coverage;

  final int initialSeed;

  @override
  State<MockPrestartSheet> createState() => _MockPrestartSheetState();
}

class _MockPrestartSheetState extends State<MockPrestartSheet> {
  late int _seed = widget.initialSeed;

  int get _asked =>
      widget.pattern.sections.fold(0, (sum, spec) => sum + spec.count);

  int get _available => widget.coverage.fold(0, (sum, count) => sum + count);

  void _shuffle() {
    setState(() {
      _seed = DateTime.now().millisecondsSinceEpoch & 0x7fffffff;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pattern = widget.pattern;
    final sections = pattern.sections;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          FeatureMetrics.pageGap,
          FeatureMetrics.controlGap,
          FeatureMetrics.pageGap,
          FeatureMetrics.pageGap,
        ),
        // Scrollable: at a large text scale a multi-section pattern pushes
        // the Start button past the sheet's height (WCAG 1.4.4 - r105
        // panel), so the sheet must give way instead of clipping the CTA.
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      pattern.label,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text(
                '$_asked questions · ${pattern.duration.inMinutes} min · '
                'negative marking',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: FeatureMetrics.pageGap),
              Text('Bank coverage', style: theme.textTheme.titleSmall),
              const SizedBox(height: FeatureMetrics.controlGap),
              for (var index = 0; index < sections.length; index++)
                _CoverageRow(
                  spec: sections[index],
                  available: index < widget.coverage.length
                      ? widget.coverage[index]
                      : 0,
                ),
              const SizedBox(height: FeatureMetrics.pageGap),
              Row(
                children: [
                  Icon(Icons.shuffle, size: 18, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Paper variant #$_seed',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('omr-mock-shuffle'),
                    onPressed: _shuffle,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Shuffle'),
                  ),
                ],
              ),
              const SizedBox(height: FeatureMetrics.controlGap),
              FilledButton(
                key: const ValueKey('omr-mock-start'),
                onPressed: _available == 0
                    ? null
                    : () => Navigator.of(context).pop(_seed),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(
                    FeatureMetrics.controlHeight,
                  ),
                ),
                child: const Text('Start mock'),
              ),
              if (_available == 0) ...[
                const SizedBox(height: FeatureMetrics.controlGap),
                Text(
                  'The bank has no questions this paper can use yet. '
                  'Load a pack in Practice first.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One section's supply against its demand.
///
/// A shortfall is said in words and marked with an icon, never colour alone.
class _CoverageRow extends StatelessWidget {
  const _CoverageRow({required this.spec, required this.available});

  final MockSectionSpec spec;
  final int available;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final short = spec.count - available;
    final ok = short <= 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_outline : Icons.error_outline,
            size: 16,
            color: ok ? scheme.primary : scheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(spec.name, style: theme.textTheme.bodyMedium)),
          // An upper bound: BIOLOGY rows serve both Botany and Zoology,
          // and the count cannot see the sampler's gradeability filter, so
          // the sheet never claims more than it can know (r105 panel).
          Text(
            ok
                ? 'up to $available / ${spec.count}'
                : 'up to $available / ${spec.count} · short by $short',
            style: theme.textTheme.bodySmall?.copyWith(
              color: ok ? scheme.onSurfaceVariant : scheme.error,
            ),
          ),
        ],
      ),
    );
  }
}
