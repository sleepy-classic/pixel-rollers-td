#!/usr/bin/env python3
"""
build.py — assemble PixelRollersTD.rbxlx from good.rbxlx + src/

The baseplate file `good.rbxlx` is a real Roblox place. This script never writes
XML from scratch: it opens that file, injects the script tree from `src/`, sets
the Workspace / Lighting / StarterPlayer properties the game needs, and writes
one playable place file.

Usage:
    python3 build.py                 # build PixelRollersTD.rbxlx
    python3 build.py --check         # only verify the inputs and the script tree
    python3 build.py --out out.rbxlx --base good.rbxlx --src src

No external packages: only the Python 3 standard library.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
import uuid
import xml.etree.ElementTree as ET

DEFAULT_BASE = "good.rbxlx"
DEFAULT_OUT = "PixelRollersTD.rbxlx"
DEFAULT_SRC = "src"

# src/<folder>/...  ->  (service class in the place, optional child container)
SERVICE_MAP = {
    "ReplicatedStorage": ("ReplicatedStorage", None),
    "ServerScriptService": ("ServerScriptService", None),
    "ServerStorage": ("ServerStorage", None),
    "StarterPlayerScripts": ("StarterPlayer", "StarterPlayerScripts"),
    "StarterCharacterScripts": ("StarterPlayer", "StarterCharacterScripts"),
    "StarterGui": ("StarterGui", None),
}

# Lighting values the game ships with. Bright, warm, pixel-friendly.
LIGHTING = {
    "Brightness": ("float", "2.4"),
    "TimeOfDay": ("string", "15:30:00"),
    "Ambient": ("color3", (0.235, 0.235, 0.278)),
    "OutdoorAmbient": ("color3", (0.373, 0.376, 0.451)),
    "FogColor": ("color3", (0.749, 0.784, 0.878)),
    "FogStart": ("float", "400"),
    "FogEnd": ("float", "2600"),
    "EnvironmentDiffuseScale": ("float", "0.45"),
    "EnvironmentSpecularScale": ("float", "0.6"),
    "GlobalShadows": ("bool", "true"),
    "ShadowSoftness": ("float", "0.15"),
    "ExposureCompensation": ("float", "0.1"),
    "Technology": ("token", "3"),  # Future
}

WORKSPACE = {
    "Gravity": ("float", "196.199997"),
    "FallenPartsDestroyHeight": ("float", "-300"),
    "StreamingEnabled": ("bool", "false"),
}

STARTER_PLAYER = {
    "CharacterWalkSpeed": ("float", "0"),
    "EnableMouseLockOption": ("bool", "false"),
    "CameraMinZoomDistance": ("float", "6"),
    "CameraMaxZoomDistance": ("float", "140"),
}

# Player spawn sits outside every map slot so the frozen avatar never blocks a
# build pad. All three maps live in the +X / +Z area of the baseplate.
SPAWN_POSITION = (0.0, 1.0, -980.0)

SCRIPT_SUFFIXES = (
    (".server.lua", "Script"),
    (".client.lua", "LocalScript"),
    (".lua", "ModuleScript"),
)


# --------------------------------------------------------------------------- #
# XML helpers
# --------------------------------------------------------------------------- #
def local_name(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def find_service(root: ET.Element, class_name: str) -> ET.Element | None:
    for child in root:
        if local_name(child.tag) == "Item" and child.get("class") == class_name:
            return child
    return None


def child_item(parent: ET.Element, class_name: str, name: str) -> ET.Element | None:
    for child in parent:
        if local_name(child.tag) == "Item" and child.get("class") == class_name:
            props = child.find("Properties")
            if props is not None and property_text(props, "Name") == name:
                return child
    return None


def properties_of(item: ET.Element) -> ET.Element:
    props = item.find("Properties")
    if props is None:
        props = ET.SubElement(item, "Properties")
    return props


def property_text(props: ET.Element, name: str) -> str | None:
    for prop in props:
        if prop.get("name") == name:
            return prop.text or ""
    return None


def set_property(props: ET.Element, tag: str, name: str, value: str) -> None:
    """Set one property in place, keeping the baseplate's own element order."""
    for prop in props:
        if prop.get("name") == name:
            prop.text = value
            return
    prop = ET.SubElement(props, tag)
    prop.set("name", name)
    prop.text = value


