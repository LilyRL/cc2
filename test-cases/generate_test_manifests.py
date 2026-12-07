#!/usr/bin/env python3
"""Write per-test manifests as leading `//` comments in each test .c file.

The metadata source is still expected_results.json + test_properties.json.
Only non-default fields are written, so a test with default metadata has no
manifest lines. Re-running the script replaces a previous manifest instead of
duplicating it.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent
TEST_DIR = ROOT_DIR / "tests"

MANIFEST_KEYS = {
    "expected result",
    "expected stdout",
    "should fail",
    "required libraries",
    "assembly libraries",
    "requires mathlib",
    "extra credit",
}


def get_props_key(rel: Path) -> str:
    key = rel.as_posix()
    if key.endswith("_client.c"):
        key = key[: -len("_client.c")] + ".c"
    return key


def should_fail(rel: Path) -> str | None:
    for part in rel.parts:
        if part == "invalid_lex":
            return "lex"
        if part == "invalid_parse":
            return "parse"
        if part.startswith("invalid_"):
            return "validate"
    return None


def strip_manifest(text: str) -> str:
    """Remove leading manifest comment lines from text."""
    lines = text.splitlines(keepends=True)
    i = 0
    while i < len(lines):
        stripped = lines[i].strip()
        if stripped.startswith("//"):
            body = stripped[2:].strip()
            if ":" in body and body.split(":", 1)[0].strip() in MANIFEST_KEYS:
                i += 1
                continue
        break
    return "".join(lines[i:])


def manifest_lines(
    rel: Path,
    expected_results: dict,
    extra_credit: dict,
    requires_mathlib: set[str],
    libs: dict,
    assembly_libs: dict,
) -> list[str]:
    key = get_props_key(rel)
    invalid = should_fail(rel)

    lines: list[str] = []
    if invalid is None:
        result = expected_results[key]
        if result["return_code"] != 0:
            lines.append(f"// expected result: {result['return_code']}")
        stdout = result.get("stdout", "")
        if stdout:
            lines.append(f"// expected stdout: {json.dumps(stdout)}")
    else:
        lines.append(f"// should fail: {invalid}")

    if key in libs:
        lines.append(f"// required libraries: {', '.join(libs[key])}")
    if key in assembly_libs:
        lines.append(f"// assembly libraries: {', '.join(assembly_libs[key])}")
    if key in requires_mathlib:
        lines.append("// requires mathlib: true")
    if key in extra_credit:
        lines.append(f"// extra credit: {', '.join(extra_credit[key])}")

    return lines


def main() -> int:
    expected_results = json.loads(
        (ROOT_DIR / "expected_results.json").read_text(encoding="utf-8")
    )
    properties = json.loads(
        (ROOT_DIR / "test_properties.json").read_text(encoding="utf-8")
    )

    extra_credit = properties["extra_credit_tests"]
    requires_mathlib = set(properties["requires_mathlib"])
    libs = properties["libs"]
    assembly_libs = properties["assembly_libs"]

    changed = 0
    for path in sorted(TEST_DIR.rglob("*.c")):
        rel = path.relative_to(TEST_DIR)
        if "helper_libs" in rel.parts:
            continue

        with path.open("r", encoding="utf-8", newline="") as f:
            original = f.read()

        lines = manifest_lines(
            rel,
            expected_results,
            extra_credit,
            requires_mathlib,
            libs,
            assembly_libs,
        )
        body = strip_manifest(original)
        new_text = "".join(f"{line}\n" for line in lines) + body

        if new_text != original:
            with path.open("w", encoding="utf-8", newline="") as f:
                f.write(new_text)
            changed += 1

    print(f"updated {changed} test files", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
