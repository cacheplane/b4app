#!/usr/bin/env python3
"""Check that every package target depends on all the package's modules it can reach.

SwiftPM recompiles a target when a module it lists as a dependency changes. A target that reaches a
module only through another one keeps its old object files, and when a type in that module changes
its layout they read it wrongly: the test process crashes, or the bundle fails to link. Package.swift
adds everything beneath each target, and this fails when that is lost, or when a source file imports
one of the package's modules that is not beneath its target at all.
"""
import argparse
import json
import pathlib
import re
import subprocess
import sys

IMPORT = re.compile(
    r"^[ \t]*(?:@\w+(?:\([^)\n]*\))?[ \t]+|(?:public|package|internal|fileprivate|private)[ \t]+)*"
    r"import[ \t]+(?:(?:struct|class|enum|protocol|typealias|func|let|var|actor)[ \t]+)?(\w+)", re.M)


def declared(manifest):
    """Each target's dependencies on the package's own targets, from `swift package dump-package`."""
    names = {target["name"] for target in manifest["targets"]}
    found = {}
    for target in manifest["targets"]:
        own = set()
        for dependency in target["dependencies"]:
            for kind in ("byName", "target"):
                if kind in dependency and dependency[kind][0] in names:
                    own.add(dependency[kind][0])
        found[target["name"]] = own
    return found


def beneath(name, graph):
    """Every target `name` reaches."""
    found, following = set(), [name]
    while following:
        for below in graph[following.pop()] - found:
            found.add(below)
            following.append(below)
    return found


def imports(text):
    """The modules a source file imports."""
    return set(IMPORT.findall(text))


def problems(graph, imported):
    """What is missing, one line each. `imported` holds the modules each target's sources import."""
    lines = []
    for name in sorted(graph):
        reached = beneath(name, graph)
        for missing in sorted(reached - graph[name]):
            lines.append(f"{name} reaches {missing} but does not depend on it")
        for missing in sorted((imported.get(name, set()) & graph.keys()) - reached - {name}):
            lines.append(f"{name} imports {missing}, which is not beneath it: add the dependency")
    return lines


def folder(target):
    """Where a target's sources are, as SwiftPM looks for them."""
    return target.get("path") or f"{'Tests' if target['type'] == 'test' else 'Sources'}/{target['name']}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=".", help="the package (default: the current directory)")
    root = pathlib.Path(parser.parse_args().root)
    manifest = json.loads(subprocess.run(["swift", "package", "dump-package"], cwd=root, check=True,
                                         capture_output=True, text=True).stdout)
    imported = {}
    for target in manifest["targets"]:
        files = list((root / folder(target)).rglob("*.swift"))
        if not files:
            sys.exit(f"check_target_dependencies: no sources for {target['name']} in {folder(target)}")
        imported[target["name"]] = set().union(*(imports(file.read_text()) for file in files))
    found = problems(declared(manifest), imported)
    for line in found:
        print(f"check_target_dependencies: {line}", file=sys.stderr)
    if found:
        sys.exit(1)
    print(f"check_target_dependencies: {len(imported)} targets depend on everything they reach")


if __name__ == "__main__":
    main()
