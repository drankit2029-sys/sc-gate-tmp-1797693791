/// Create/edit one Vault card, with a debounced draft autosave so a killed
/// process does not lose the edit (M3 resume-after-kill).
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../data/db/app_database.dart';
import '../../common/local_image.dart';
import '../../../data/repositories/study_repository.dart';
import 'draft_store.dart';
import 'vault_card_query.dart';
import '../../syllabus/syllabus_seed_loader.dart';
import '../../../core/syllabus/syllabus_seed.dart';
import '../../../core/lifecycle/draft_lifecycle_flush.dart';
import '../../common/feature_colors.dart';
import '../../common/semantics_text.dart';

/// Front/back/cause/tags editor for a new or existing card.
///
/// The draft is written to the Settings table ~500 ms after the last edit and
/// is offered back ("Restore draft?") the next time the same card is opened.
class CardEditorScreen extends StatefulWidget {
  const CardEditorScreen({
    super.key,
    required this.cards,
    required this.settings,
    this.card,
    this.initialImagePath,
    this.seedLoader,
  });

  final CardRepository cards;
  final SettingsRepository settings;

  /// The row being edited, or null for a new card.
  final CardRow? card;

  /// Image handed over by the capture flow for a new card. Ignored when
  /// [card] already has its own image.
  final String? initialImagePath;

  /// Chapter list source; null uses the bundled seed. Injectable for tests.
  final SyllabusSeedLoader? seedLoader;

  @override
  State<CardEditorScreen> createState() => _CardEditorScreenState();
}

