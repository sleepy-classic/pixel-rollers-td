#!/usr/bin/env python3
"""
build.py - build PixelRollersTD.rbxlx with Rojo.

This is a thin wrapper around `rojo build`. Rojo writes the place file, so the
output is a real Roblox place. Nothing here writes XML by hand.

Usage:
    python3 build.py                  # build PixelRollersTD.rbxlx and .rbxl
    python3 build.py --check          # build to a temp file and verify only
    python3 build.py --out out.rbxlx  # write somewhere else

Needs `tools/rojo` (Rojo 7.7.1, Linux x86_64) or `rojo` on PATH.
The project that maps src/ to services is default.project.json.
"""

from __future__ import annotations

import argparse
import os
import stat
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

PROJECT = "default.project.json"
OUT_XML = "PixelRollersTD.rbxlx"
OUT_BIN = "PixelRollersTD.rbxl"
SRC = "src"
ROJO_VERSION = "7.7.1"

SERVICES = (
    "Workspace",
    "Lighting",
    "ReplicatedStorage",
    "ServerScriptService",
    "ServerStorage",
    "StarterPlayer",
    "StarterGui",
)

SCRIPT_CLASSES = ("Script", "LocalScript", "ModuleScript")

# File suffix in src/ -> Roblox script class.
SUFFIXES = (
    (".server.lua", "Script"),
    (".client.lua", "LocalScript"),
    (".lua", "ModuleScript"),
)

# Folder name in src/ -> service class in the place.
SERVICE_FOLDERS = {
    "ReplicatedStorage": "ReplicatedStorage",
    "ServerScriptService": "ServerScriptService",
    "ServerStorage": "ServerStorage",
    "StarterPlayerScripts": "StarterPlayer",
    "StarterGui": "StarterGui",
}


# --------------------------------------------------------------------------- #
# Rojo
# --------------------------------------------------------------------------- #
def find_rojo(explicit: str | None) -> str:
    candidates = []
    if explicit:
        candidates.append(explicit)
    candidates.append(os.path.join("tools", "rojo"))
    candidates.append(os.path.expanduser("~/.local/bin/rojo"))
    for candidate in candidates:
        if os.path.isfile(candidate):
            mode = os.stat(candidate).st_mode
            if not mode & stat.S_IXUSR:
                os.chmod(candidate, mode | stat.S_IXUSR)
            return candidate
    found = os.environ.get("ROJO")
    if found and os.path.isfile(found):
        return found
    print(
        "ERROR: rojo not found. Put the Rojo binary at tools/rojo, or run:\n"
        "  curl -L -o /tmp/rojo.zip https://github.com/rojo-rbx/rojo/releases/download/"
        f"v{ROJO_VERSION}/rojo-{ROJO_VERSION}-linux-x86_64.zip\n"
        "  unzip -o /tmp/rojo.zip -d tools && chmod +x tools/rojo",
        file=sys.stderr,
    )
    raise SystemExit(2)


def rojo_build(rojo: str, project: str, output: str) -> None:
    if os.path.exists(output):
        os.remove(output)
    command = [rojo, "build", project, "-o", output]
    print("$ " + " ".join(command))
    result = subprocess.run(command)
    if result.returncode != 0:
        print(f"ERROR: rojo build failed with exit code {result.returncode}", file=sys.stderr)
        raise SystemExit(3)
    if not os.path.isfile(output):
        print("ERROR: rojo did not write " + output, file=sys.stderr)
        raise SystemExit(3)


