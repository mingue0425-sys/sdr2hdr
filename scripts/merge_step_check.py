#!/usr/bin/env python3
"""Helpers for scripts/merge-step-check.sh (run with python3 -I).

Subcommands:
  normalize SRC_DIR DEST_DIR [--strip TEXT]...
      Copy every *.json / *.jsonl under SRC_DIR to DEST_DIR with the volatile
      fields removed (generatedAt, sourceHash, gitCommit, gitTree, at any depth)
      and each --strip TEXT (an output directory path) replaced by "OUT".
      Keys are sorted; numbers keep their exact value (Python float repr round-
      trips every double, so a one-bit score change still shows).
      Prints "<sha256>  <relative path>" for each file, sorted by path.
  compare-lists BASE_LIST NEW_LIST
      Compare two "<sha256>  <name>" lists. Prints one line per difference and a
      last line "same N/M" (M = names in the baseline). Exit 1 on any difference.
  json-diff BASE_FILE NEW_FILE
      Print the first few paths where two normalized JSON/JSONL files differ.
  defaults REPO
      Check that the switches of features merged "off" still default to off in
      Sources/HDRCore/HDRConfiguration.swift, and that no production source sets
      them to another literal value. Prints one line per switch and a last line
      "defaults ok N" or "defaults FAIL ...". Exit 1 on failure.
"""

import hashlib
import json
import os
import re
import sys

VOLATILE_KEYS = {"generatedAt", "sourceHash", "gitCommit", "gitTree"}

# Switches whose default must stay "off" so that merged features do not change
# output. Only the ones present in the tree are checked (they arrive by step).
OFF_SWITCHES = {
    "sdrDequantizeStrength": 0.0,
    "sceneStatisticsGridWidth": 16.0,
    "sdrDeblockStrength": 0.0,
    "highlightRecovery": 0.0,
}

# Production code (what the player and Tune scoring run). HDRSample and
# HDRBenchmark set the switches on purpose for studies, so they are not here.
PRODUCTION_DIRS = ("Sources/HDRCore", "Sources/HDRPlayer", "Sources/HDRCalibration")


def strip_volatile(value):
    if isinstance(value, dict):
        return {k: strip_volatile(v) for k, v in value.items() if k not in VOLATILE_KEYS}
    if isinstance(value, list):
        return [strip_volatile(v) for v in value]
    return value


def replace_text(value, strips):
    if isinstance(value, str):
        for text in strips:
            value = value.replace(text, "OUT")
        return value
    if isinstance(value, dict):
        return {replace_text(k, strips): replace_text(v, strips) for k, v in value.items()}
    if isinstance(value, list):
        return [replace_text(v, strips) for v in value]
    return value


def canonical(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, indent=1, allow_nan=True)


def normalize_text(text, is_lines, strips):
    if is_lines:
        out = []
        for line in text.split("\n"):
            if not line.strip():
                continue
            value = replace_text(strip_volatile(json.loads(line)), strips)
            out.append(json.dumps(value, sort_keys=True, ensure_ascii=False, allow_nan=True))
        return "\n".join(out) + "\n"
    return canonical(replace_text(strip_volatile(json.loads(text)), strips)) + "\n"


def json_files(directory):
    found = []
    for current, dirs, names in os.walk(directory):
        dirs.sort()
        for name in sorted(names):
            if name.endswith((".json", ".jsonl")):
                found.append(os.path.relpath(os.path.join(current, name), directory))
    return sorted(found)


def cmd_normalize(args):
    src, dest = args[0], args[1]
    strips = []
    rest = args[2:]
    while rest:
        if rest[0] != "--strip" or len(rest) < 2:
            sys.exit("normalize: expected --strip TEXT")
        strips.append(rest[1])
        rest = rest[2:]
    # Longest first so a path is not half-replaced by a shorter prefix.
    strips.sort(key=len, reverse=True)
    for rel in json_files(src):
        with open(os.path.join(src, rel), encoding="utf-8") as handle:
            text = handle.read()
        normalized = normalize_text(text, rel.endswith(".jsonl"), strips)
        target = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "w", encoding="utf-8") as handle:
            handle.write(normalized)
        print(f"{hashlib.sha256(normalized.encode('utf-8')).hexdigest()}  {rel}")


