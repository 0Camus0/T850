#!/usr/bin/env python3
"""Check that every launcher scene list agrees with T850/scripts/scenes.json.

The shared catalog is the single source for runtime scene ids, display names
and default scene files. This check reads it, verifies its structure and that
referenced scene files exist, and compares:
  * T850/scripts/Launcher.ps1 and Launcher_Release.ps1 (cmbScene items and
    preferred scene-file suffixes for scenes 2 and 4),
  * T850/steamdeck/T850DeckLauncher.py (SCENES),
  * T850/web/scenes.json (the browser catalog lists the ids not marked
    "web": false; its ids and default scene files must match. Browser scene
    names are kept as they are there: window.t850.scene and test-firefox.mjs
    (--day-spectator) read those names).

Exit status: 0 when everything agrees, 1 otherwise.
"""
import json
import re
import sys
from pathlib import Path

SOURCE_ROOT = Path(__file__).resolve().parents[2]
REPO_ROOT = SOURCE_ROOT.parent
CATALOG = SOURCE_ROOT / "scripts" / "scenes.json"
ALLOWED_KEYS = {"id", "name", "sceneFile", "web"}


def fail(errors, message):
    errors.append(message)


def load_catalog(errors):
    try:
        data = json.loads(CATALOG.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        fail(errors, f"{CATALOG.relative_to(REPO_ROOT)}: cannot read catalog: {exc}")
        return []
    scenes = data.get("scenes") if isinstance(data, dict) else None
    if not isinstance(scenes, list) or not scenes:
        fail(errors, "scenes.json: expected a non-empty 'scenes' array")
        return []
    if set(data.keys()) != {"scenes"}:
        fail(errors, f"scenes.json: unexpected top-level keys {sorted(set(data.keys()) - {'scenes'})}")
    by_id = {}
    names = set()
    for index, scene in enumerate(scenes):
        if not isinstance(scene, dict):
            fail(errors, f"scenes.json: scene #{index} is not an object")
            continue
        extra = set(scene.keys()) - ALLOWED_KEYS
        if extra:
            fail(errors, f"scenes.json: scene #{index} has unknown keys {sorted(extra)}")
        scene_id = scene.get("id")
        name = scene.get("name")
        if not isinstance(scene_id, int) or isinstance(scene_id, bool):
            fail(errors, f"scenes.json: scene #{index} has non-integer id {scene_id!r}")
            continue
        if not isinstance(name, str) or not name.strip():
            fail(errors, f"scenes.json: scene {scene_id} has no name")
            continue
        if scene_id in by_id:
            fail(errors, f"scenes.json: duplicate scene id {scene_id}")
        if name in names:
            fail(errors, f"scenes.json: duplicate scene name '{name}'")
        by_id[scene_id] = scene
        names.add(name)
        value = scene.get("sceneFile")
        if value is not None:
            if not isinstance(value, str) or not value.startswith("Scenes/"):
                fail(errors, f"scenes.json: scene {scene_id} sceneFile must be a Scenes/... path, got {value!r}")
            elif not (SOURCE_ROOT / "Assets" / value).is_file():
                fail(errors, f"scenes.json: scene {scene_id} sceneFile is missing: T850/Assets/{value}")
        if "web" in scene and not isinstance(scene["web"], bool):
            fail(errors, f"scenes.json: scene {scene_id} 'web' must be true or false")
    expected_ids = list(range(0, 9))
    if sorted(by_id.keys()) != expected_ids:
        fail(errors, f"scenes.json: expected scene ids 0-8, found {sorted(by_id.keys())}")
    if not all(by_id.get(i) and by_id[i].get("sceneFile") for i in (2, 4)):
        fail(errors, "scenes.json: scenes 2 and 4 need default sceneFile entries")
    if by_id.get(4, {}).get("sceneFile") != "Scenes/Q3/q3dm6_mod_3_jolt.t8scene":
        fail(errors, "scenes.json: scene 4 must default to Scenes/Q3/q3dm6_mod_3_jolt.t8scene (same as Windows)")
    return [by_id[i] for i in sorted(by_id)]


def check_windows_launcher(path, scenes, errors):
    rel = path.relative_to(REPO_ROOT)
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        fail(errors, f"{rel}: cannot read: {exc}")
        return
    block = re.search(r'<ComboBox\s+Name="cmbScene">(.*?)</ComboBox>', text, re.S)
    if not block:
        fail(errors, f"{rel}: cmbScene ComboBox not found")
        return
    items = re.findall(r'<ComboBoxItem\s+Content="([^"]*)"\s+Tag="(\d+)"', block.group(1))
    found = {int(tag): content for content, tag in items}
    expected = {scene["id"]: scene["name"] for scene in scenes}
    if found != expected:
        fail(errors, f"{rel}: cmbScene list differs from scenes.json: {found} != {expected}")
    for scene in scenes:
        suffix = scene.get("sceneFile")
        if not suffix or scene["id"] not in (2, 4):
            continue
        windows_suffix = suffix[len("Scenes/"):].replace("/", "\\")
        pattern = r'"' + str(scene["id"]) + r'"\s*\{\s*return\s+"' + re.escape(windows_suffix) + r'"\s*\}'
        if not re.search(pattern, text):
            fail(errors, f"{rel}: preferred scene file for scene {scene['id']} should be {windows_suffix!r}")


def check_deck_launcher(path, scenes, errors):
    rel = path.relative_to(REPO_ROOT)
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        fail(errors, f"{rel}: cannot read: {exc}")
        return
    block = re.search(r"SCENES\s*=\s*\[(.*?)\]", text, re.S)
    if not block:
        fail(errors, f"{rel}: SCENES list not found")
        return
    entries = re.findall(r'\("([^"]+)",\s*(\d+)\)', block.group(1))
    found = {int(tag): label for label, tag in entries}
    expected = {scene["id"]: scene["name"] for scene in scenes}
    if found != expected:
        fail(errors, f"{rel}: SCENES differs from scenes.json: {found} != {expected}")


def check_web_catalog(path, scenes, errors):
    rel = path.relative_to(REPO_ROOT)
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        fail(errors, f"{rel}: cannot read catalog: {exc}")
        return
    entries = data.get("scenes") if isinstance(data, dict) else None
    if not isinstance(entries, list):
        fail(errors, f"{rel}: expected a 'scenes' array")
        return
    expected = {scene["id"]: scene for scene in scenes if scene.get("web", True)}
    found = {}
    for entry in entries:
        if not isinstance(entry, dict) or "id" not in entry:
            fail(errors, f"{rel}: malformed scene entry {entry!r}")
            continue
        found[entry["id"]] = entry
    if sorted(found.keys()) != sorted(expected.keys()):
        fail(errors, f"{rel}: scene ids differ from scenes.json (web:false scenes excluded): {sorted(found.keys())} != {sorted(expected.keys())}")
    for scene_id, scene in expected.items():
        entry = found.get(scene_id)
        if not entry:
            continue
        if not isinstance(entry.get("name"), str) or not entry["name"].strip():
            fail(errors, f"{rel}: scene {scene_id} has no name")
        want_file = scene.get("sceneFile")
        if want_file and entry.get("sceneFile") != want_file:
            fail(errors, f"{rel}: scene {scene_id} sceneFile {entry.get('sceneFile')!r} != {want_file!r}")
    default_scene = data.get("defaultScene")
    if default_scene not in expected:
        fail(errors, f"{rel}: defaultScene {default_scene!r} is not in the browser catalog")


def main():
    errors = []
    scenes = load_catalog(errors)
    if not scenes:
        for message in errors:
            print(f"FAIL {message}", file=sys.stderr)
        return 1
    check_windows_launcher(SOURCE_ROOT / "scripts" / "Launcher.ps1", scenes, errors)
    check_windows_launcher(SOURCE_ROOT / "scripts" / "Launcher_Release.ps1", scenes, errors)
    check_deck_launcher(SOURCE_ROOT / "steamdeck" / "T850DeckLauncher.py", scenes, errors)
    check_web_catalog(SOURCE_ROOT / "web" / "scenes.json", scenes, errors)
    if errors:
        for message in errors:
            print(f"FAIL {message}", file=sys.stderr)
        return 1
    print(f"PASS scene catalog: {len(scenes)} scenes agree across Windows, Steam Deck, macOS and web catalogs")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
