"""Add upstream notices before signing the packaged Mac app."""

import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]


def collect(checkouts, resources, root=ROOT):
    if (resources / "LICENSE").read_bytes() != (root / "LICENSE").read_bytes():
        raise ValueError("The app must contain the repository's MIT license")

    # The SwiftPM cache can also contain packages removed from the dependency graph.
    # Include the resolved set, even when a package is used only by a test target.
    pins = json.loads((root / "Package.resolved").read_text())["pins"]
    notices = resources / "Notices"
    notices.mkdir()
    (notices / "PostgreSQL.txt").write_bytes((root / "Packaging/PostgreSQL.txt").read_bytes())
    for pin in pins:
        name = pin["identity"]
        package = checkouts / name
        files = [package / f for f in ("LICENSE", "LICENSE.txt") if (package / f).is_file()]
        if not files:
            raise FileNotFoundError(f"Missing license for {name}")
        if (package / "NOTICE.txt").is_file():
            files.append(package / "NOTICE.txt")
        if name == "swift-nio":
            files.append(package / "Sources/CNIOLLHTTP/LICENSE")
        for path in files:
            if path.resolve() != checkouts.resolve() / path.relative_to(checkouts):
                raise ValueError(f"Unexpected symlink in notice path: {path}")
            dest = notices / name / path.relative_to(package)
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(path.read_bytes())


if __name__ == "__main__":
    collect(Path(sys.argv[1]), Path(sys.argv[2]))
