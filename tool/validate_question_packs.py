#!/usr/bin/env python3
"""Standalone validator for the Study Companion question packs.

Stdlib only. Runnable from the repository root as
`python3 tool/validate_question_packs.py`, and also from the questions-only CI
bundle (where it sits next to `assets/`). The asset root is auto-detected: the
script's own directory or its parent, whichever contains
`assets/question_bank`.

Checks:
  * every pack is valid JSON with a top-level "questions" array;
  * every question has the required fields, a known type and difficulty 1..5;
  * ids are unique within a pack and across all packs;
  * no two questions in a pack repeat a stem together with their options;
  * chapterId exists in assets/syllabus_seed.json;
  * option answer keys point at real options (and single/multi arity holds);
  * MCQ_SINGLE carries exactly four options keyed A, B, C, D;
  * no question repeats an option text; shared option sets are reported as
    notes (assertion-reason templates repeat by design);
  * NUM_INT / NUM_DECIMAL answers carry a numeric value, and a tolerance that
    is finite and >= 0 when present (a missing one defaults to 0 in the app);
  * explanation is non-empty and at least one solution step exists;
  * source and examMask are present on every entry;
  * referenced diagram images exist and are indexed in the diagram manifest,
    and every manifest entry exists on disk.

Exit status: 0 when clean, 1 when any error is found.
"""

import json
import math
import re
import sys
from pathlib import Path

OPTION_TYPES = {"MCQ_SINGLE", "MCQ_MULTI", "ASSERTION_REASON", "PARAGRAPH"}
NUMERIC_TYPES = {"NUM_INT", "NUM_DECIMAL"}
KNOWN_TYPES = OPTION_TYPES | NUMERIC_TYPES | {
    "MATRIX_MATCH",
    "PARAGRAPH",
    "ORDERING",
    "STATEMENT_GRID",
    "TEXT",
}

# Mirrors lib/core/question/question.dart (jeeMainExamMask etc.): one bit per
# exam a question fits.
EXAM_MASK_BITS = {"JEE_MAIN": 1, "JEE_ADV": 2, "NEET": 4}

# Mirrors examQuestionTypeCodes in the same file: the types a student of each
# exam can meet in the paper. A question tagged with an exam that does not
# allow its type is hidden by the exam chip - reported as a note, not an
# error, because the tag is metadata an author can correct.
EXAM_TYPE_CODES = {
    "NEET": {"MCQ_SINGLE", "ASSERTION_REASON"},
    "JEE_MAIN": {
        "MCQ_SINGLE",
        "NUM_INT",
        "MATRIX_MATCH",
        "PARAGRAPH",
        "STATEMENT_GRID",
    },
    "JEE_ADV": {
        "MCQ_SINGLE",
        "MCQ_MULTI",
        "NUM_INT",
        "NUM_DECIMAL",
        "MATRIX_MATCH",
        "PARAGRAPH",
        "STATEMENT_GRID",
    },
}

errors = []
notes = []
exam_type_mismatch = {}


def err(where, message):
    errors.append(f"{where}: {message}")


def note(message):
    notes.append(message)


def is_number(value):
    # bool is an int subclass in Python; true/false is not a numeric answer.
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def find_root():
    """The directory holding assets/question_bank: script dir or its parent."""
    here = Path(__file__).resolve().parent
    for candidate in (here, here.parent):
        if (candidate / "assets" / "question_bank").is_dir():
            return candidate
    return Path.cwd()