def set_color(props: ET.Element, name: str, rgb: tuple[float, float, float]) -> None:
    holder = None
    for prop in props:
        if prop.get("name") == name:
            holder = prop
            break
    if holder is None:
        holder = ET.SubElement(props, "Color3")
        holder.set("name", name)
    for tag, value in zip(("R", "G", "B"), rgb):
        node = holder.find(tag)
        if node is None:
            node = ET.SubElement(holder, tag)
        node.text = repr(float(value))


def apply_settings(item: ET.Element, settings: dict) -> None:
    props = properties_of(item)
    for name, (tag, value) in settings.items():
        if tag == "color3":
            set_color(props, name, value)
        else:
            set_property(props, tag, name, value)


def new_folder(name: str) -> ET.Element:
    item = ET.Element("Item")
    item.set("class", "Folder")
    item.set("referent", "RBX" + uuid.uuid4().hex.upper())
    props = ET.SubElement(item, "Properties")
    set_property(props, "string", "Name", name)
    return item


# --------------------------------------------------------------------------- #
# Source tree
# --------------------------------------------------------------------------- #
class ScriptEntry:
    def __init__(self, path: str, name: str, class_name: str, source: str, marker: str):
        self.path = path
        self.name = name
        self.class_name = class_name
        self.source = source
        self.marker = marker


def read_scripts(src_root: str) -> list[ScriptEntry]:
    entries: list[ScriptEntry] = []
    for directory, _dirs, files in os.walk(src_root):
        for filename in sorted(files):
            if not filename.endswith(".lua"):
                continue
            path = os.path.join(directory, filename)
            class_name = None
            name = None
            for suffix, kind in SCRIPT_SUFFIXES:
                if filename.endswith(suffix):
                    class_name = kind
                    name = filename[: -len(suffix)]
                    break
            if class_name is None:
                continue
            with open(path, "r", encoding="utf-8") as handle:
                source = handle.read()
            if not source.strip():
                raise SystemExit(f"empty script: {path}")
            marker = f"__PRTD_SOURCE_{len(entries)}__"
            entries.append(ScriptEntry(path, name, class_name, source, marker))
    return entries


def build_items(service_root: str, entries: list[ScriptEntry]) -> tuple[dict[str, list[ET.Element]], int]:
    """Turn src/<service>/... into rbxlx Items, grouped per service class."""
    grouped: dict[str, list[ET.Element]] = {}
    seen = 0

    for directory, _dirs, files in os.walk(service_root):
        relative = os.path.relpath(directory, service_root)
        parts = [] if relative == "." else relative.split(os.sep)
        if not parts:
            continue
        top = parts[0]
        if top not in SERVICE_MAP:
            print(f"  note: skipping unknown src folder '{top}'")
            continue
        service_class = SERVICE_MAP[top][0]
        container_name = SERVICE_MAP[top][1]
        bucket = grouped.setdefault(service_class, [])

        # Walk the folder chain under this service, reusing created folders by
        # name so sibling files land in the same node.
        node_list = bucket
        for index, part in enumerate(parts[1:], start=1):
            existing = None
            for candidate in node_list:
                if candidate.get("class") == "Folder" and property_text(properties_of(candidate), "Name") == part:
                    existing = candidate
                    break
            if existing is None:
                existing = new_folder(part)
                node_list.append(existing)
            node_list = existing

    # Second pass: place the script files (sorted for a stable output).
    for entry in entries:
        relative = os.path.relpath(entry.path, service_root)
        parts = relative.split(os.sep)
        top = parts[0]
        if top not in SERVICE_MAP:
            continue
        service_class = SERVICE_MAP[top][0]
        bucket = grouped[service_class]

        node_list = bucket
        for part in parts[1:-1]:
            existing = None
            for candidate in node_list:
                if candidate.get("class") == "Folder" and property_text(properties_of(candidate), "Name") == part:
                    existing = candidate
                    break
            if existing is None:
                existing = new_folder(part)
                node_list.append(existing)
            node_list = existing

        item = ET.Element("Item")
        item.set("class", entry.class_name)
        item.set("referent", "RBX" + uuid.uuid4().hex.upper())
        props = ET.SubElement(item, "Properties")
        set_property(props, "string", "Name", entry.name)
        if entry.class_name in ("Script", "LocalScript"):
            set_property(props, "bool", "Enabled", "true")
        set_property(props, "ProtectedString", "Source", entry.marker)
        node_list.append(item)
        seen += 1

    return grouped, seen


