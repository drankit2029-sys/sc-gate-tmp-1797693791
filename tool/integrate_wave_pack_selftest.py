#!/usr/bin/env python3
"""Self-test for tool/integrate_wave_pack.py (no network, no Drive).

Builds tiny wave packs in a temp dir and checks: a clean pack integrates,
an exact duplicate stem is dropped, an unknown chapter / bad key fails the
whole pack, and a missing explanation is either reported or filled from the
solution steps.
"""
import json
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import integrate_wave_pack as tool  # noqa: E402


def question(qid, stem, chapter='phy-01-units-and-measurements', key='A'):
    return {
        'id': qid,
        'exam': 'NEET',
        'examMask': 4,
        'subject': 'PHYSICS',
        'chapterId': chapter,
        'type': 'MCQ_SINGLE',
        'difficulty': 2,
        'stemJson': {'text': stem},
        'optionsJson': [
            {'key': 'A', 'text': 'a'},
            {'key': 'B', 'text': 'b'},
            {'key': 'C', 'text': 'c'},
            {'key': 'D', 'text': 'd'},
        ],
        'answerJson': {'correct': key},
        'explanation': 'because',
        'solutionJson': {'steps': ['step']},
    }


def write(path, questions):
    with open(path, 'w', encoding='utf-8') as handle:
        json.dump({'questions': questions}, handle)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        pack = os.path.join(tmp, 'pack.json')
        out = os.path.join(tmp, 'out.json')

        write(pack, [question('q1', 'one'), question('q2', 'one')])
        assert tool.main(['--pack', pack, '--out', out]) == 0
        code = tool.main(['--pack', pack, '--out', out, '--write'])
        assert code == 0
        saved = json.load(open(out, encoding='utf-8'))
        assert [q['id'] for q in saved['questions']] == ['q1'], saved

        write(pack, [question('q3', 'three', chapter='not-a-chapter')])
        assert tool.main(['--pack', pack, '--out', out]) == 1

        write(pack, [question('q4', 'four', key='Z')])
        assert tool.main(['--pack', pack, '--out', out]) == 1

        gap = question('q5', 'five')
        del gap['explanation']
        write(pack, [gap])
        assert tool.main(['--pack', pack, '--out', out]) == 1
        assert (
            tool.main(['--pack', pack, '--out', out, '--explain-missing']) == 0
        )
        assert (
            tool.main(
                ['--pack', pack, '--out', out, '--explain-missing', '--write']
            )
            == 0
        )
        saved = json.load(open(out, encoding='utf-8'))
        assert saved['questions'][0]['explanation'] == 'step', saved

    print('OK: integrate_wave_pack self-test passed')


if __name__ == '__main__':
    main()
