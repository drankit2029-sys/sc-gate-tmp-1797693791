/// The OMR home's import card, split out of the screen state.
///
/// A part extension of the same library: it reaches the state's private
/// fields without widening them, and keeps the 1,000-line state class to the
/// flow itself (r98 panel: god classes).
part of 'omr_screen.dart';

extension _OmrImportBody on _OmrScreenState {
  Widget _importBody(BuildContext context) {
    final theme = Theme.of(context);
    // Top-anchored, not centred: the import card is the first thing under the
    // app bar, so the whole void is trailing space below it (round-56 counts:
    // ring y280-666 was centred, ~224 px above / ~225 below; the top anchor
    // leaves the 16 px page token above and ~432 px below the ring). The
    // scroll view keeps a taller card (error text) usable.
    return SingleChildScrollView(
      padding: const EdgeInsets.all(FeatureMetrics.pageHorizontal),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final entry in _resumable) ...[
                Card(
                  key: ValueKey('omr-resume-${entry.paperId}-${entry.mode}'),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.expired
                              ? 'Unfinished attempt - time ran out'
                              : 'Unfinished attempt',
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${entry.paperId} · ${omrModeLabel(entry.mode)}',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                key: ValueKey(
                                  'omr-resume-start-${entry.paperId}-${entry.mode}',
                                ),
                                onPressed: () => _resume(entry),
                                child: Text(
                                  entry.expired ? 'Submit result' : 'Resume',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            TextButton(
                              key: ValueKey(
                                'omr-resume-discard-${entry.paperId}-${entry.mode}',
                              ),
                              onPressed: () => _discardResumable(entry),
                              child: const Text('Discard'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: FeatureMetrics.pageGap),
              ],
              Card(
                child: Padding(
                  // Horizontal 16 keeps the card-hosted CTA on the shared grid
                  // (focus, vault empty); the extra vertical inset grows the only
                  // card on the landing so the trailing page band shrinks.
                  padding: const EdgeInsets.symmetric(
                    horizontal: FeatureMetrics.pageHorizontal,
                    vertical: FeatureMetrics.sectionGap,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.document_scanner_outlined,
                        size: 64,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: FeatureMetrics.pageGap),
                      Text(
                        'Import a practice paper',
                        style: theme.textTheme.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: FeatureMetrics.controlGap),
                      Text(
                        'Pick a JSON file: tap Import paper JSON below. '
                        'NEET papers open the bubble sheet; JEE Main '
                        'papers open the computer-based test with a '
                        'number pad for Section B. Answers score +4 '
                        'when correct, −1 when wrong and 0 when blank, '
                        'and dropped questions are marked correct for '
                        'everyone.',
                        // Round-61 census (omr_import_light): the six body
                        // lines were #1B1B21, the same core as the heading
                        // (16.50:1 on the card), so the card read as one flat
                        // block. The secondary role is onSurfaceVariant
                        // (#46464F light) = 8.99:1 on #FBFAFF, still AA and
                        // the same hierarchy the focus screen uses.
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 32),
                      FilledButton.icon(
                        key: const ValueKey('omr-import'),
                        onPressed: _importing ? null : _pickPaper,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        icon: _importing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.file_open_outlined),
                        label: Text(
                          _importing ? 'Importing…' : 'Import paper JSON',
                        ),
                      ),
                      const SizedBox(height: FeatureMetrics.controlGap),
                      OutlinedButton.icon(
                        key: const ValueKey('omr-sample'),
                        onPressed: _importing ? null : _loadSample,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        icon: const Icon(Icons.science_outlined),
                        label: const Text('Try a sample paper'),
                      ),
                      const SizedBox(height: FeatureMetrics.controlGap),
                      OutlinedButton.icon(
                        key: const ValueKey('omr-quick-log'),
                        onPressed: _importing ? null : _openQuickLog,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(
                            FeatureMetrics.controlHeight,
                          ),
                        ),
                        icon: const Icon(Icons.edit_note),
                        label: const Text('Quick log a mock'),
                      ),
                      if (widget.questions != null) ...[
                        const SizedBox(height: FeatureMetrics.pageGap),
                        Text(
                          'Or build a full mock from your bank',
                          style: theme.textTheme.titleSmall,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: FeatureMetrics.controlGap),
                        FilledButton.tonalIcon(
                          key: const ValueKey('omr-bank-mock-neet'),
                          onPressed: _importing
                              ? null
                              : () => _startBankMock(neetPattern),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              FeatureMetrics.controlHeight,
                            ),
                          ),
                          icon: const Icon(Icons.assignment_outlined),
                          label: const Text('NEET mock · 180 Q · 180 min'),
                        ),
                        const SizedBox(height: FeatureMetrics.controlGap),
                        FilledButton.tonalIcon(
                          key: const ValueKey('omr-bank-mock-jee'),
                          onPressed: _importing
                              ? null
                              : () => _startBankMock(jeeMainPattern),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              FeatureMetrics.controlHeight,
                            ),
                          ),
                          icon: const Icon(Icons.computer_outlined),
                          label: const Text('JEE Main mock · 75 Q · 180 min'),
                        ),
                        const SizedBox(height: FeatureMetrics.controlGap),
                        FilledButton.tonalIcon(
                          key: const ValueKey('omr-bank-mock-jee-adv'),
                          onPressed: _importing
                              ? null
                              : () => _startBankMock(jeeAdvancedPattern),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(
                              FeatureMetrics.controlHeight,
                            ),
                          ),
                          icon: const Icon(Icons.workspaces_outlined),
                          // Derived, never hand-written: the label said
                          // 57 while the pattern sums to 69 (r105 panel).
                          label: Text(
                            'JEE Advanced practice · '
                            '${jeeAdvancedPattern.sections.fold(0, (sum, spec) => sum + spec.count)} Q · '
                            '${jeeAdvancedPattern.duration.inMinutes} min',
                          ),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: FeatureMetrics.pageGap),
                        // Announced, like the same error deeper in the flow:
                        // a failed first import was silent to a screen
                        // reader (r106 critic).
                        LiveStatus(
                          _error!,
                          key: const ValueKey('omr-import-error'),
                          style: TextStyle(color: errorTextOn(theme)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