def attach(service_item: ET.Element, items: list[ET.Element], container: str | None) -> None:
    """Insert generated items under a service, or under a child container."""
    target = service_item
    if container:
        existing = child_item(service_item, "Folder", container)
        if existing is None:
            # Service-level containers (StarterPlayerScripts) are not Folders.
            for child in service_item:
                if local_name(child.tag) == "Item" and child.get("class") == container:
                    existing = child
                    break
        if existing is None:
            existing = find_service(service_item, container)
        if existing is None:
            raise SystemExit(f"baseplate is missing container {container}")
        target = existing

    # Insert before the first child <Item>? Order does not matter to Roblox, but
    # appending keeps the baseplate's Properties block first.
    for item in items:
        target.append(item)


# --------------------------------------------------------------------------- #
# Main build
# --------------------------------------------------------------------------- #
def main() -> int:
    parser = argparse.ArgumentParser(description="Build the Pixel Rollers TD place file.")
    parser.add_argument("--base", default=DEFAULT_BASE, help="baseplate .rbxlx (input)")
    parser.add_argument("--out", default=DEFAULT_OUT, help="place file to write")
    parser.add_argument("--src", default=DEFAULT_SRC, help="Rojo-style source folder")
    parser.add_argument("--check", action="store_true", help="validate inputs without writing")
    args = parser.parse_args()

    if not os.path.isfile(args.base):
        print(f"ERROR: baseplate not found: {args.base}", file=sys.stderr)
        return 2
    if not os.path.isdir(args.src):
        print(f"ERROR: source folder not found: {args.src}", file=sys.stderr)
        return 2

    print(f"reading baseplate {args.base} ({os.path.getsize(args.base)} bytes)")
    with open(args.base, "r", encoding="utf-8") as handle:
        base_text = handle.read()

    try:
        tree = ET.parse(args.base)
    except ET.ParseError as error:
        print(f"ERROR: baseplate is not valid XML: {error}", file=sys.stderr)
        return 2

    root = tree.getroot()
    if local_name(root.tag) != "roblox":
        print("ERROR: baseplate root is not <roblox>", file=sys.stderr)
        return 2

    entries = read_scripts(args.src)
    if not entries:
        print("ERROR: no Lua scripts found under " + args.src, file=sys.stderr)
        return 2

    grouped, placed = build_items(args.src, entries)
    total_source = sum(len(entry.source) for entry in entries)
    print(f"found {len(entries)} scripts ({total_source} bytes of Luau)")

    # Attach to the services that already exist in the baseplate.
    for service_class, items in grouped.items():
        service_item = find_service(root, service_class)
        if service_item is None:
            print(f"ERROR: baseplate has no {service_class}", file=sys.stderr)
            return 2
        container = None
        for name, (cls, child) in SERVICE_MAP.items():
            if cls == service_class:
                container = child
                break
        attach(service_item, items, container)
        print(f"  {service_class}: {len(items)} item(s)")

    # ----------------------------------------------------------- properties --
    lighting = find_service(root, "Lighting")
    if lighting is None:
        print("ERROR: baseplate has no Lighting", file=sys.stderr)
        return 2
    apply_settings(lighting, LIGHTING)

    workspace = find_service(root, "Workspace")
    if workspace is not None:
        apply_settings(workspace, WORKSPACE)

    starter_player = find_service(root, "StarterPlayer")
    if starter_player is not None:
        apply_settings(starter_player, STARTER_PLAYER)

    # Move the spawn outside every map slot.
    for child in list(workspace) if workspace is not None else []:
        if local_name(child.tag) == "Item" and child.get("class") == "SpawnLocation":
            props = properties_of(child)
            for prop in props:
                if prop.get("name") == "CFrame":
                    for tag, value in zip(("X", "Y", "Z"), SPAWN_POSITION):
                        node = prop.find(tag)
                        if node is None:
                            node = ET.SubElement(prop, tag)
                        node.text = repr(float(value))

    # A RootPart anchor for maps + effects that the server builds at runtime.
    if workspace is not None and find_service(workspace, "Folder") is None:
        folder = new_folder("PixelRollersTD_Maps")
        workspace.append(folder)

    # ------------------------------------------------------------- serialize --
    try:
        ET.indent(tree, space="\t")
    except AttributeError:
        pass  # Python < 3.9 still produces valid (compact) XML

    serialized = ET.tostring(root, encoding="unicode")

    # Keep the baseplate's exact <roblox ...> header (ET would rewrite the
    # schema attribute names with an ns0: prefix).
    header_match = re.match(r"\s*<roblox[^>]*>", base_text)
    generated_end = serialized.find(">")
    if header_match and generated_end != -1:
        serialized = header_match.group(0).strip() + serialized[generated_end + 1 :]

    # Put each Luau source back as CDATA so the file stays readable and every
    # quote / angle bracket in the code is safe.
    for entry in entries:
        placeholder = f'<ProtectedString name="Source">{entry.marker}</ProtectedString>'
        if placeholder not in serialized:
            print(f"ERROR: could not inject source for {entry.path}", file=sys.stderr)
            return 3
        cdata = "<![CDATA[" + entry.source.replace("]]>", "]]]]><![CDATA[>") + "]]>"
        serialized = serialized.replace(placeholder, '<ProtectedString name="Source">' + cdata + "</ProtectedString>")

    output = '<?xml version="1.0" encoding="utf-8"?>\n' + serialized + "\n"

    # ------------------------------------------------------------- validate --
    try:
        parsed = ET.fromstring(output.encode("utf-8"))
    except ET.ParseError as error:
        print(f"ERROR: output is not valid XML: {error}", file=sys.stderr)
        return 3

    script_count = 0
    source_bytes = 0
    for item in parsed.iter():
        if local_name(item.tag) != "Item":
            continue
        if item.get("class") not in ("Script", "LocalScript", "ModuleScript"):
            continue
        props = item.find("Properties")
        source = property_text(props, "Source") if props is not None else None
        if not source:
            print(f"ERROR: script without source: {property_text(props, 'Name')}", file=sys.stderr)
            return 3
        script_count += 1
        source_bytes += len(source)

    if script_count != len(entries):
        print(f"ERROR: expected {len(entries)} scripts, found {script_count}", file=sys.stderr)
        return 3

    if args.check:
        print(f"check ok: {script_count} scripts, {source_bytes} bytes of source")
        return 0

    with open(args.out, "w", encoding="utf-8") as handle:
        handle.write(output)

    size = os.path.getsize(args.out)
    print("")
    print(f"wrote {args.out}")
    print(f"  size        : {size} bytes")
    print(f"  scripts     : {script_count}")
    print(f"  source      : {source_bytes} bytes of Luau")
    print(f"  services    : {', '.join(sorted(grouped.keys()))}")
    if size < 40000:
        print("ERROR: output looks too small to be a real place file", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
