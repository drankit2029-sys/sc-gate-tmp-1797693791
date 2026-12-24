#!/usr/bin/env python3
"""Splits one question pack into per-chapter importable packs.

Usage (from the repo root):
    python3 tool/split_pack_by_chapter.py <pack.json> --out <dir>

A full generated bank (~2M questions, ~2.5 GB of JSON) can neither ship in
the APK nor be decoded whole on a phone: the importer caps a pack at
256 MB and reads it fully into memory. Split by chapter (119 packs, ~21 MB
on average at 2M questions), each file imports on its own through the
app's file-pack path, and the student can take one subject at a time.

Every question keeps its id (deduped across the input: first wins, the
rest are reported). Chapters unknown to the syllabus seed are still split
out, named by their id, so nothing is silently dropped - the app's parser
rejects unknown chapters, and the manifest says so. Prints a manifest of
pack_id, chapter, questions and bytes per output file.
"""
import collections
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SEED = os.path.join(ROOT, 'assets', 'syllabus_seed.json')


def main(argv):
    paths = []
    outdir = None
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == '--out' and i + 1 < len(argv):
            outdir = argv[i + 1]
            i += 2
            continue
        if arg.startswith('--'):
            print(__doc__.strip())
            return 64
        paths.append(arg)
        i += 1
    if len(paths) != 1 or outdir is None:
        print(__doc__.strip())
        return 64

    with open(SEED, encoding='utf-8') as handle:
        seed = json.load(handle)
    known = {item['id'] for item in seed['items']}
    chapters = {item['id']: item for item in seed['items']}

    with open(paths[0], encoding='utf-8') as handle:
        pack = json.load(handle)
    questions = pack.get('questions')
    if not isinstance(questions, list):
        print(f'{paths[0]}: no questions array')
        return 1

    seen = set()
    by_chapter = collections.defaultdict(list)
    duplicates = 0
    unknown = collections.Counter()
    for question in questions:
        qid = question.get('id')
        if qid in seen:
            duplicates += 1
            continue
        seen.add(qid)
        chapter = question.get('chapterId') or 'unknown-chapter'
        if chapter not in known:
            unknown[chapter] += 1
        by_chapter[chapter].append(question)

    os.makedirs(outdir, exist_ok=True)
    manifest = []
    for chapter in sorted(by_chapter):
        rows = by_chapter[chapter]
        pack_id = f'chapter-{chapter}'
        out_pack = {
            'pack_id': pack_id,
            'version': pack.get('version', 1),
            'source': pack.get('source', 'generated'),
            'questions': rows,
        }
        path = os.path.join(outdir, f'{pack_id}.json')
        with open(path, 'w', encoding='utf-8') as handle:
            handle.write(json.dumps(out_pack, ensure_ascii=False) + '\n')
        item = chapters.get(chapter, {})
        manifest.append({
            'pack_id': pack_id,
            'chapterId': chapter,
            'title': item.get('title'),
            'subject': item.get('subject'),
            'questions': len(rows),
            'bytes': os.path.getsize(path),
            'file': os.path.basename(path),
        })

    manifest_path = os.path.join(outdir, 'manifest.json')
    with open(manifest_path, 'w', encoding='utf-8') as handle:
        handle.write(json.dumps({
            'source': os.path.basename(paths[0]),
            'totalQuestions': sum(m['questions'] for m in manifest),
            'duplicatesDropped': duplicates,
            'unknownChapters': dict(unknown),
            'packs': manifest,
        }, ensure_ascii=False, indent=1) + '\n')

    print(f"{sum(m['questions'] for m in manifest)} questions -> "
          f"{len(manifest)} chapter packs in {outdir}")
    print(f"duplicates dropped: {duplicates}")
    if unknown:
        print(f"unknown chapters (parser will reject these): {dict(unknown)}")
    for entry in manifest:
        print(f"  {entry['pack_id']}: {entry['questions']} questions, "
              f"{entry['bytes'] / 1e6:.1f} MB")
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