# --------------------------------------------------------------------------- #
# Read the source tree and the place that Rojo wrote
# --------------------------------------------------------------------------- #
def local_name(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def child_items(parent: ET.Element) -> list[ET.Element]:
    found = []
    for child in parent:
        tag = getattr(child, "tag", None)
        if isinstance(tag, str) and local_name(tag) == "Item":
            found.append(child)
    return found


def prop_text(item: ET.Element, name: str) -> str | None:
    props = item.find("Properties")
    if props is None:
        return None
    for prop in props:
        if prop.get("name") == name:
            return "".join((child.text or "") for child in prop) if len(prop) else (prop.text or "")
    return None


def expected_scripts(src_root: str) -> dict[tuple[str, str], tuple[str, str]]:
    """(service, path inside service) -> (script class, exact source text)."""
    table: dict[tuple[str, str], tuple[str, str]] = {}
    for directory, _dirs, files in os.walk(src_root):
        for filename in files:
            if not filename.endswith(".lua"):
                continue
            relative = os.path.relpath(os.path.join(directory, filename), src_root).split(os.sep)
            service = SERVICE_FOLDERS.get(relative[0])
            if service is None:
                continue
            class_name = None
            name = None
            for suffix, kind in SUFFIXES:
                if filename.endswith(suffix):
                    class_name = kind
                    name = filename[: -len(suffix)]
                    break
            if class_name is None:
                continue
            with open(os.path.join(directory, filename), "r", encoding="utf-8") as handle:
                source = handle.read()
            path = "/".join(relative[1:-1] + [name])
            table[(service, path)] = (class_name, source)
    return table


def built_scripts(path: str) -> tuple[dict[tuple[str, str], tuple[str, str]], list[str]]:
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError as error:
        print(f"ERROR: output is not valid XML: {error}", file=sys.stderr)
        raise SystemExit(4)

    if local_name(root.tag) != "roblox":
        print("ERROR: output root is not <roblox>", file=sys.stderr)
        raise SystemExit(4)

    services = [item.get("class") for item in child_items(root)]
    missing = [name for name in SERVICES if name not in services]
    if missing:
        print("ERROR: output is missing services: " + ", ".join(missing), file=sys.stderr)
        raise SystemExit(4)

    table: dict[tuple[str, str], tuple[str, str]] = {}

    def walk(item: ET.Element, service: str, trail: list[str]) -> None:
        for child in child_items(item):
            name = prop_text(child, "Name") or ""
            if child.get("class") in SCRIPT_CLASSES:
                if service not in SERVICES:
                    print("ERROR: script outside a service: " + "/".join(trail + [name]), file=sys.stderr)
                    raise SystemExit(5)
                table[(service, "/".join(trail + [name]))] = (
                    child.get("class") or "",
                    prop_text(child, "Source") or "",
                )
            walk(child, service, trail + [name])

    for service_item in child_items(root):
        service = service_item.get("class") or ""
        if service == "StarterPlayer":
            for container in child_items(service_item):
                if prop_text(container, "Name") != "StarterPlayerScripts":
                    continue
                for folder in child_items(container):
                    walk(folder, service, [prop_text(folder, "Name") or ""])
        else:
            for folder in child_items(service_item):
                walk(folder, service, [prop_text(folder, "Name") or ""])

    return table, services


def verify(path: str) -> tuple[int, int]:
    expected = expected_scripts(SRC)
    built, services = built_scripts(path)
    problems: list[str] = []

    for key, (class_name, _source) in expected.items():
        if key not in built:
            problems.append("missing script: " + "/".join(key))
            continue
        built_class, built_source = built[key]
        if built_class != class_name:
            problems.append(f"wrong class for {key[0]}/{key[1]}: {built_class}, expected {class_name}")
        if not built_source.strip():
            problems.append("empty Source: " + "/".join(key))

    for key in built:
        if key not in expected:
            problems.append("unexpected script in place: " + "/".join(key))

    if problems:
        for problem in problems[:20]:
            print("ERROR: " + problem, file=sys.stderr)
        raise SystemExit(5)

    # Compare text exactly, so a lost or mangled script can never pass.
    mismatched = [key for key, (_cls, source) in expected.items() if built[key][1] != source]
    if mismatched:
        for key in mismatched[:10]:
            print("ERROR: Source differs from the file: " + "/".join(key), file=sys.stderr)
        raise SystemExit(5)

    source_bytes = sum(len(source) for _cls, source in built.values())
    print(f"  services    : {', '.join(SERVICES)}")
    print(f"  scripts     : {len(built)} (all inside a service, all with Source)")
    print(f"  sources     : all {len(built)} match the files in {SRC}/ exactly")
    print(f"  source      : {source_bytes} bytes of Luau")
    return len(built), source_bytes


# --------------------------------------------------------------------------- #
def main() -> int:
    parser = argparse.ArgumentParser(description="Build the Pixel Rollers TD place file with Rojo.")
    parser.add_argument("--project", default=PROJECT, help="Rojo project file")
    parser.add_argument("--out", default=OUT_XML, help="place file to write (.rbxlx)")
    parser.add_argument("--bin", default=OUT_BIN, help="binary place file to write (.rbxl)")
    parser.add_argument("--rojo", default=None, help="path to the rojo binary")
    parser.add_argument("--check", action="store_true", help="build to a temp file, verify, do not write the repo output")
    args = parser.parse_args()

    if not os.path.isfile(args.project):
        print(f"ERROR: project not found: {args.project}", file=sys.stderr)
        return 2
    if not os.path.isdir(SRC):
        print(f"ERROR: source folder not found: {SRC}", file=sys.stderr)
        return 2
    if not expected_scripts(SRC):
        print(f"ERROR: no Lua scripts found under {SRC}/", file=sys.stderr)
        return 2

    rojo = find_rojo(args.rojo)
    version = subprocess.run([rojo, "--version"], capture_output=True, text=True)
    print(f"using {rojo} ({version.stdout.strip() or 'unknown version'})")

    if args.check:
        with tempfile.TemporaryDirectory() as temp:
            output = os.path.join(temp, "check.rbxlx")
            rojo_build(rojo, args.project, output)
            scripts, _bytes = verify(output)
        print(f"check ok: {scripts} scripts")
        return 0

    rojo_build(rojo, args.project, args.out)
    scripts, source_bytes = verify(args.out)
    size = os.path.getsize(args.out)

    # Also write the binary form; Studio and the upload path accept both.
    try:
        rojo_build(rojo, args.project, args.bin)
        bin_size = os.path.getsize(args.bin)
    except SystemExit:
        bin_size = 0

    print("")
    print(f"wrote {args.out} ({size} bytes)")
    if bin_size:
        print(f"wrote {args.bin} ({bin_size} bytes)")
    print(f"  scripts     : {scripts}")
    print(f"  source      : {source_bytes} bytes of Luau")
    return 0


if __name__ == "__main__":
    sys.exit(main())
