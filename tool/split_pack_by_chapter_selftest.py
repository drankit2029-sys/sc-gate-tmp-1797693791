#!/usr/bin/env python3
"""Self-test for split_pack_by_chapter.py (pure Python, temp dirs only)."""
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOL = os.path.join(ROOT, 'tool', 'split_pack_by_chapter.py')


def q(qid, chapter):
    return {'id': qid, 'chapterId': chapter, 'type': 'MCQ_SINGLE'}


def main():
    pack = {
        'pack_id': 'mega',
        'version': 1,
        'source': 'generated',
        'questions': [
            q('a', 'phy-01-units-and-measurements'),
            q('b', 'phy-01-units-and-measurements'),
            q('a', 'chem-01-some-basic-concepts-of-chemistry'),  # dup id
            q('c', 'chem-01-some-basic-concepts-of-chemistry'),
            q('d', 'no-such-chapter'),
        ],
    }
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, 'mega.json')
        out = os.path.join(tmp, 'out')
        with open(src, 'w', encoding='utf-8') as handle:
            json.dump(pack, handle)
        result = subprocess.run(
            [sys.executable, TOOL, src, '--out', out],
            capture_output=True, text=True, cwd=ROOT,
        )
        assert result.returncode == 0, result.stdout + result.stderr

        phy = json.load(open(os.path.join(
            out, 'chapter-phy-01-units-and-measurements.json')))
        assert [x['id'] for x in phy['questions']] == ['a', 'b'], phy
        chem = json.load(open(os.path.join(
            out, 'chapter-chem-01-some-basic-concepts-of-chemistry.json')))
        # The duplicate 'a' was dropped: first chapter wins.
        assert [x['id'] for x in chem['questions']] == ['c'], chem

        manifest = json.load(open(os.path.join(out, 'manifest.json')))
        assert manifest['totalQuestions'] == 4, manifest
        assert manifest['duplicatesDropped'] == 1, manifest
        assert manifest['unknownChapters'] == {'no-such-chapter': 1}, manifest
        by_id = {m['pack_id']: m for m in manifest['packs']}
        assert by_id['chapter-phy-01-units-and-measurements'][
            'questions'] == 2
        assert by_id['chapter-phy-01-units-and-measurements'][
            'subject'] == 'Physics'

        # Usage errors exit 64, like the sibling merge tools.
        for args in ([], ['--help'], [src], [src, '--out']):
            r = subprocess.run(
                [sys.executable, TOOL, *args],
                capture_output=True, text=True, cwd=ROOT,
            )
            assert r.returncode == 64, (args, r.returncode, r.stdout)
    print('split_pack_by_chapter self-test ok')
    return 0


if __name__ == '__main__':
    sys.exit(main())
