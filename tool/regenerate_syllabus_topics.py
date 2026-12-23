#!/usr/bin/env python3
"""Refreshes the topic inventory's bank counts from the bundled question packs.

Usage (from the repo root):
    python3 tool/regenerate_syllabus_topics.py [--write | --check]

--check makes no change and exits 1 when the inventory is stale (CI runs it),
so a bank wave that forgets the recount cannot silently leave a lying
coverage map.

`assets/syllabus_topics.json` maps every syllabus chapter to the topics the
bundled bank carries (`existing`, with counts) and the official topics it
does not cover yet (`added`, with exam membership). The bank grows by the
owner's waves, so the counts and the two lists drift; this tool recounts them
from `assets/question_bank/*.json`.

The official topic union is kept exactly: an id never disappears from a
chapter. A topic with at least one bundled question becomes `existing` with
its real count; one with none becomes `added`, keeping its stored exam
membership when it had one (otherwise the chapter's own exams).

Without --write it prints the summary and the differences only.
"""
import collections
import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
INVENTORY = os.path.join(ROOT, 'assets', 'syllabus_topics.json')
BANK = os.path.join(ROOT, 'assets', 'question_bank', '*.json')
SEED = os.path.join(ROOT, 'assets', 'syllabus_seed.json')


def bank_counts():
    counts = collections.Counter()
    for path in sorted(glob.glob(BANK)):
        with open(path, encoding='utf-8') as handle:
            pack = json.load(handle)
        for question in pack.get('questions', []):
            chapter = question.get('chapterId')
            topic = question.get('topicId')
            if chapter and topic:
                counts[(chapter, topic)] += 1
    return counts


def main(argv):
    if any(arg.startswith('--') and arg not in ('--write', '--check')
           for arg in argv):
        print(__doc__.strip())
        return 64
    write = '--write' in argv
    check = '--check' in argv
    if write and check:
        print('pick one of --write and --check')
        return 64

    with open(INVENTORY, encoding='utf-8') as handle:
        original = handle.read()
    inventory = json.loads(original)
    with open(SEED, encoding='utf-8') as handle:
        seed = json.load(handle)
    chapter_exams = {item['id']: item.get('exams', []) for item in seed['items']}
    counts = bank_counts()

    moved_to_existing = 0
    moved_to_added = 0
    recounted = 0
    chapters = {}
    for chapter_id, data in inventory['chapters'].items():
        old_exams = {
            entry['id']: entry.get('exams', [])
            for entry in data.get('added', [])
        }
        ids = [entry['id'] for entry in data.get('existing', [])]
        ids += [entry['id'] for entry in data.get('added', [])]
        existing = []
        added = []
        for topic_id in ids:
            count = counts.get((chapter_id, topic_id), 0)
            if count > 0:
                existing.append({'id': topic_id, 'count': count})
                if topic_id in old_exams:
                    moved_to_existing += 1
                else:
                    recounted += 1
            else:
                if topic_id not in old_exams:
                    moved_to_added += 1
                added.append({
                    'id': topic_id,
                    'exams': old_exams.get(
                        topic_id, chapter_exams.get(chapter_id, [])
                    ),
                })
        existing.sort(key=lambda entry: (-entry['count'], entry['id']))
        added.sort(key=lambda entry: entry['id'])
        chapters[chapter_id] = {'existing': existing, 'added': added}

    # A bank topic outside the inventory would silently vanish: append it.
    known = {
        (chapter_id, entry['id'])
        for chapter_id, data in chapters.items()
        for kind in ('existing', 'added')
        for entry in data[kind]
    }
    unknown = [pair for pair in counts if pair not in known]
    for chapter_id, topic_id in unknown:
        chapters.setdefault(chapter_id, {'existing': [], 'added': []})
        chapters[chapter_id]['existing'].append(
            {'id': topic_id, 'count': counts[(chapter_id, topic_id)]}
        )

    inventory['chapters'] = chapters
    inventory['counts'] = {
        'chapters': len(chapters),
        'existingTopics': sum(len(d['existing']) for d in chapters.values()),
        'addedTopics': sum(len(d['added']) for d in chapters.values()),
    }
    print(
        f"existing={inventory['counts']['existingTopics']} "
        f"added={inventory['counts']['addedTopics']} "
        f"now-existing={moved_to_existing} now-added={moved_to_added} "
        f"recounted={recounted} unknown-bank-topics={len(unknown)}"
    )
    rendered = json.dumps(inventory, ensure_ascii=False, indent=1) + '\n'
    if check:
        if rendered == original:
            print('inventory matches the bundled bank')
            return 0
        print('inventory is stale - run with --write')
        return 1
    if not write:
        print('dry run - pass --write to update the inventory')
        return 0
    with open(INVENTORY, 'w', encoding='utf-8') as handle:
        handle.write(rendered)
    print(f'written: {INVENTORY}')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
