#!/usr/bin/env python3
"""Validates authored lesson fragments and appends them to the lesson pack.

Usage (from the repo root):
    python3 tool/merge_lesson_fragments.py <fragment.json>... [--write]

A fragment is `{"lessons": [...]}` in the pack's schema. Every lesson is
checked before anything is appended: chapter id exists in the syllabus seed,
the chapter has no lesson yet, sections are non-empty with a title and body.
A fragment with one bad lesson is refused whole.
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PACK = os.path.join(ROOT, 'assets', 'lessons', 'lessons_v1.json')
SEED = os.path.join(ROOT, 'assets', 'syllabus_seed.json')


def main(argv):
    write = '--write' in argv
    paths = [arg for arg in argv if not arg.startswith('--')]
    if not paths:
        print(__doc__.strip())
        return 64
    seed = json.load(open(SEED, encoding='utf-8'))
    chapters = {item['id'] for item in seed['items']}
    pack = json.load(open(PACK, encoding='utf-8'))
    have = {lesson['chapterId'] for lesson in pack['lessons']}

    problems = []
    accepted = []
    for path in paths:
        data = json.load(open(path, encoding='utf-8'))
        lessons = data.get('lessons') if isinstance(data, dict) else data
        if not isinstance(lessons, list):
            problems.append(f'{path}: no lessons array')
            continue
        for lesson in lessons:
            cid = lesson.get('chapterId', '?')
            if cid not in chapters:
                problems.append(f'{path}: {cid} not a syllabus chapter')
            if cid in have:
                problems.append(f'{path}: {cid} already has a lesson')
            if not lesson.get('title'):
                problems.append(f'{path}: {cid} has no title')
            sections = lesson.get('sections') or []
            if not 3 <= len(sections) <= 5:
                problems.append(f'{path}: {cid} has {len(sections)} sections (want 3-5)')
            for section in sections:
                if not section.get('title') or not section.get('body'):
                    problems.append(f'{path}: {cid} section missing title/body')
            accepted.append(lesson)
            have.add(cid)

    if problems:
        print(f'{len(problems)} problems:')
        for p in problems:
            print(' ', p)
        return 1
    print(f'{len(accepted)} lessons valid')
    if write:
        pack['lessons'].extend(accepted)
        open(PACK, 'w', encoding='utf-8').write(
            json.dumps(pack, ensure_ascii=False, indent=1) + '\n')
        print(f'written: {len(pack["lessons"])} lessons in the pack')
    else:
        print('dry run - pass --write to merge')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
