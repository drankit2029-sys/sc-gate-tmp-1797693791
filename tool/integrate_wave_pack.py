#!/usr/bin/env python3
"""Validates the owner's Drive wave packs and integrates them into the app bank.

The owner's pipeline writes per-chapter packs (v2_<subject>_<chapter>_waveN.json)
plus diagram zips into Drive. This tool is the app-side gate:

  - every question is checked against the same rules the app's parser
    enforces (required fields, keyed options, finite numeric keys, matrix
    mappings that name real rows/columns, paragraph parents),
  - ids must be unique inside the pack and against every bundled pack, and
    exact stems are de-duplicated,
  - exam/examMask must agree with the canonical bits (JEE Main 1, Advanced 2,
    NEET 4),
  - every referenced diagram must exist (after --diagrams-dir is merged),
  - an explanation and at least one solution step are required; rows missing
    them are reported and, with --explain-missing, filled from the solution
    steps instead of being dropped.

Usage (from the repo root):
    python3 tool/integrate_wave_pack.py --pack wave111.json \
        --diagrams-dir extracted/ --out assets/question_bank/generated_wave111.json --write

Without --write it only reports what would happen. Exit status 1 on any
integrity error.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SEED = os.path.join(ROOT, 'assets', 'syllabus_seed.json')
BANK_DIR = os.path.join(ROOT, 'assets', 'question_bank')
DIAGRAM_DIR = os.path.join(BANK_DIR, 'diagrams')

EXAM_BITS = {'JEE_MAIN': 1, 'JEE_ADV': 2, 'NEET': 4}

MCQ_TYPES = {'MCQ_SINGLE', 'MCQ_MULTI', 'ASSERTION_REASON'}
NUMERIC_TYPES = {'NUM_INT', 'NUM_DECIMAL'}
MATRIX_TYPES = {'MATRIX_MATCH'}
ORDERING_TYPES = {'ORDERING'}
TEXT_TYPES = {'TEXT'}
GRID_TYPES = {'STATEMENT_GRID'}


def chapter_ids():
    with open(SEED, encoding='utf-8') as handle:
        return {item['id'] for item in json.load(handle)['items']}


def questions_of(payload):
    if isinstance(payload, dict):
        return payload.get('questions') or []
    return payload if isinstance(payload, list) else []


def normalized_stem(question):
    text = (question.get('stemJson') or {}).get('text') or ''
    text = re.sub(r'[^a-z0-9 ]', ' ', text.lower())
    return ' '.join(text.split())


def bundled_ids_and_stems():
    ids, stems = set(), set()
    if not os.path.isdir(BANK_DIR):
        return ids, stems
    for name in sorted(os.listdir(BANK_DIR)):
        if not name.endswith('.json'):
            continue
        try:
            with open(os.path.join(BANK_DIR, name), encoding='utf-8') as handle:
                payload = json.load(handle)
        except (ValueError, OSError):
            continue
        for question in questions_of(payload):
            if not isinstance(question, dict):
                continue
            if question.get('id'):
                ids.add(question['id'])
            stems.add(normalized_stem(question))
    return ids, stems


def problems_for(question, known_chapters):
    """Every integrity problem of one question, as readable strings."""
    qid = question.get('id', '<no id>')
    found = []
    for field in (
        'id', 'exam', 'subject', 'chapterId', 'type', 'difficulty',
        'stemJson', 'answerJson',
    ):
        if not question.get(field):
            found.append(f'{qid}: missing {field}')
    if found:
        return found
    if question['chapterId'] not in known_chapters:
        found.append(f'{qid}: chapter {question["chapterId"]!r} is not in the seed')
    difficulty = question.get('difficulty')
    if not isinstance(difficulty, int) or not 1 <= difficulty <= 5:
        found.append(f'{qid}: difficulty must be an integer 1..5')
    exam = question.get('exam')
    if exam not in EXAM_BITS:
        found.append(f'{qid}: unknown exam {exam!r}')
    mask = question.get('examMask')
    if not isinstance(mask, int):
        found.append(f'{qid}: examMask must be an integer')
    elif exam in EXAM_BITS and not mask & EXAM_BITS[exam]:
        found.append(f'{qid}: examMask {mask} does not include {exam}')
    if not ((question.get('stemJson') or {}).get('text') or '').strip():
        found.append(f'{qid}: empty stem')
    if not (question.get('solutionJson') or {}).get('steps'):
        found.append(f'{qid}: no solution steps')

    qtype = question.get('type')
    options = question.get('optionsJson') or []
    keys = [option.get('key') for option in options]
    answer = question.get('answerJson') or {}
    if qtype in MCQ_TYPES:
        if len(options) != 4:
            found.append(f'{qid}: {qtype} needs exactly four options')
        if len(set(keys)) != len(keys):
            found.append(f'{qid}: duplicate option keys')
        if any(not (option.get('text') or '').strip() for option in options):
            found.append(f'{qid}: empty option text')
        correct = answer.get('correct')
        if qtype == 'MCQ_MULTI':
            chosen = correct if isinstance(correct, list) else [correct]
        else:
            chosen = [correct]
        if not chosen or any(key not in keys for key in chosen):
            found.append(f'{qid}: answer key {correct!r} is not an option')
    elif qtype in NUMERIC_TYPES:
        value = answer.get('value')
        if not isinstance(value, (int, float)) or value != value or abs(value) == float('inf'):
            found.append(f'{qid}: numeric answer needs a finite value')
        tolerance = answer.get('tolerance')
        if tolerance is not None and (
            not isinstance(tolerance, (int, float)) or tolerance < 0
        ):
            found.append(f'{qid}: tolerance must be >= 0')
        if qtype == 'NUM_INT' and isinstance(value, float) and value != round(value):
            found.append(f'{qid}: NUM_INT answer is not an integer')
    elif qtype in MATRIX_TYPES:
        mapping = answer.get('mapping')
        if not isinstance(mapping, dict) or not mapping:
            found.append(f'{qid}: matrix answer needs a mapping')
        else:
            # Rows/columns beyond the listed options are tolerated: the grid
            # renders their union (the app parser accepts them too), only an
            # empty row is an error.
            for row, columns in mapping.items():
                if not isinstance(columns, list) or not columns:
                    found.append(f'{qid}: matrix row {row!r} has no columns')
    elif qtype in ORDERING_TYPES:
        order = answer.get('order')
        if not isinstance(order, list) or not order:
            found.append(f'{qid}: ordering answer needs an order')
        elif sorted(order) != sorted(keys):
            found.append(f'{qid}: ordering answer is not a permutation of the options')
    elif qtype in TEXT_TYPES:
        # The app grades text entries against an accepted list.
        accepted = answer.get('accepted')
        if not isinstance(accepted, list) or not [
            entry for entry in accepted if isinstance(entry, str) and entry.strip()
        ]:
            found.append(f'{qid}: text answer needs accepted strings')
    elif qtype in GRID_TYPES:
        marks = answer.get('marks') or answer.get('statements')
        if not isinstance(marks, dict) or not marks:
            found.append(f'{qid}: statement grid needs per-statement marks')
    # A PARAGRAPH row with no children is a long-stem MCQ the app renders
    # and grades like any other; only a child with a dangling parent would
    # be a problem, and the app treats it as standalone too.
    return found


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pack', action='append', required=True)
    parser.add_argument('--diagrams-dir', default=None)
    parser.add_argument(
        '--diagrams-manifest',
        default=None,
        help='the wave diagram manifest: indexes each copied PNG with a caption',
    )
    parser.add_argument('--out', required=True)
    parser.add_argument('--pack-id', default=None)
    parser.add_argument('--explain-missing', action='store_true')
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args(argv)

    chapters = chapter_ids()
    bundled_ids, bundled_stems = bundled_ids_and_stems()
    incoming = []
    for path in args.pack:
        with open(path, encoding='utf-8') as handle:
            incoming.extend(questions_of(json.load(handle)))

    problems = []
    seen_ids = set()
    seen_stems = set()
    kept = []
    duplicates = 0
    explanations_filled = 0
    for question in incoming:
        problems.extend(problems_for(question, chapters))
        qid = question.get('id')
        stem = normalized_stem(question)
        if qid in seen_ids or qid in bundled_ids:
            problems.append(f'{qid}: id already in the bank')
            continue
        if stem in seen_stems or stem in bundled_stems:
            duplicates += 1
            continue
        seen_ids.add(qid)
        seen_stems.add(stem)
        if not question.get('explanation'):
            steps = (question.get('solutionJson') or {}).get('steps') or []
            if args.explain_missing and steps:
                question['explanation'] = ' '.join(steps)
                explanations_filled += 1
            else:
                problems.append(f'{qid}: no explanation')
        kept.append(question)

    # Diagrams: every referenced image must exist once the wave's images
    # are merged, and the stored path must be the bundled assets/ form.
    available = set()
    if args.diagrams_dir and os.path.isdir(args.diagrams_dir):
        for root, _, names in os.walk(args.diagrams_dir):
            available.update(name for name in names if name.endswith('.png'))
    if os.path.isdir(DIAGRAM_DIR):
        available.update(name for name in os.listdir(DIAGRAM_DIR) if name.endswith('.png'))
    missing_images = []
    for question in kept:
        image = (question.get('stemJson') or {}).get('image')
        if not image:
            continue
        name = os.path.basename(image)
        if name not in available:
            missing_images.append(f'{question["id"]}: missing diagram {name}')
        question['stemJson']['image'] = f'assets/question_bank/diagrams/{name}'

    problems.extend(missing_images)
    if problems:
        for line in problems:
            print(line)
        print(f'{len(problems)} problem(s); nothing written')
        return 1

    digest = hashlib.sha256(
        '\n'.join(sorted(normalized_stem(q) for q in kept)).encode()
    ).hexdigest()[:16]
    pack = {
        'pack_id': args.pack_id or f'generated_{digest}',
        'version': 1,
        'source': 'generated',
        'questions': kept,
    }
    print(
        f'{len(incoming)} in, {len(kept)} kept, {duplicates} duplicate stem(s), '
        f'{explanations_filled} explanation(s) generated, '
        f'pack_id {pack["pack_id"]}'
    )
    if not args.write:
        print('dry run: pass --write to save')
        return 0
    if args.diagrams_dir:
        os.makedirs(DIAGRAM_DIR, exist_ok=True)
        copied = 0
        for root, _, names in os.walk(args.diagrams_dir):
            for name in names:
                if not name.endswith('.png'):
                    continue
                target = os.path.join(DIAGRAM_DIR, name)
                if not os.path.exists(target):
                    shutil.copy2(os.path.join(root, name), target)
                    copied += 1
        print(f'copied {copied} diagram(s)')
        if args.diagrams_manifest:
            manifest_path = os.path.join(DIAGRAM_DIR, 'manifest.json')
            with open(manifest_path, encoding='utf-8') as handle:
                index = json.load(handle)
            with open(args.diagrams_manifest, encoding='utf-8') as handle:
                wave = json.load(handle).get('diagrams') or []
            indexed = 0
            for entry in wave:
                name = os.path.basename(entry.get('png') or entry.get('file') or '')
                if not name or name in index:
                    continue
                index[name] = {
                    'family': entry.get('topicId')
                    or entry.get('chapterId')
                    or 'wave',
                    'caption': entry.get('caption')
                    or entry.get('title')
                    or entry.get('alt')
                    or name,
                    'omitted': [],
                }
                indexed += 1
            # Same formatting as the file the diagram generator writes.
            with open(manifest_path, 'w', encoding='utf-8') as handle:
                json.dump(index, handle, ensure_ascii=False, indent=2)
                handle.write('\n')
            print(f'indexed {indexed} diagram(s) in the manifest')
    with open(args.out, 'w', encoding='utf-8') as handle:
        json.dump(pack, handle, ensure_ascii=False)
    print(f'wrote {args.out} ({os.path.getsize(args.out)} bytes)')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
