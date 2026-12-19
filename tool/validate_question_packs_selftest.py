#!/usr/bin/env python3
"""Self-test for tool/validate_question_packs.py.

The validator is only ever run against known-valid packs in CI, so a
regression that stops it rejecting a duplicate id, a bad answer key or a
missing diagram would stay green (r96 panel). This builds a throwaway asset
root, writes one defective pack per check and asserts a non-zero exit - plus
one valid pack that must pass.

Stdlib only, like the validator itself.
"""

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VALIDATOR = ROOT / 'tool' / 'validate_question_packs.py'
CHAPTER = 'phy-04-laws-of-motion'


def _question(**overrides) -> dict:
    question = {
        'id': 'q1',
        'exam': 'NEET',
        'examMask': 4,
        'subject': 'PHYSICS',
        'chapterId': CHAPTER,
        'type': 'MCQ_SINGLE',
        'difficulty': 1,
        'stemJson': {'text': 'A stem'},
        'optionsJson': [
            {'key': key, 'text': text}
            for key, text in [('A', 'one'), ('B', 'two'), ('C', 'three'), ('D', 'four')]
        ],
        'answerJson': {'correct': 'A'},
        'solutionJson': {'steps': ['A step']},
        'explanation': 'Because one is right.',
        'tagsJson': [],
        'source': 'original',
    }
    question.update(overrides)
    return question


def _pack(*questions) -> dict:
    return {'pack_id': 'selftest', 'version': 1, 'questions': list(questions)}


def _run(root: Path) -> int:
    result = subprocess.run(
        [sys.executable, str(root / 'tool' / 'validate_question_packs.py')],
        cwd=root,
        capture_output=True,
        text=True,
    )
    return result.returncode


def main() -> int:
    cases = {
        'valid': _pack(_question()),
        'duplicate id in a pack': _pack(_question(), _question()),
        'bad answer key': _pack(_question(answerJson={'correct': 'E'})),
        'three options on MCQ_SINGLE': _pack(
            _question(optionsJson=[{'key': k, 'text': k} for k in 'ABC'])
        ),
        'unknown chapter': _pack(_question(chapterId='nope-01')),
        'missing diagram': _pack(
            _question(stemJson={'text': 'see figure', 'image': 'assets/x.png'})
        ),
        'bad numeric answer': _pack(
            _question(
                type='NUM_INT',
                optionsJson=None,
                answerJson={'value': 'five'},
            )
        ),
        'negative tolerance': _pack(
            _question(
                type='NUM_DECIMAL',
                optionsJson=None,
                answerJson={'value': 1.5, 'tolerance': -1},
            )
        ),
        'empty explanation': _pack(_question(explanation='')),
        'no solution steps': _pack(_question(solutionJson={'steps': []})),
        'bad difficulty': _pack(_question(difficulty=9)),
        'unknown type': _pack(_question(type='ESSAY')),
        'duplicate stem and options': _pack(
            _question(id='q1'), _question(id='q2')
        ),
    }
    failures = 0
    for name, pack in cases.items():
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'tool').mkdir()
            shutil.copy(VALIDATOR, root / 'tool')
            bank = root / 'assets' / 'question_bank'
            (bank / 'diagrams').mkdir(parents=True)
            (bank / 'diagrams' / 'manifest.json').write_text('{}')
            (root / 'assets' / 'syllabus_seed.json').write_text(
                json.dumps({'items': [{'id': CHAPTER, 'title': 'Laws'}]})
            )
            (bank / 'pack.json').write_text(json.dumps(pack))
            code = _run(root)
        valid = name == 'valid'
        if (code == 0) != valid:
            print(f'FAIL: {name}: validator exited {code}')
            failures += 1
    if failures:
        print(f'{failures} self-test case(s) failed')
        return 1
    print(f'OK: {len(cases)} validator cases behave as expected')
    return 0


if __name__ == '__main__':
    sys.exit(main())
