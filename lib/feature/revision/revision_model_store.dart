/// On-device lapse model: storage, training data and the enabled flag.
///
/// The weights live in the settings table as JSON; training runs locally
/// from the student's own review history. Nothing leaves the device, and
/// when the model is disabled, untrained or under-sampled the planner uses
/// the FSRS forgetting curve alone (see [ForgetRiskModel]).
library;

import 'dart:convert';

import '../../core/fsrs/fsrs.dart';
import '../../core/revision/revision_planner.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/study_repository.dart';

/// Settings key for the serialized [ForgetRiskModel].
///
/// The key names the model generation, not the payload version: v4 adds the
/// elapsed-days feature, and older payloads are deliberately not migrated -
/// they fail [ForgetRiskModel.fromJson] and retrain (r97 panel).
const String revisionModelKey = 'revision_model_v4';

/// Settings key for the student's opt-out (`false` disables training and use).
const String revisionModelEnabledKey = 'revision_model_enabled_v1';

/// Whether the personalisation model may train and rank. Defaults to true;
/// a malformed stored value also keeps it on user-visible systems (the model
/// only ever re-ranks on-device data, it cannot affect anything else).
Future<bool> revisionModelEnabled(SettingsRepository settings) async {
  final raw = await settings.getJson(revisionModelEnabledKey);
  if (raw == null) return true;
  try {
    return jsonDecode(raw) != false;
  } catch (_) {
    return true;
  }
}

/// Loads the stored model; an untrained model when absent or corrupt.
Future<ForgetRiskModel> loadRevisionModel(SettingsRepository settings) async {
  final raw = await settings.getJson(revisionModelKey);
  if (raw == null) return ForgetRiskModel.untrained();
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) {
      return ForgetRiskModel.untrained();
    }
    return ForgetRiskModel.fromJson(decoded) ?? ForgetRiskModel.untrained();
  } catch (_) {
    return ForgetRiskModel.untrained();
  }
}

/// Persists [model] as JSON (best effort: callers treat failure as "just
/// re-derive the FSRS ranking next time", never as an app error).
Future<void> saveRevisionModel(
  SettingsRepository settings,
  ForgetRiskModel model,
) => settings.setJson(revisionModelKey, jsonEncode(model.toJson()));

/// Key of the training-window fingerprint stored beside the model.
///
/// A same-size window with different reviews (the 20k window rolls: new
/// reviews push old ones out) would otherwise be served by the stale model
/// (r101 panel).
const String revisionModelWindowKey = 'revisionModel.window';

/// The fingerprint the stored model was trained on, or null.
Future<int?> loadRevisionModelWindow(SettingsRepository settings) async {
  final raw = await settings.getJson(revisionModelWindowKey);
  return raw == null ? null : int.tryParse(raw);
}

Future<void> saveRevisionModelWindow(
  SettingsRepository settings,
  int fingerprint,
) => settings.setJson(revisionModelWindowKey, '$fingerprint');

/// One labelled example: [features] as seen at review time, [lapsed] when
/// the answer was forgotten (FSRS grade 1, "Again"), and when it happened so
/// a chronological holdout can split it.
typedef RevisionSample = ({List<double> features, bool lapsed, DateTime at});

/// Rebuilds training samples from stored review history.
///
/// For each review after the card's first, the stability BEFORE it is the
/// previous review's `stabilityAfter`, and the elapsed days are recorded on
/// the review itself - so the FSRS retrievability at that moment is exact,
/// not estimated. The first review of a card has no prior stability and is
/// skipped. Difficulty is the previous review's FSRS difficulty (1-10)
/// normalised to 0-1; the prediction side normalises question difficulty
/// the same way, so both live on one scale.
///
/// No chapter covariates: mastery, wrong streak and cause mix are CURRENT
/// snapshots, and applying them to every historical review leaked the
/// future into training (r95 panel). Only what the review row records is
/// used.
List<RevisionSample> revisionTrainingData({
  required List<ReviewRow> reviews,
  required Set<int> knownCardIds,
  Scheduler? scheduler,
}) {
  final s = scheduler ?? Scheduler();
  final byCard = <int, List<ReviewRow>>{};
  for (final review in reviews) {
    byCard.putIfAbsent(review.cardId, () => <ReviewRow>[]).add(review);
  }
  final samples = <RevisionSample>[];
  for (final entry in byCard.entries) {
    // A review whose card is gone trains nothing: it only needs to know
    // which cards still exist, not their full rows.
    if (!knownCardIds.contains(entry.key)) continue;

    final rows = entry.value.toList()
      ..sort((a, b) {
        final byTime = a.reviewedAt.compareTo(b.reviewedAt);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
    for (var i = 1; i < rows.length; i++) {
      final previous = rows[i - 1];
      final current = rows[i];
      // Same-day learning/relearning repeats have retrievability ~1 and no
      // real forgetting interval; they would dilute the fit (r89 panel).
      if (current.elapsedDays < 1) continue;
      final stability = previous.stabilityAfter;
      if (stability <= 0) continue;
      final state = CardState(
        cardId: entry.key,
        phase: CardPhase.review,
        stability: stability,
        lastReview: current.reviewedAt.subtract(
          Duration(days: current.elapsedDays),
        ),
      );
      final retrievability = s.retrievability(state, current.reviewedAt);
      final difficulty = (previous.difficultyAfter / 10).clamp(0.0, 1.0);
      samples.add((
        features: <double>[
          (1 - retrievability).clamp(0.0, 1.0),
          difficulty,
          // Same bucket as the prediction side (see revisionFeatures).
          (current.elapsedDays / 30).clamp(0.0, 1.0),
        ],
        lapsed: current.rating == 1,
        at: current.reviewedAt,
      ));
    }
  }
  return samples;
}
