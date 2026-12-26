"""Check local Markdown structure and preserved review coverage without dependencies."""

import re
import sys
import unicodedata
from pathlib import Path
from urllib.parse import unquote


ROOT = Path(__file__).resolve().parents[1]


def slug(value):
    value = re.sub(r"<[^>]*>", "", value).strip().lower()
    return "".join(
        char for char in value
        if char in "-_ " or unicodedata.category(char)[0] in "LN"
    ).replace(" ", "-")


def visible_lines(text):
    fenced = False
    result = []
    for number, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("```"):
            fenced = not fenced
        elif not fenced:
            result.append((number, line))
    return result, fenced


def check():
    files = [
        path for path in ROOT.rglob("*.md")
        if not any(part in {".git", ".luarocks", "lua_modules", "graphify-out"} for part in path.parts)
    ]
    documents = {path: path.read_text(encoding="utf-8") for path in files}
    anchors = {}
    errors = []
    links = 0
    for path, text in documents.items():
        lines, unfinished = visible_lines(text)
        if unfinished:
            errors.append(f"{path.name}: unclosed fence")
        counts = {}
        anchors[path] = set()
        width = None
        for number, line in lines:
            heading = re.match(r"^#{1,6}\s+(.+?)\s*#*$", line)
            if heading:
                base = slug(heading.group(1))
                count = counts.get(base, 0)
                counts[base] = count + 1
                anchors[path].add(base if count == 0 else f"{base}-{count}")
            if line.startswith("|"):
                cleaned = re.sub(r"`[^`]*`", "CODE", line)
                actual = len(re.split(r"(?<!\\)\|", cleaned)) - 2
                if width is not None and actual != width:
                    errors.append(f"{path.name}:{number}: inconsistent table width")
                width = actual
            else:
                width = None
    for path, text in documents.items():
        for number, line in visible_lines(text)[0]:
            for target in re.findall(r"(?<!!)\[[^\]]+\]\(([^)]+)\)", line):
                target = unquote(target.strip("<>"))
                if re.match(r"^[A-Za-z][A-Za-z0-9+.-]*:", target):
                    continue
                name, _, fragment = target.partition("#")
                destination = (path.parent / name).resolve() if name else path
                links += 1
                if not destination.exists():
                    errors.append(f"{path.name}:{number}: missing {target}")
                elif fragment and fragment not in anchors.get(destination, set()):
                    errors.append(f"{path.name}:{number}: missing anchor {target}")
        if any(line.rstrip() != line for line in text.splitlines()):
            errors.append(f"{path.name}: trailing whitespace")
        if path.read_bytes().startswith(b"\xef\xbb\xbf"):
            errors.append(f"{path.name}: UTF-8 BOM")
    audit = documents[ROOT / "IMPROVEMENT_AUDIT.md"]
    prompts = list(map(int, re.findall(r"^(\d+)\.\s+\*\*\[P[12]\]", audit, re.M)))
    if prompts != list(range(1, 201)):
        errors.append("Audit prompts must remain exactly ordered 1-200")
    closure = []
    for first, last in re.findall(r"^\|\s*\*\*(\d+)(?:[–-](\d+))?\*\*", audit, re.M):
        closure.extend(range(int(first), int(last or first) + 1))
    if closure != list(range(1, 201)):
        errors.append("Audit closure must cover each original ID exactly once")
    risks = documents[ROOT / "docs" / "RiskResolutionPlan.md"]
    entries = re.split(r"^### (R\d{3}) - (.+)$", risks, flags=re.M)
    if entries[1::3] != [f"R{number:03}" for number in range(1, 101)]:
        errors.append("Risk headings must remain exactly ordered R001-R100")
    for identity, body in zip(entries[1::3], entries[3::3]):
        for marker in ("Disposition / gate", "Decision", "Acceptance", "Canonical"):
            if body.count(f"**{marker}:**") != 1:
                errors.append(f"{identity}: expected one {marker}")
    for filename, prefix, count in (
        ("ClusterRecovery.md", "C", 40), ("Testing.md", "L", 20),
        ("Testing.md", "X", 12),
    ):
        labels = re.findall(
            rf"^\|\s*({prefix}\d{{2}})\s*\|",
            documents[ROOT / "docs" / filename], re.M,
        )
        if labels != [f"{prefix}{number:02}" for number in range(1, count + 1)]:
            errors.append(f"{filename}: invalid {prefix} scenario coverage")
    for error in errors:
        print(error, file=sys.stderr)
    print(f"{len(files)} Markdown files; {links} local links; "
          f"200 audit/closure IDs; 100 risks; C40/L20/X12; {len(errors)} errors")
    return bool(errors)


if __name__ == "__main__":
    raise SystemExit(check())