def read_list(path):
    entries = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.rstrip("\n")
            if not line:
                continue
            digest, _, name = line.partition("  ")
            entries[name] = digest
    return entries


def cmd_compare_lists(args):
    base, new = read_list(args[0]), read_list(args[1])
    same = 0
    for name in sorted(base):
        if name not in new:
            print(f"MISSING  {name}")
        elif base[name] != new[name]:
            print(f"CHANGED  {name}")
        else:
            same += 1
    for name in sorted(set(new) - set(base)):
        print(f"NEW      {name}")
    print(f"same {same}/{len(base)}")
    return 0 if same == len(base) and set(new) == set(base) else 1


def flatten(value, path="$"):
    if isinstance(value, dict):
        for key in sorted(value):
            yield from flatten(value[key], f"{path}.{key}")
    elif isinstance(value, list):
        for index, item in enumerate(value):
            yield from flatten(item, f"{path}[{index}]")
    else:
        yield path, value


def load_any(path):
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    if path.endswith(".jsonl"):
        return [json.loads(line) for line in text.split("\n") if line.strip()]
    return json.loads(text)


def cmd_json_diff(args, limit=8):
    base = dict(flatten(load_any(args[0])))
    new = dict(flatten(load_any(args[1])))
    shown = 0
    for key in sorted(set(base) | set(new)):
        a, b = base.get(key, "<absent>"), new.get(key, "<absent>")
        if a != b or type(a) is not type(b):
            print(f"  {key}: {a!r} -> {b!r}")
            shown += 1
            if shown >= limit:
                print("  ...")
                break
    return 1 if shown else 0


def swift_sources(repo):
    for directory in PRODUCTION_DIRS:
        base = os.path.join(repo, directory)
        if not os.path.isdir(base):
            continue
        for current, dirs, names in os.walk(base):
            dirs.sort()
            for name in sorted(names):
                if name.endswith(".swift"):
                    yield os.path.join(current, name)


def cmd_defaults(args):
    repo = args[0]
    config_path = os.path.join(repo, "Sources/HDRCore/HDRConfiguration.swift")
    with open(config_path, encoding="utf-8") as handle:
        config = handle.read()
    failures, checked = [], 0
    for name, expected in OFF_SWITCHES.items():
        declared = re.findall(rf"^\s*{name}\s*:\s*(?:Float|Int|Double)\s*=\s*(-?[0-9.]+)\s*,?\s*$", config, re.M)
        if not re.search(rf"\bvar\s+{name}\b", config):
            print(f"{name}: not in this tree")
            continue
        checked += 1
        if len(declared) != 1:
            failures.append(f"{name}: init default not found once ({len(declared)} matches)")
            print(f"{name}: FAIL default not found")
            continue
        if float(declared[0]) != expected:
            failures.append(f"{name}: default {declared[0]} (expected {expected:g})")
            print(f"{name}: FAIL default {declared[0]}")
            continue
        # A literal other than the off value anywhere in production code.
        pattern = re.compile(rf"\b{name}\s*(?::|=(?!=))\s*(-?[0-9][0-9.]*)\b")
        setters = []
        for path in swift_sources(repo):
            with open(path, encoding="utf-8") as handle:
                for number, line in enumerate(handle, 1):
                    code = line.split("//", 1)[0]
                    for match in pattern.finditer(code):
                        try:
                            value = float(match.group(1))
                        except ValueError:
                            continue
                        if value != expected:
                            setters.append(f"{os.path.relpath(path, repo)}:{number}")
        if setters:
            failures.append(f"{name}: set to a non-off literal at {', '.join(setters[:4])}")
            print(f"{name}: FAIL set at {', '.join(setters[:4])}")
        else:
            print(f"{name}: default {expected:g}, no preset sets it")
    if failures:
        print("defaults FAIL " + "; ".join(failures))
        return 1
    print(f"defaults ok {checked}")
    return 0


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    command, args = argv[1], argv[2:]
    if command == "normalize" and len(args) >= 2:
        cmd_normalize(args)
        return 0
    if command == "compare-lists" and len(args) == 2:
        return cmd_compare_lists(args)
    if command == "json-diff" and len(args) == 2:
        return cmd_json_diff(args)
    if command == "defaults" and len(args) == 1:
        return cmd_defaults(args)
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
