/// The on-screen numeric keypad shared by the JEE CBT and the OMR shells.
///
/// One widget so a keypad fix (target size, semantics label, decimal key)
/// lands in both shells at once; each shell keeps its own widget keys through
/// [keyPrefix] and its own entry state.
library;

import 'package:material_ui/material_ui.dart';

import '../common/feature_metrics.dart';

class NumericKeypad extends StatelessWidget {
  const NumericKeypad({
    super.key,
    required this.decimal,
    required this.onDigit,
    required this.onDot,
    this.onSign,
    required this.onBackspace,
    required this.onClear,
    this.keyPrefix = 'jee',
  });

  /// Whether the dot key is offered at all (a question whose answer cannot
  /// carry a fraction must not let one be typed).
  final bool decimal;
  final void Function(int digit) onDigit;
  final VoidCallback onDot;

  /// Null hides the sign key: a digits-only entry (JEE Main Section B) has
  /// no use for it, and a disabled key would still invite taps (r105 panel).
  final VoidCallback? onSign;
  final VoidCallback onBackspace;
  final VoidCallback onClear;

  /// Prefix of the keypad's widget keys ('jee-key-1', 'omr-key-1', ...).
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    const rows = <List<int>>[
      <int>[1, 2, 3],
      <int>[4, 5, 6],
      <int>[7, 8, 9],
    ];
    return Column(
      children: [
        for (final row in rows)
          Row(
            children: [
              for (final digit in row)
                Expanded(
                  child: _slot(
                    _button(
                      key: ValueKey('$keyPrefix-key-$digit'),
                      label: '$digit',
                      onTap: () => onDigit(digit),
                    ),
                  ),
                ),
            ],
          ),
        Row(
          children: [
            Expanded(
              child: _slot(
                _button(
                  key: ValueKey('$keyPrefix-key-0'),
                  label: '0',
                  onTap: () => onDigit(0),
                ),
              ),
            ),
            if (decimal)
              Expanded(
                child: _slot(
                  _button(
                    key: ValueKey('$keyPrefix-key-dot'),
                    label: '.',
                    semanticsLabel: 'Decimal point',
                    onTap: onDot,
                  ),
                ),
              ),
            if (onSign case final sign?)
              Expanded(
                child: _slot(
                  _button(
                    key: ValueKey('$keyPrefix-key-sign'),
                    label: '±',
                    semanticsLabel: 'Toggle sign',
                    onTap: sign,
                  ),
                ),
              ),
            Expanded(
              child: _slot(
                _button(
                  key: ValueKey('$keyPrefix-key-backspace'),
                  label: '⌫',
                  semanticsLabel: 'Backspace',
                  onTap: onBackspace,
                ),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: _slot(
                _button(
                  key: ValueKey('$keyPrefix-key-clear'),
                  label: 'Clear',
                  onTap: onClear,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _slot(Widget child) =>
      Padding(padding: const EdgeInsets.all(4), child: child);

  Widget _button({
    required Key key,
    required String label,
    String? semanticsLabel,
    required VoidCallback onTap,
  }) {
    return OutlinedButton(
      key: key,
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(FeatureMetrics.controlHeight),
      ),
      // A screen reader would otherwise read the glyph itself ("±", "⌫").
      child: Text(label, semanticsLabel: semanticsLabel),
    );
  }
}
