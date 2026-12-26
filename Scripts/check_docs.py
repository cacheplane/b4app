"""Validate decision and verification records for docs-index.sh --check."""
from collections import defaultdict
from pathlib import Path
import re
import subprocess
import sys

DATE = r"[0-9]{4}-[0-9]{2}-[0-9]{2}"
SLUG = r"[a-z0-9]+(?:-[a-z0-9]+)*"
BULLET = re.compile(r"^- \*\*(D-[0-9]{3})", re.MULTILINE)


def main_entries():
    """Read the set of names once, including any numbers already shared on main."""
    names = defaultdict(set)
    if subprocess.run(["git", "rev-parse", "--verify", "--quiet", "origin/main"],
                      stdout=subprocess.DEVNULL).returncode:
        print("docs-index: origin/main is not available here, so numbers were not checked against it "
              "(git fetch origin main)", file=sys.stderr)
        return names
    tree = subprocess.check_output(["git", "ls-tree", "-z", "--name-only", "origin/main", "docs/decisions/"])
    for path in tree.decode(errors="surrogateescape").split("\0"):
        name = path.rsplit("/", 1)[-1]
        if match := re.match(r"(D-[0-9]{3})-", name):
            names[match[1]].add(name)
    return names


def check_decisions(main):
    local = defaultdict(set)
    for path in sorted(Path("docs/decisions").iterdir()):
        name = path.name
        if name == "index.md":
            continue
        match = re.fullmatch(rf"(D-[0-9]{{3}})-{SLUG}\.md", name)
        if not match or not path.is_file():
            yield f"{name}: the file name must be D-NNN-<slug>.md, the slug lowercase a-z, 0-9 and hyphens"
            continue
        number = match[1]
        local[number].add(name)
        text = path.read_bytes().decode(errors="surrogateescape")
        if not re.fullmatch(rf"## {DATE}( \(.+\))?", text.partition("\n")[0]):
            yield f"{name}: the first line must be the dated topic heading, `## YYYY-MM-DD (topic)`"
        bullets = BULLET.findall(text)
        if len(bullets) != 1:
            yield f"{name}: holds {len(bullets)} top-level `- **D-NNN` bullets; one decision per file"
        elif not re.search(rf"^- \*\*{number}\b", text, re.MULTILINE | re.ASCII):
            yield f"{name}: its decision bullet is {bullets[0]}, not {number}"
        if main[number] and name not in main[number]:
            taken = " ".join(sorted(main[number]))
            yield f"{number} is taken on origin/main by {taken}; renumber {name} (Scripts/docs-index.sh --next)"
    for number, names in local.items():
        if len(names) > 1 and not names <= main[number]:
            yield f"{number} is used by more than one file: {' '.join(sorted(names))}"


def check_verification():
    for path in sorted(Path("docs/verification").iterdir()):
        name = path.name
        if name == "index.md":
            continue
        if not re.fullmatch(rf"{DATE}-{SLUG}\.md", name) or not path.is_file():
            yield f"{name}: the file name must be YYYY-MM-DD-<slug>.md, the slug lowercase a-z, 0-9 and hyphens"
            continue
        with path.open("rb") as record:
            heading = record.readline().decode(errors="surrogateescape")
        if not re.match(rf"## {name[:10]}: .+", heading):
            yield f"{name}: the first line must be `## {name[:10]}: <title>`"


if __name__ == "__main__":
    errors = [*check_decisions(main_entries()), *check_verification()]
    for error in errors:
        print(f"docs-index: {error}", file=sys.stderr)
    sys.exit(bool(errors))