class _CardEditorScreenState extends State<CardEditorScreen>
    with DraftLifecycleFlush<CardEditorScreen> {
  static const Duration _autosaveDelay = Duration(milliseconds: 500);

  late final TextEditingController _front;
  late final TextEditingController _back;
  late final TextEditingController _tags;
  late final DraftStore _drafts;

  Timer? _autosave;

  /// Set once the card is saved: dispose must not resurrect a cleared draft.
  bool _saved = false;

  /// True while the restore prompt is open: the draft it offers is the only
  /// copy of the edits, so the lifecycle flush must not overwrite or delete
  /// it meanwhile (round 35 panel).
  bool _restorePromptPending = false;

  /// A save is in flight: the button is inert until it settles.
  bool _saving = false;
  String _causeCode = '';
  String? _imagePath;
  String? _syllabusItemId;
  SyllabusSeed? _seed;
  String? _frontError;

  /// One-time warning after a failed draft write.
  bool _draftFailureShown = false;
  String? _backError;

  /// A failed write (disk full, database closed) is surfaced here instead of
  /// being swallowed: the editor stays open with the draft intact.
  String? _saveError;

  @override
  void initState() {
    super.initState();
    final card = widget.card;
    _front = TextEditingController(text: card?.front ?? '');
    _back = TextEditingController(text: card?.back ?? '');
    _tags = TextEditingController(
      text: decodeTags(card?.tagsJson ?? '[]').join(', '),
    );
    final cause = card?.cause;
    _causeCode = cause != null && vaultCauseCodes.contains(cause) ? cause : '';
    _imagePath = card?.imagePath ?? widget.initialImagePath;
    _drafts = DraftStore(widget.settings);
    _syllabusItemId = widget.card?.syllabusItemId;
    unawaited(_loadSeed());
    for (final controller in [_front, _back, _tags]) {
      controller.addListener(_onEdited);
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_restoreDraft()),
    );
  }

  @override
  void dispose() {
    _autosave?.cancel();
    // Flush the last edit (and a capture-only draft) while the controllers
    // are still readable; a saved card has already cleared its draft.
    unawaited(flushDraft());
    _front.dispose();
    _back.dispose();
    _tags.dispose();
    super.dispose();
  }

  void _onEdited() {
    if (_frontError != null && _front.text.trim().isNotEmpty) {
      setState(() => _frontError = null);
    }
    if (_backError != null && _back.text.trim().isNotEmpty) {
      setState(() => _backError = null);
    }
    _autosave?.cancel();
    _autosave = Timer(_autosaveDelay, () => unawaited(_persistDraft()));
  }

  /// A pending debounced write must not die with a backgrounded process.
  @override
  Future<void> flushDraft() async {
    // A save in flight owns the draft: a back press must not write it again
    // after the save cleared it (it would resurrect an already-saved card's
    // draft - r105 panel). A failed save re-files the captured draft itself.
    if (_saved || _restorePromptPending || _saving) return;
    _autosave?.cancel();
    await _persistDraft();
  }

  CardDraft _currentDraft() => CardDraft(
    front: _front.text,
    back: _back.text,
    cause: _causeCode.isEmpty ? null : _causeCode,
    tags: _parseTags(),
    imagePath: _imagePath,
    syllabusItemId: _syllabusItemId,
  );

  List<String> _parseTags() => _tags.text
      .split(',')
      .map((tag) => tag.trim())
      .where((tag) => tag.isNotEmpty)
      .toList();

  Future<void> _persistDraft() async {
    try {
      final draft = _currentDraft();
      if (draft.isEmpty) {
        await _drafts.clear(widget.card?.id);
      } else {
        await _drafts.save(widget.card?.id, draft);
      }
    } catch (_) {
      // Best effort: the text stays in the editor, and a failed autosave
      // must not escape as an unhandled async error - but say it once
      // (round 31 panel: a full disk was silent).
      if (!_draftFailureShown && mounted) {
        _draftFailureShown = true;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text(
              'Draft not saved: your edits may not survive a crash or '
              'closing the app.',
            ),
          ),
        );
      }
    }
  }

  /// Loads the chapter list; the selector simply stays hidden on failure.
  Future<void> _loadSeed() async {
    try {
      final seed = await (widget.seedLoader ?? loadSyllabusSeed)();
      if (!mounted) return;
      setState(() {
        _seed = seed;
        // The stored id stays untouched: only the dropdown's value is
        // sanitised. Nulling it here erased an OMR/import chapter id on the
        // next Save (r106 critic).
      });
    } catch (_) {
      // No seed, no picker: the card still saves without a chapter.
    }
  }

  /// Front label for a photo-only card: 'Photo mistake' plus whatever
  /// detail identifies it (chapter title first, then the cause).
  String _photoLabel(String? cause) {
    String? chapter;
    for (final item in _seed?.items ?? const <SyllabusItem>[]) {
      if (item.id == _syllabusItemId) {
        chapter = item.title;
        break;
      }
    }
    final detail = chapter ?? (cause == null ? null : vaultCauseLabels[cause]);
    return detail == null ? 'Photo mistake' : 'Photo mistake · $detail';
  }

  /// [id] only when the bundled seed actually knows it.
  ///
  /// OMR-sourced cards can carry paper ids the seed does not have, and the
  /// chapter dropdown asserts on a value outside its items - the cause
  /// dropdown is already sanitised this way (round 26 panel).
  String? _knownChapter(String? id) {
    final seed = _seed;
    if (id == null || seed == null) return id;
    return seed.items.any((item) => item.id == id) ? id : null;
  }

  Future<void> _restoreDraft() async {
    final draft = await _drafts.load(widget.card?.id);
    if (!mounted) return;
    if (draft == null) {
      // A fresh capture opens with an image but no text edit yet: keep the
      // image referenced from the first frame so a process death before the
      // first keystroke cannot leave it to the startup janitor (round 26).
      if (widget.card == null && _imagePath != null) {
        try {
          await _drafts.save(null, _currentDraft());
        } catch (_) {
          // Best effort - the janitor's age grace is the backstop.
        }
      }
      return;
    }
    _restorePromptPending = true;
    final restore = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore draft?'),
        content: SingleChildScrollView(
          child: Text(
            'An unsaved draft was found for this '
            '${widget.card == null
                ? 'new mistake'
                : widget.card!.cardType == 'memory'
                ? 'memory card'
                : 'mistake'}:\n\n'
            '${draft.preview}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Discard'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    _restorePromptPending = false;
    if (!mounted) return;
    if (restore ?? false) {
      _autosave?.cancel();
      _front.text = draft.front;
      _back.text = draft.back;
      _tags.text = draft.tags.join(', ');
      setState(() {
        final restoredCause = draft.cause;
        _causeCode =
            restoredCause != null && vaultCauseCodes.contains(restoredCause)
            ? restoredCause
            : '';
        // The draft is a full snapshot: assigning it directly lets a
        // cleared photo/chapter stay cleared (the old `?? _imagePath`
        // resurrected the stored photo and then saved it again - r106
        // critic). A fresh capture's image survives only when the draft
        // never had one.
        _imagePath = draft.imagePath ?? widget.initialImagePath;
        _syllabusItemId = draft.syllabusItemId;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Draft restored')));
    } else if (restore == false) {
      // Only an explicit Discard deletes it: a dismissal (tap outside, back)
      // leaves the stored draft untouched, as the OMR path documents.
      await _drafts.clear(widget.card?.id);
    }
  }

  Future<void> _save() async {
    // The button stays tappable while the write runs: a double tap inserted
    // two identical cards, each scheduled independently (round 35 panel).
    if (_saving) return;
    _saving = true;
    final typedFront = _front.text.trim();
    final hasImage = _imagePath != null && _imagePath!.isNotEmpty;
    if (typedFront.isEmpty && !hasImage) {
      _saving = false;
      setState(() => _frontError = 'Front is required');
      return;
    }
    // Without an image the back is the only answer side: a card with an
    // empty back has nothing to recall yet still grades and schedules
    // forever (round 30 panel). Photo cards stay one-tap.
    if (_back.text.trim().isEmpty && !hasImage) {
      _saving = false;
      setState(() => _backError = 'Back is required (or add an image)');
      return;
    }
    _autosave?.cancel();
    final card = widget.card;
    final cause = _causeCode.isEmpty ? null : _causeCode;
    // Captured before the write: if the editor is left while it runs, the
    // controllers are disposed by the time a failure lands, so this is the
    // only copy of the edits to re-file as a draft.
    final draftAtSave = _currentDraft();
    // A photographed question is a complete card on its own (the capture
    // flow hands over only an image): the front becomes a short label
    // instead of forcing a transcription before saving (round 22 panel).
    // The label carries the chapter (else the cause) so photo-only cards do
    // not all read identically in the Vault (round 30 panel).
    final front = typedFront.isEmpty ? _photoLabel(cause) : typedFront;

    try {
      if (card == null) {
        await widget.cards.insertCard(
          front: front,
          back: _back.text.trim(),
          cause: cause,
          imagePath: _imagePath,
          // Persisted as stored: a chapter the bundled seed does not know
          // is still the student's data.
          syllabusItemId: _syllabusItemId,
          tags: _parseTags(),
        );
      } else {
        await widget.cards.updateCard(
          card,
          front: front,
          back: _back.text.trim(),
          cause: cause,
          syllabusItemId: _syllabusItemId,
          imagePath: _imagePath,
          tags: _parseTags(),
        );
      }
    } catch (error) {
      // A failed write must not look saved: keep the editor open with the
      // draft intact and say what happened (round 21 panel: silent failure).
      _saving = false;
      if (!mounted) {
        // Left mid-save and it failed: re-file the captured edits so they
        // are not lost with the popped editor.
        try {
          await _drafts.save(card?.id, draftAtSave);
        } catch (_) {}
        return;
      }
      setState(() => _saveError = 'Could not save: $error');
      return;
    }
    // The photo was removed from an existing card: purge the file once no
    // card references it, like a deleted card does (best effort - the
    // capture janitor sweeps leftovers).
    final oldImage = card?.imagePath;
    if (oldImage != null && oldImage.isNotEmpty && _imagePath == null) {
      try {
        if (!await widget.cards.isImageReferenced(oldImage)) {
          await deleteLocalImage(oldImage);
        }
      } catch (_) {}
    }
    // The card is saved. Clearing the superseded draft is best effort: a
    // failure here must not report the save as failed, or the user retries
    // and gets a duplicate card (round 30 panel).
    try {
      // Edits typed while the write ran are neither in the card nor flushed
      // later (dispose skips a saving editor): keep them as the draft
      // instead of clearing it (r106 critic). Unmounted, the controllers are
      // gone, so the captured snapshot is the only copy.
      if (!mounted) {
        await _drafts.save(card?.id, draftAtSave);
      } else if (_currentDraft().sameAs(draftAtSave)) {
        await _drafts.clear(card?.id);
      } else {
        final pending = _currentDraft();
        if (pending.isEmpty) {
          await _drafts.clear(card?.id);
        } else {
          await _drafts.save(card?.id, pending);
        }
      }
    } catch (_) {}
    if (!mounted) return;
    _saved = true;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.card == null
              ? 'New mistake'
              : widget.card!.cardType == 'memory'
              ? 'Edit memory card'
              : 'Edit mistake',
        ),
        actions: [TextButton(onPressed: _save, child: const Text('Save'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_saveError != null) ...[
            LiveStatus(
              _saveError!,
              key: const ValueKey('editor-save-error'),
              style: TextStyle(color: errorTextOn(Theme.of(context))),
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            key: const ValueKey('editor-front'),
            controller: _front,
            autofocus: widget.card == null,
            minLines: 1,
            maxLines: 4,
            decoration: InputDecoration(
              labelText: 'Front',
              hintText: 'What went wrong?',
              errorText: _frontError,
              border: const OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(12)),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('editor-back'),
            controller: _back,
            minLines: 1,
            maxLines: 5,
            decoration: InputDecoration(
              labelText: 'Back',
              hintText: 'What should you remember?',
              errorText: _backError,
              border: const OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(12)),
              ),
            ),
          ),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: const InputDecoration(
              labelText: 'Cause',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(12)),
              ),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const ValueKey('editor-cause'),
                value: _causeCode,
                isDense: true,
                isExpanded: true,
                items: [
                  const DropdownMenuItem(value: '', child: Text('No cause')),
                  for (final code in vaultCauseCodes)
                    DropdownMenuItem(
                      value: code,
                      child: Text('$code - ${vaultCauseLabels[code]}'),
                    ),
                ],
                onChanged: (value) {
                  setState(() => _causeCode = value ?? '');
                  _onEdited();
                },
              ),
            ),
          ),
          if (_seed != null) ...[
            const SizedBox(height: 12),
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Chapter',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                ),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const ValueKey('editor-syllabus'),
                  value: _knownChapter(_syllabusItemId),
                  isDense: true,
                  isExpanded: true,
                  hint: const Text('No chapter'),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('No chapter'),
                    ),
                    // Seed order groups the chapters by subject already.
                    for (final item in _seed!.items)
                      DropdownMenuItem(
                        value: item.id,
                        child: Text(
                          '${item.subject} · ${item.title}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    setState(() {
                      _syllabusItemId = (value == null || value.isEmpty)
                          ? null
                          : value;
                    });
                    _onEdited();
                  },
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('editor-tags'),
            controller: _tags,
            decoration: const InputDecoration(
              labelText: 'Tags',
              hintText: 'comma, separated, tags',
              prefixIcon: Icon(Icons.tag),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(12)),
              ),
            ),
          ),
          if (_imagePath != null) ...[
            const SizedBox(height: 16),
            ClipRRect(
              key: const ValueKey('editor-image'),
              borderRadius: BorderRadius.circular(8),
              child: buildLocalImage(
                path: _imagePath!,
                semanticLabel: 'Card photo preview',
                height: 160,
                width: double.infinity,
                // Contain, not cover: the editor must show the whole captured
                // question, never a crop of it (round 23 panel).
                fit: BoxFit.contain,
                cacheHeight: (160 * MediaQuery.devicePixelRatioOf(context))
                    .round(),
                fallback: Container(
                  height: 120,
                  alignment: Alignment.center,
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: const Icon(Icons.broken_image_outlined),
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const ValueKey('editor-image-remove'),
                onPressed: () {
                  setState(() => _imagePath = null);
                  _onEdited();
                },
                icon: const Icon(Icons.delete_outline),
                label: const Text('Remove photo'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