def _check_generated_id_prefixes(root, pack_paths):
    """Generated ids must be append-only (R6-5).

    Ids are `${templateId}-${n}`, so identity does not depend on wording.
    It does shift if a template's parameter loop is trimmed or reordered,
    orphaning stored attempts. `tool/generated_ids_prefix.json` pins the
    ordered id list of every template that ever shipped: an append keeps the
    prefix, a trim or rename fails the hash.
    """
    import hashlib

    fixture_path = root / "tool" / "generated_ids_prefix.json"
    if not fixture_path.is_file():
        return
    try:
        golden = json.loads(fixture_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        err("tool/generated_ids_prefix.json", f"invalid JSON: {exc}")
        return
    per = {}
    for pack_path in pack_paths:
        try:
            pack = json.loads(pack_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            continue
        questions = pack if isinstance(pack, list) else pack.get("questions", [])
        for q in questions:
            if not isinstance(q, dict):
                continue
            tpl = q.get("templateId")
            qid = q.get("id")
            if not isinstance(tpl, str) or not isinstance(qid, str):
                continue
            # Ids are `${templateId}-${n}` for the authored generator and
            # `${templateId}-v${n}` for the content compiler: both are
            # append-only ordinals and must be pinned (r91 panel).
            suffix = qid.rsplit("-", 1)
            if len(suffix) != 2:
                continue
            tail = suffix[1]
            if tail.isdigit():
                ordinal = int(tail)
            elif tail.startswith("v") and tail[1:].isdigit():
                ordinal = int(tail[1:])
            else:
                continue
            per.setdefault(tpl, []).append((ordinal, qid))
    for tpl, entry in golden.items():
        count = entry.get("count", 0)
        want = entry.get("sha256", "")
        ids = [qid for _, qid in sorted(per.get(tpl, []))]
        if len(ids) < count:
            err(
                "tool/generated_ids_prefix.json",
                f"{tpl}: {len(ids)} ids but {count} shipped before "
                "(a range was trimmed or ids were renamed)",
            )
            continue
        got = hashlib.sha256("\n".join(ids[:count]).encode()).hexdigest()
        if got != want:
            err(
                "tool/generated_ids_prefix.json",
                f"{tpl}: the first {count} ids changed order or content "
                "(append-only generation is required)",
            )
    for tpl, ids in per.items():
        if tpl not in golden and ids:
            note(f"new generated template {tpl} ({len(ids)} ids): refresh "
                 "tool/generated_ids_prefix.json")


def main():
    root = find_root()
    pack_dir = root / "assets" / "question_bank"
    seed_path = root / "assets" / "syllabus_seed.json"

    if not seed_path.is_file():
        print(f"FAIL: missing {seed_path}")
        return 1
    seed = json.loads(seed_path.read_text(encoding="utf-8"))
    chapter_ids = {
        item["id"]
        for item in seed.get("items", [])
        if isinstance(item, dict) and isinstance(item.get("id"), str)
    }
    if not chapter_ids:
        err("assets/syllabus_seed.json", "no chapter item ids found")
    # The official topic inventory: a topicId outside it is a typo or a
    # private slug that no topic filter will ever show (r94 panel).
    topics_path = root / "assets" / "syllabus_topics.json"
    official_topics = set()
    if topics_path.is_file():
        inventory = json.loads(topics_path.read_text(encoding="utf-8"))
        for chapter in inventory.get("chapters", {}).values():
            if not isinstance(chapter, dict):
                continue
            for group in ("existing", "added"):
                for topic in chapter.get(group, []):
                    if isinstance(topic, dict) and isinstance(topic.get("id"), str):
                        official_topics.add(topic["id"])
        if not official_topics:
            err("assets/syllabus_topics.json", "no topic ids found")

    pack_paths = sorted(pack_dir.glob("*.json"))
    if not pack_paths:
        err("assets/question_bank", "no question packs found")

    manifest_path = pack_dir / "diagrams" / "manifest.json"
    manifest = {}
    if not manifest_path.is_file():
        err(manifest_path.relative_to(root), "missing diagram manifest")
    else:
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            err(manifest_path.relative_to(root), f"invalid JSON: {exc}")
            manifest = {}
        if not isinstance(manifest, dict):
            err(manifest_path.relative_to(root), "manifest must be an object")
            manifest = {}

    seen_ids = {}
    parent_refs = []
    option_sets = {}
    missing_tolerance = 0
    total = 0
    for pack_path in pack_paths:
        rel = pack_path.relative_to(root)
        try:
            pack = json.loads(pack_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            err(rel, f"invalid JSON: {exc}")
            continue
        questions = pack.get("questions") if isinstance(pack, dict) else None
        if not isinstance(questions, list):
            err(rel, 'missing "questions" array')
            continue

        seen_content = {}
        for index, question in enumerate(questions):
            where = f"{rel}[{index}]"
            total += 1
            if not isinstance(question, dict):
                err(where, "entry is not an object")
                continue

            qid = question.get("id")
            if not isinstance(qid, str) or not qid.strip():
                err(where, 'missing or empty "id"')
                continue
            where = f"{rel}[{index}] {qid}"

            if qid in seen_ids:
                err(where, f"duplicate id (also in {seen_ids[qid]})")
            else:
                seen_ids[qid] = rel

            parent = question.get("parentId")
            if parent is not None:
                if not isinstance(parent, str) or not parent.strip():
                    err(where, "parentId must be a non-empty string")
                else:
                    parent_refs.append((where, parent))

            for key in ("chapterId", "subject", "type", "exam", "stemJson"):
                if key not in question:
                    err(where, f'missing "{key}"')

            chapter = question.get("chapterId")
            if not isinstance(chapter, str) or chapter not in chapter_ids:
                err(where, f"chapterId {chapter!r} is not in the syllabus seed")

            topic = question.get("topicId")
            if (
                official_topics
                and isinstance(topic, str)
                and topic
                and topic not in official_topics
            ):
                err(where, f"topicId {topic!r} is not in the official inventory")

            exam = question.get("exam")
            qtype = question.get("type")
            if qtype not in KNOWN_TYPES:
                err(where, f"unknown type {qtype!r}")
            # Optional: the named format (see docs/question-formats.md). The
            # app's parser rejects an unknown code and a mechanism that does
            # not fit the stored type; this catches a typo before a build.
            format_code = question.get("formatCode")
            if format_code is not None:
                if not isinstance(format_code, str) or not re.match(
                    r"^[A-Z][A-Z0-9_]*$", format_code
                ):
                    err(
                        where,
                        f"formatCode {format_code!r} must be an UPPER_SNAKE code",
                    )
                elif format_code in KNOWN_TYPES and format_code != qtype:
                    err(
                        where,
                        f"formatCode {format_code!r} contradicts type {qtype!r}",
                    )
            elif exam in EXAM_TYPE_CODES and qtype not in EXAM_TYPE_CODES[exam]:
                pair = f"{exam} {qtype}"
                exam_type_mismatch[pair] = exam_type_mismatch.get(pair, 0) + 1

            difficulty = question.get("difficulty")
            if (
                not isinstance(difficulty, int)
                or isinstance(difficulty, bool)
                or not 1 <= difficulty <= 5
            ):
                err(where, "difficulty must be an integer 1..5")

            if exam not in EXAM_MASK_BITS:
                err(where, f"unknown exam {exam!r}")
            exam_mask = question.get("examMask")
            if not isinstance(exam_mask, int) or isinstance(exam_mask, bool):
                err(where, "missing or non-integer examMask")
            elif exam in EXAM_MASK_BITS:
                # The single definition lives in lib/core/question/question.dart
                # (jeeMainExamMask/jeeAdvancedExamMask/neetExamMask). A mask
                # that does not contain the question's own exam would drop it
                # from a future exam filter, and unknown bits mean the author
                # used a different convention (r94 panel).
                known_mask = 0
                for bit in EXAM_MASK_BITS.values():
                    known_mask |= bit
                if not exam_mask & EXAM_MASK_BITS[exam]:
                    err(
                        where,
                        f"examMask {exam_mask} does not contain the bit for "
                        f"{exam} ({EXAM_MASK_BITS[exam]})",
                    )
                if exam_mask & ~known_mask:
                    err(where, f"examMask {exam_mask} has undefined bits")
            source = question.get("source")
            if not isinstance(source, str) or not source.strip():
                err(where, "missing or empty source")

            stem = question.get("stemJson")
            if (
                not isinstance(stem, dict)
                or not isinstance(stem.get("text"), str)
                or not stem["text"].strip()
            ):
                err(where, "missing stem text")
            elif isinstance(stem.get("image"), str):
                image = stem["image"]
                if not (root / image).is_file():
                    err(where, f"diagram {image!r} is not in the bundle")
                if Path(image).name not in manifest:
                    err(where, f"diagram {image!r} has no manifest entry")

            options = question.get("optionsJson") or []
            if not isinstance(options, list):
                err(where, "optionsJson is not a list")
                options = []
            option_keys = set()
            seen_option_text = {}
            for option in options:
                if (
                    not isinstance(option, dict)
                    or not isinstance(option.get("key"), str)
                    or not isinstance(option.get("text"), str)
                ):
                    err(where, "bad option")
                    continue
                if option["key"] in option_keys:
                    err(where, f"duplicate option key {option['key']!r}")
                option_keys.add(option["key"])
                text = option["text"]
                if text in seen_option_text:
                    err(
                        where,
                        f"option {option['key']!r} repeats the text of "
                        f"option {seen_option_text[text]!r}",
                    )
                else:
                    seen_option_text[text] = option["key"]

            if qtype == "MCQ_SINGLE" and (
                len(options) != 4 or option_keys != {"A", "B", "C", "D"}
            ):
                err(where, "MCQ_SINGLE needs exactly 4 options keyed A, B, C, D")

            explanation = question.get("explanation")
            if not isinstance(explanation, str) or not explanation.strip():
                err(where, "missing or empty explanation")
            solution = question.get("solutionJson")
            steps = solution.get("steps") if isinstance(solution, dict) else None
            valid_steps = (
                [step for step in steps if isinstance(step, str) and step.strip()]
                if isinstance(steps, list)
                else []
            )
            if not valid_steps:
                err(where, "missing solution step")

            # Same rule as the authored-pack Flutter test: a repeated stem is
            # only a duplicate when the options match too (boilerplate stems
            # like "Select ALL the correct statements:" collide otherwise).
            if isinstance(stem, dict) and isinstance(stem.get("text"), str):
                option_texts = [
                    option["text"]
                    for option in options
                    if isinstance(option, dict)
                    and isinstance(option.get("text"), str)
                ]
                canonical = " ".join(
                    "|".join([stem["text"], *option_texts]).lower().split()
                )
                first = seen_content.get(canonical)
                if first is not None:
                    err(where, f"duplicate stem+options (first: {first})")
                else:
                    seen_content[canonical] = qid

            if options:
                signature = tuple(
                    (option["key"], option["text"])
                    for option in options
                    if isinstance(option, dict)
                    and isinstance(option.get("key"), str)
                    and isinstance(option.get("text"), str)
                )
                if signature:
                    option_sets.setdefault(signature, []).append((qid, qtype))

            answer = question.get("answerJson")
            if not isinstance(answer, dict):
                err(where, "missing answerJson")
                continue

            if qtype in OPTION_TYPES:
                correct = answer.get("correct")
                if isinstance(correct, str):
                    keys = [correct]
                elif isinstance(correct, list):
                    keys = correct
                else:
                    keys = []
                if not keys:
                    err(where, "option answer needs correct key(s)")
                for key in keys:
                    if key not in option_keys:
                        err(where, f"answer key {key!r} is not an option")
                if qtype in ("MCQ_SINGLE", "PARAGRAPH") and len(keys) != 1:
                    err(where, f"{qtype} needs exactly one correct key")
                if qtype == "MCQ_MULTI" and len(keys) < 2:
                    err(where, "MCQ_MULTI needs at least two correct keys")
                if len(options) < 2:
                    err(where, f"{qtype} needs at least 2 options")

            elif qtype in NUMERIC_TYPES:
                value = answer.get("value")
                if not is_number(value):
                    err(where, f"numeric answer needs a number, got {value!r}")
                elif qtype == "NUM_INT" and float(value) != int(value):
                    err(where, f"NUM_INT value {value!r} is not an integer")
                tolerance = answer.get("tolerance")
                if tolerance is None:
                    # The app parser (NumericAnswer) defaults a missing one to 0.
                    missing_tolerance += 1
                elif (
                    not is_number(tolerance)
                    or not math.isfinite(tolerance)
                    or tolerance < 0
                ):
                    err(
                        where,
                        f"tolerance must be a finite number >= 0, got {tolerance!r}",
                    )

            elif qtype == "MATRIX_MATCH":
                mapping = answer.get("mapping")
                if not isinstance(mapping, dict) or not mapping:
                    err(where, "matrix answer needs a non-empty mapping")
                elif any(not isinstance(v, list) for v in mapping.values()):
                    err(where, "matrix mapping values must be lists")

            elif qtype == "STATEMENT_GRID":
                marks = answer.get("marks")
                keys = {o.get("key") for o in options if isinstance(o, dict)}
                if not isinstance(marks, dict) or not marks:
                    err(where, "statement grid needs a marks map")
                elif any(not isinstance(v, bool) for v in marks.values()):
                    err(where, "statement marks must be booleans")
                elif not set(marks) <= keys:
                    err(where, "statement mark key is not an option")

            elif qtype == "TEXT":
                accepted = answer.get("accepted")
                if (
                    not isinstance(accepted, list)
                    or not accepted
                    or any(
                        not isinstance(a, str) or not a.strip()
                        for a in accepted
                    )
                ):
                    err(where, "text answer needs accepted strings")

            elif qtype == "ORDERING":
                order = answer.get("order")
                keys = [o.get("key") for o in options if isinstance(o, dict)]
                if not isinstance(order, list) or not order:
                    err(where, "ordering answer needs an order list")
                elif sorted(order) != sorted(keys):
                    err(
                        where,
                        "order must place every option exactly once",
                    )

    # The manifest is the figure index: an entry without a file means a stale
    # index (or a deleted diagram), which the app would fail to render.
    for name in sorted(manifest):
        if not (pack_dir / "diagrams" / name).is_file():
            err(
                manifest_path.relative_to(root),
                f"entry {name!r} has no file on disk",
            )

    # Shared option sets are reported, not failed: assertion-reason questions
    # use one fixed template by design and coincidences across distinct stems
    # are legitimate. An exact stem+options repeat is already an error above.
    shared = [group for group in option_sets.values() if len(group) > 1]
    templates = [
        group
        for group in shared
        if all(qtype == "ASSERTION_REASON" for _, qtype in group)
    ]
    if templates:
        note(
            f"{sum(len(group) for group in templates)} ASSERTION_REASON "
            f"questions share {len(templates)} standard option templates "
            "(expected)"
        )
    for group in shared:
        if group not in templates:
            note("shared option set: " + ", ".join(qid for qid, _ in group))
    for where, parent in parent_refs:
        if parent not in seen_ids:
            err(where, f"parentId {parent!r} does not resolve to a question")
    if missing_tolerance:
        note(
            f"{missing_tolerance} NUM_* answers omit tolerance "
            "(the app defaults it to 0)"
        )
    if exam_type_mismatch:
        note(
            "exam tag vs type (the app's exam chip hides these): "
            + ", ".join(
                f"{pair}: {count}"
                for pair, count in sorted(exam_type_mismatch.items())
            )
        )

    _check_generated_id_prefixes(root, pack_paths)

    print(
        f"packs: {len(pack_paths)}, questions: {total}, "
        f"unique ids: {len(seen_ids)}, syllabus chapters: {len(chapter_ids)}"
    )
    for message in notes:
        print(f"note: {message}")
    if errors:
        print(f"FAIL: {len(errors)} error(s)")
        for message in errors[:50]:
            print(" -", message)
        if len(errors) > 50:
            print(f" ... and {len(errors) - 50} more")
        return 1
    print("OK: all packs valid")
    return 0


if __name__ == "__main__":
    sys.exit(main())
