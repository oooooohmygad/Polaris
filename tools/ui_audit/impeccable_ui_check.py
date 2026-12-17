#!/usr/bin/env python3
"""impeccable_ui_check.py — deterministic static UI-compliance checker for Polaris SwiftUI sources.

This is a *static* source scanner. It encodes the SwiftUI-checkable subset of the
Impeccable rules for Polaris (see docs/ui/IMPECCABLE_RULES.md and the README next to
this file). It is not a renderer and not a replacement for the visual/manual audit.

Usage (from the repository root):

    python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json
    python3 tools/ui_audit/impeccable_ui_check.py --json
    python3 tools/ui_audit/impeccable_ui_check.py --changed --baseline tools/ui_audit/baseline.json
    python3 tools/ui_audit/impeccable_ui_check.py --list-rules
    python3 tools/ui_audit/impeccable_ui_check.py --update-baseline tools/ui_audit/baseline.json

Exit codes: 0 = clean (no new findings vs the baseline), 2 = findings (new findings vs the
baseline; every finding under --strict or when no baseline is supplied), 1 = tool/usage
error. `--update-baseline` writes the baseline and exits 0.

Python 3 standard library only. No third-party dependencies, no network access.
"""

from __future__ import annotations

import argparse
import bisect
import fnmatch
import json
import os
import re
import subprocess
import sys
import tempfile
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Sequence

TOOL_NAME = "impeccable-ui-check"
TOOL_VERSION = "1.0.0"
SCHEMA_VERSION = 1

EXIT_OK = 0
EXIT_ERROR = 1
EXIT_FINDINGS = 2

#: Default scan roots, relative to the scan root (cwd by default).
DEFAULT_SCAN_ROOTS: tuple[str, ...] = ("Polaris", "PolarisWidget")

#: Vendored / non-first-party paths excluded from the default scan.
#: (AUDIT_BRIEF.md: "Upstream third-party code (Polaris/ThirdParty/BigInt) is out of scope".)
#:
#: Also excluded: the five Swift files that project.yml excludes from the app target. They are
#: pinned upstream copies (CustomizationOverlay.json `reviewed_base_blob`): editing them breaks
#: the base-drift check and they are not part of the shipped UI. The active replacements live in
#: Polaris/Customizations/Projection and ARE scanned.
PROJECT_EXCLUDED_FILES: tuple[str, ...] = (
    "Polaris/Core/CarPlayMirror/CPVideoTranscoder.swift",
    "Polaris/Features/Mirror/BMSOverlayCard.swift",
    "Polaris/Features/Mirror/MirrorView.swift",
    "Polaris/Features/Mirror/MirrorView+Settings.swift",
    "Polaris/Features/Device/BLE/HuangjinProtocol.swift",
)
DEFAULT_EXCLUDES: tuple[str, ...] = ("Polaris/ThirdParty/**",) + PROJECT_EXCLUDED_FILES

DEFAULT_BASELINE = "tools/ui_audit/baseline.json"

SEVERITY_ORDER = ("P1", "P2", "P3")

#: How many new-finding locations the human-readable output lists before truncating.
MAX_HUMAN_LOCATIONS = 30


# --------------------------------------------------------------------------------------
# Rules
# --------------------------------------------------------------------------------------


@dataclass(frozen=True)
class Rule:
    id: str
    severity: str
    description: str
    remediation: str
    advisory: bool = False


RULES: tuple[Rule, ...] = (
    Rule(
        id="raw-color-literal",
        severity="P2",
        description=(
            "Raw color literal (Color(red:), UIColor(red:), Color(hex:), Color(.sRGB), "
            "Color(white:), …) outside the design-token allowlist."
        ),
        remediation=(
            "Use an AppleProColors / Theme semantic token, or add the value to an "
            "allowlisted design-token file (see README)."
        ),
    ),
    Rule(
        id="fixed-font-size",
        severity="P1",
        description=(
            "Literal .font(.system(size:)) / .font(.custom(..., size:)) on text bypasses "
            "Dynamic Type. Icon-only Image(systemName:) receivers are excluded."
        ),
        remediation=(
            "Use a Dynamic Type text style (.body/.headline/…) or the Dynamic Type-aware "
            "helper .scaledFont(N, weight: …, design: …, relativeTo: .body) "
            "(Polaris/Core/Design/DynamicType.swift)."
        ),
    ),
    Rule(
        id="animation-without-reduce-motion",
        severity="P1",
        description=(
            "File uses animation APIs (withAnimation, .animation, .transition, "
            "repeatForever, symbolEffect, …) but never reads accessibilityReduceMotion "
            "or uses the Motion.gated / gatedTransition / gatedContentTransition gate "
            "(reported once per file)."
        ),
        remediation=(
            "Read @Environment(\\.accessibilityReduceMotion) or wrap the animation in "
            "Motion.gated(…) / Motion.gatedTransition(…) / Motion.gatedContentTransition(…), "
            "and replace motion with an immediate or crossfade change when Reduce Motion is on."
        ),
    ),
    Rule(
        id="icon-button-unlabeled",
        severity="P1",
        description=(
            "Icon-only Button (Image(systemName:) label with no Text/Label) has no "
            "accessibilityLabel in its label block or trailing modifier chain."
        ),
        remediation=(
            'Add .accessibilityLabel("…") to the Button (or its Image), or use a text '
            "Label; keep a ≥44×44 pt hit area."
        ),
    ),
    Rule(
        id="gradient-text",
        severity="P2",
        description="Gradient applied to text via foregroundStyle/foregroundColor.",
        remediation="Use a solid semantic text color; keep gradients for non-text surfaces.",
    ),
    Rule(
        id="colored-glow-shadow",
        severity="P2",
        description=".shadow(color:) uses a non-neutral (accent) color — a colored glow.",
        remediation=(
            "Use a neutral shadow (Color.black/white, Theme.cardShadow) or remove the glow."
        ),
    ),
    Rule(
        id="repeat-forever",
        severity="P2",
        description="repeatForever animation runs indefinitely.",
        remediation=(
            "Bound the animation and gate it on Reduce Motion; avoid decorative pulsing."
        ),
    ),
    Rule(
        id="on-tap-gesture",
        severity="P2",
        description=(
            "onTapGesture makes a view tappable without Button semantics (advisory: review)."
        ),
        remediation=(
            "Prefer Button so VoiceOver exposes an actionable control with a 44 pt target."
        ),
        advisory=True,
    ),
    Rule(
        id="tiny-text",
        severity="P2",
        description="Literal text font size below 11 pt (icon-only Image receivers excluded).",
        remediation=(
            "Use a Dynamic Type caption style or at least 11 pt; do not use tiny type for "
            "functional copy."
        ),
    ),
    Rule(
        id="line-limit-one",
        severity="P3",
        description=".lineLimit(1) can truncate localized copy (advisory: review).",
        remediation=(
            "Confirm the longest copy fits, or allow wrapping / .minimumScaleFactor where "
            "truncation is acceptable."
        ),
        advisory=True,
    ),
    Rule(
        id="emoji-as-icon",
        severity="P2",
        description="Emoji used in a Text / Image(systemName:) literal as an icon (review).",
        remediation=(
            "Use an SF Symbol (Image(systemName:)) with an accessibilityLabel instead of "
            "an emoji."
        ),
        advisory=True,
    ),
    Rule(
        id="waiver-without-reason",
        severity="P2",
        description="Inline impeccable-disable waiver has no reason; the waiver is ignored.",
        remediation='Write `// impeccable-disable-next-line <rule>: <specific reason>`.',
    ),
    Rule(
        id="waiver-unknown-rule",
        severity="P2",
        description="Inline waiver names a rule that does not exist.",
        remediation="Use a rule id from --list-rules; unknown-rule waivers never suppress findings.",
    ),
)

RULE_BY_ID: dict[str, Rule] = {rule.id: rule for rule in RULES}

#: Waiver hygiene findings. These are reported but cannot themselves be waived.
META_RULE_IDS: frozenset[str] = frozenset({"waiver-without-reason", "waiver-unknown-rule"})


# --------------------------------------------------------------------------------------
# Raw-color allowlist (data-driven; documented in README.md)
# --------------------------------------------------------------------------------------


@dataclass(frozen=True)
class AllowEntry:
    pattern: str
    reason: str


RAW_COLOR_ALLOWLIST: tuple[AllowEntry, ...] = (
    AllowEntry(
        "Polaris/Customizations/Design/**",
        "Apple Pro / Aurora Blue design tokens and shared surfaces (AppleProPalette, "
        "AppleProColors, AppleProSurfaces, …).",
    ),
    AllowEntry(
        "Polaris/Core/Design/**",
        "Shared design-system components and token definitions (AppleUI, Bento tokens, "
        "Motion, …).",
    ),
    AllowEntry(
        "Polaris/Core/Theme.swift",
        "Legacy semantic Theme facade that resolves to ApplePro / system tokens.",
    ),
    AllowEntry(
        "Polaris/Core/Personalization/VehicleTheme.swift",
        "Vehicle theme presets — this file is the theme data by definition.",
    ),
    AllowEntry(
        "Polaris/Branding/**",
        "Brand marks, launch animation and brand-owned colors.",
    ),
    AllowEntry(
        "PolarisWidget/AppleProWidgetStyle.swift",
        "Widget-side shared token mapping.",
    ),
    AllowEntry(
        "Polaris/Core/AppearanceStore.swift",
        "Appearance setting persistence; resolves theme colors once.",
    ),
    AllowEntry(
        "Polaris/Features/Map/MapAppearance.swift",
        "MapKit basemap palette: map canvas colors are not app chrome and cannot use "
        "SwiftUI tokens.",
    ),
    AllowEntry(
        "Polaris/Features/Ride/ReplayMap.swift",
        "Map / data-viz palette: speed-segment gradient, route pins and map markers.",
    ),
)


def raw_color_allowlist_match(path: str) -> AllowEntry | None:
    """Return the matching allowlist entry for a repo-relative path, if any."""
    for entry in RAW_COLOR_ALLOWLIST:
        if fnmatch.fnmatchcase(path, entry.pattern):
            return entry
    return None


# --------------------------------------------------------------------------------------
# Swift-aware masking (comments and string literals) and delimiter matching
# --------------------------------------------------------------------------------------


def _raw_string_start(text: str, i: int) -> bool:
    """True if a raw string literal (#"…"#, ##"…"##, …) starts at index i."""
    j = i
    n = len(text)
    while j < n and text[j] == "#":
        j += 1
    return j > i and j < n and text[j] == '"'


def _skip_block_comment(text: str, i: int) -> int:
    """Skip a (possibly nested) Swift block comment starting at index i (at '/')."""
    n = len(text)
    depth = 1
    j = i + 2
    while j < n and depth:
        if text.startswith("/*", j):
            depth += 1
            j += 2
        elif text.startswith("*/", j):
            depth -= 1
            j += 2
        else:
            j += 1
    return j


def _skip_interpolation(text: str, i: int) -> int:
    """Skip the code of a string interpolation; i is the index just after '('."""
    n = len(text)
    depth = 1
    j = i
    while j < n:
        ch = text[j]
        if ch == '"' or (ch == "#" and _raw_string_start(text, j)):
            j = _skip_string(text, j)
            continue
        if ch == "/" and j + 1 < n and text[j + 1] == "/":
            k = text.find("\n", j)
            j = n if k == -1 else k
            continue
        if ch == "/" and j + 1 < n and text[j + 1] == "*":
            j = _skip_block_comment(text, j)
            continue
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return j + 1
        j += 1
    return n


def _skip_string(text: str, i: int) -> int:
    """Skip a Swift string literal starting at i (at '"' or at a raw-string '#')."""
    n = len(text)
    hashes = 0
    j = i
    if j < n and text[j] == "#":
        while j < n and text[j] == "#":
            hashes += 1
            j += 1
    if j >= n or text[j] != '"':
        return min(i + 1, n)

    multiline = text.startswith('"""', j)
    j += 3 if multiline else 1
    while j < n:
        ch = text[j]
        if ch == "\\":
            # Escape or interpolation; in a raw string only \#... is special.
            k = j + 1
            h = 0
            while h < hashes and k < n and text[k] == "#":
                h += 1
                k += 1
            if h == hashes and k < n:
                if text[k] == "(":
                    j = _skip_interpolation(text, k + 1)
                    continue
                j = k + 1
                continue
            if hashes == 0:
                j += 2
                continue
            j += 1
            continue
        if multiline:
            if text.startswith('"""', j):
                if hashes == 0 or text.startswith("#" * hashes, j + 3):
                    return j + 3 + hashes
            j += 1
            continue
        if ch == '"':
            if hashes == 0 or text.startswith("#" * hashes, j + 1):
                return j + 1 + hashes
            j += 1
            continue
        if ch == "\n":
            # Unterminated single-line string: stop rather than swallow the file.
            return j
        j += 1
    return n


def strip_swift(text: str) -> tuple[str, list[tuple[int, int, bool]], list[tuple[int, int]]]:
    """Mask comments and string literals with spaces while preserving length and newlines.

    Returns ``(masked, comments, strings)`` where comments are ``(start, end, is_line)``
    and strings are ``(start, end)`` spans in the original text. Masking is what lets the
    detectors use ordinary regexes without matching comments, string contents, or
    interpolation code. Newlines are always preserved, so offsets map to line numbers.
    """
    out = list(text)
    comments: list[tuple[int, int, bool]] = []
    strings: list[tuple[int, int]] = []
    n = len(text)
    i = 0
    while i < n:
        ch = text[i]
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            j = text.find("\n", i)
            if j == -1:
                j = n
            comments.append((i, j, True))
            for k in range(i, j):
                out[k] = " "
            i = j
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
            j = _skip_block_comment(text, i)
            comments.append((i, j, False))
            for k in range(i, j):
                if out[k] != "\n":
                    out[k] = " "
            i = j
        elif ch == '"' or (ch == "#" and _raw_string_start(text, i)):
            j = _skip_string(text, i)
            strings.append((i, j))
            for k in range(i, j):
                if out[k] != "\n":
                    out[k] = " "
            i = j
        else:
            i += 1
    return "".join(out), comments, strings


_OPEN_TO_CLOSE = {"(": ")", "{": "}", "[": "]"}
_CLOSE_TO_OPEN = {")": "(", "}": "{", "]": "["}


def match_delim(code: str, open_idx: int) -> int:
    """Return the index of the matching closing delimiter for an opener, or -1."""
    opener = code[open_idx]
    closer = _OPEN_TO_CLOSE.get(opener)
    if closer is None:
        return -1
    depth = 0
    i = open_idx
    n = len(code)
    while i < n:
        ch = code[i]
        if ch == opener:
            depth += 1
        elif ch == closer:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def match_delim_back(code: str, close_idx: int) -> int:
    """Return the index of the matching opening delimiter for a closer, or -1."""
    closer = code[close_idx]
    opener = _CLOSE_TO_OPEN.get(closer)
    if opener is None:
        return -1
    depth = 0
    i = close_idx
    while i >= 0:
        ch = code[i]
        if ch == closer:
            depth += 1
        elif ch == opener:
            depth -= 1
            if depth == 0:
                return i
        i -= 1
    return -1


def split_top_level(s: str) -> list[tuple[int, int]]:
    """Split a Swift argument list at top-level commas; returns (start, end) spans."""
    spans: list[tuple[int, int]] = []
    depth = 0
    start = 0
    for i, ch in enumerate(s):
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "," and depth == 0:
            spans.append((start, i))
            start = i + 1
    spans.append((start, len(s)))
    return spans


class Source:
    """A Swift source file with its masked code, comments, strings and line index."""

    __slots__ = ("file", "text", "code", "comments", "strings", "line_starts")

    def __init__(self, file: str, text: str) -> None:
        self.file = file
        self.text = text
        self.code, self.comments, self.strings = strip_swift(text)
        starts = [0]
        for m in re.finditer("\n", text):
            starts.append(m.end())
        self.line_starts = starts

    def position(self, index: int) -> tuple[int, int]:
        """1-based (line, column) for a character offset."""
        line = bisect.bisect_right(self.line_starts, index)
        return line, index - self.line_starts[line - 1] + 1

    def strings_within(self, start: int, end: int) -> list[tuple[int, int]]:
        """String-literal spans fully contained in [start, end)."""
        out = []
        for s, e in self.strings:
            if s >= start and e <= end:
                out.append((s, e))
        return out


# --------------------------------------------------------------------------------------
# Finding model
# --------------------------------------------------------------------------------------


@dataclass(frozen=True)
class Finding:
    rule: str
    file: str
    line: int
    column: int
    message: str

    def to_json(self) -> dict[str, Any]:
        rule = RULE_BY_ID[self.rule]
        return {
            "rule": self.rule,
            "severity": rule.severity,
            "advisory": rule.advisory,
            "file": self.file,
            "line": self.line,
            "column": self.column,
            "message": self.message,
        }


def _finding(rule: str, src: Source, index: int, message: str) -> Finding:
    line, column = src.position(index)
    return Finding(rule=rule, file=src.file, line=line, column=column, message=message)


# --------------------------------------------------------------------------------------
# Detectors
# --------------------------------------------------------------------------------------

RAW_COLOR_RE = re.compile(
    r"\b(?:Color|UIColor)\s*\(\s*(?:red\s*:|hex\s*:|white\s*:|\.sRGB\b|\.displayP3\b|displayP3Red\s*:)"
)

FONT_RE = re.compile(r"\.font\s*\(")
SCALED_FONT_RE = re.compile(r"\.scaledFont\s*\(")
SYSTEM_FONT_RE = re.compile(r"\.system\s*\(")
CUSTOM_FONT_RE = re.compile(r"\.custom\s*\(")
RELATIVE_TO_RE = re.compile(r"\brelativeTo\s*:")
NUMBER_RE = re.compile(r"\d+(?:\.\d+)?")

ANIMATION_API_RE = re.compile(
    r"\bwithAnimation\s*[\(\{]"
    r"|\.animation\s*\("
    r"|\.transition\s*\("
    r"|\brepeatForever\b"
    r"|\.symbolEffect\s*\("
    r"|\.phaseAnimator\s*\("
    r"|\.keyframeAnimator\s*\("
    r"|\.contentTransition\s*\("
)
REDUCE_MOTION_RE = re.compile(
    r"\baccessibilityReduceMotion\b|\bMotion\.(?:gated|gatedTransition|gatedContentTransition)\b"
)

REPEAT_FOREVER_RE = re.compile(r"\brepeatForever\b")
ON_TAP_RE = re.compile(r"\.onTapGesture\b")
LINE_LIMIT_ONE_RE = re.compile(r"\.lineLimit\s*\(\s*1\s*\)")

GRADIENT_FOREGROUND_RE = re.compile(r"\.(foregroundStyle|foregroundColor)\s*\(")
GRADIENT_WORD_RE = re.compile(r"gradient", re.IGNORECASE)

SHADOW_RE = re.compile(r"\.shadow\s*\(")
SHADOW_COLOR_ARG_RE = re.compile(r"\s*color\s*:\s*")

BUTTON_RE = re.compile(r"\bButton\b")
BUTTON_IMAGE_RE = re.compile(r"\bImage\s*\(\s*systemName\s*:")
BUTTON_TEXT_RE = re.compile(r"\b(?:Text|Label)\s*\(")
ACCESSIBILITY_LABEL_RE = re.compile(r"\.accessibilityLabel\s*\(")

EMOJI_CALL_RE = re.compile(r"\b(Text|Image)\s*\(")
IMAGE_SYSTEM_NAME_RE = re.compile(r"\s*systemName\s*:")
EMOJI_RANGES: tuple[tuple[int, int], ...] = (
    (0x1F000, 0x1FAFF),  # pictographs, emoticons, transport, flags
    (0x2600, 0x27BF),  # misc symbols and dingbats
    (0x2B00, 0x2BFF),  # arrows/stars often used as emoji
    (0x2300, 0x23FF),  # watch, hourglass, …
    (0xFE0F, 0xFE0F),  # variation selector (only meaningful next to an emoji)
    (0x20E3, 0x20E3),  # combining keycap
)
UNICODE_ESCAPE_RE = re.compile(r"\\u\{([0-9A-Fa-f]{1,6})\}")


def _is_emoji_codepoint(cp: int) -> bool:
    return any(lo <= cp <= hi for lo, hi in EMOJI_RANGES)


def find_emojis(literal: str) -> list[str]:
    """Return emoji characters (or \\u{…} escapes) found in a raw string literal."""
    found: list[str] = []
    for ch in literal:
        if _is_emoji_codepoint(ord(ch)):
            if ch not in found:
                found.append(ch)
    for m in UNICODE_ESCAPE_RE.finditer(literal):
        cp = int(m.group(1), 16)
        if _is_emoji_codepoint(cp) and m.group(0) not in found:
            found.append(m.group(0))
    return found


def check_raw_color(src: Source) -> list[Finding]:
    if raw_color_allowlist_match(src.file) is not None:
        return []
    out: list[Finding] = []
    for m in RAW_COLOR_RE.finditer(src.code):
        ctor = re.sub(r"\s+", "", m.group(0))
        out.append(
            _finding(
                "raw-color-literal",
                src,
                m.start(),
                f"raw color literal `{ctor}` outside the design-token allowlist; "
                "use an AppleProColors / Theme semantic token",
            )
        )
    return out


def _font_size_literal(args: str) -> float | None:
    """Parse a literal font size from .font(...) arguments; None if not literal/dynamic."""
    system = SYSTEM_FONT_RE.search(args)
    if system is not None:
        open_idx = args.find("(", system.start())
        close = match_delim(args, open_idx)
        if close < 0:
            return None
        inner = args[open_idx + 1 : close]
        if RELATIVE_TO_RE.search(inner):
            return None  # Dynamic Type aware: .system(size: N, relativeTo: .body)
        for a, b in split_top_level(inner):
            part = inner[a:b].strip()
            m = re.match(r"size\s*:\s*(.+)$", part, re.DOTALL)
            if m is not None:
                value = m.group(1).strip()
                if NUMBER_RE.fullmatch(value):
                    return float(value)
        return None

    custom = CUSTOM_FONT_RE.search(args)
    if custom is not None:
        open_idx = args.find("(", custom.start())
        close = match_delim(args, open_idx)
        if close < 0:
            return None
        inner = args[open_idx + 1 : close]
        if RELATIVE_TO_RE.search(inner):
            return None
        for a, b in split_top_level(inner):
            part = inner[a:b].strip()
            m = re.match(r"(?:size|fixedSize)\s*:\s*(.+)$", part, re.DOTALL)
            if m is not None:
                value = m.group(1).strip()
                if NUMBER_RE.fullmatch(value):
                    return float(value)
        return None

    return None


def _receiver_name(code: str, dot_idx: int) -> tuple[str, str]:
    """Walk backwards over a modifier chain to the base receiver of a `.modifier`.

    Returns ("call", "Image") for `Image(systemName: "x").foregroundStyle(...).font(...)`,
    ("call", "Text") for `Text("x").font(...)`, ("ident", name) for a bare identifier,
    and ("unknown", "") when the receiver cannot be determined statically.
    """
    i = dot_idx - 1
    n = len(code)
    while True:
        while i >= 0 and code[i].isspace():
            i -= 1
        if i < 0:
            return ("unknown", "")
        ch = code[i]
        if ch == ")":
            open_idx = match_delim_back(code, i)
            if open_idx < 0:
                return ("unknown", "")
            j = open_idx - 1
            while j >= 0 and code[j].isspace():
                j -= 1
            k = j
            while k >= 0 and (code[k].isalnum() or code[k] == "_"):
                k -= 1
            name = code[k + 1 : j + 1]
            m = k
            while m >= 0 and code[m].isspace():
                m -= 1
            if m >= 0 and code[m] == ".":
                i = m - 1
                continue
            return ("call", name)
        if ch.isalpha() or ch == "_":
            k = i
            while k >= 0 and (code[k].isalnum() or code[k] == "_"):
                k -= 1
            name = code[k + 1 : i + 1]
            m = k
            while m >= 0 and code[m].isspace():
                m -= 1
            if m >= 0 and code[m] == ".":
                i = m - 1
                continue
            return ("ident", name)
        return ("unknown", "")


def check_fonts(src: Source) -> list[Finding]:
    out: list[Finding] = []
    for m in FONT_RE.finditer(src.code):
        open_idx = m.end() - 1  # regex ends with '('
        close = match_delim(src.code, open_idx)
        if close < 0:
            continue
        args = src.code[open_idx + 1 : close]
        size = _font_size_literal(args)
        if size is None:
            continue
        kind, name = _receiver_name(src.code, m.start())
        if kind == "call" and name == "Image":
            # Icon-only font sizing: not text, so not a Dynamic Type finding.
            continue
        shown = f"{size:g}"
        out.append(
            _finding(
                "fixed-font-size",
                src,
                m.start(),
                f"fixed text font size {shown} bypasses Dynamic Type; use a text style "
                "or .scaledFont(…)",
            )
        )
        if size < 11:
            out.append(
                _finding(
                    "tiny-text",
                    src,
                    m.start(),
                    f"font size {shown} is below 11 pt; use a Dynamic Type caption style "
                    "or at least 11 pt",
                )
            )

    # `.scaledFont(N, …)` is Dynamic Type aware (see Polaris/Core/Design/DynamicType.swift),
    # so it is not a fixed-font-size finding — but a base size below 11 pt is still tiny text.
    for m in SCALED_FONT_RE.finditer(src.code):
        open_idx = m.end() - 1
        close = match_delim(src.code, open_idx)
        if close < 0:
            continue
        args = src.code[open_idx + 1 : close]
        parts = split_top_level(args)
        if not parts:
            continue
        a, b = parts[0]
        value = args[a:b].strip()
        if not NUMBER_RE.fullmatch(value):
            continue
        size = float(value)
        if size < 11:
            shown = f"{size:g}"
            out.append(
                _finding(
                    "tiny-text",
                    src,
                    m.start(),
                    f"font size {shown} is below 11 pt; use a Dynamic Type caption style "
                    "or at least 11 pt",
                )
            )
    return out


def _is_noop_animation(code: str, m: re.Match[str]) -> bool:
    """`.animation(nil, value:)` disables animation; it is not an animation site."""
    if not m.group(0).startswith(".animation"):
        return False
    open_idx = m.end() - 1
    close = match_delim(code, open_idx)
    if close < 0:
        return False
    args = code[open_idx + 1 : close]
    return args.split(",", 1)[0].strip() == "nil"


def check_animation(src: Source) -> list[Finding]:
    if REDUCE_MOTION_RE.search(src.code):
        return []
    matches = [m for m in ANIMATION_API_RE.finditer(src.code) if not _is_noop_animation(src.code, m)]
    if not matches:
        return []
    first = matches[0]
    token = first.group(0)
    token = token.split("(")[0].split("{")[0].strip().lstrip(".")
    return [
        _finding(
            "animation-without-reduce-motion",
            src,
            first.start(),
            f'animation API "{token}" present but this file never reads '
            f"accessibilityReduceMotion ({len(matches)} animation site(s))",
        )
    ]


def check_repeat_forever(src: Source) -> list[Finding]:
    out: list[Finding] = []
    for m in REPEAT_FOREVER_RE.finditer(src.code):
        # `Motion.gated(...)` returns nil when Reduce Motion is enabled, so a
        # repeatForever inside a gated animation already satisfies the gate.
        before = src.code[max(0, m.start() - 220) : m.start()]
        if "Motion.gated" in before:
            continue
        # The two shared constants in Motion.swift are always consumed through
        # Motion.gated at their call sites; flagging the declaration is noise.
        if src.file == "Polaris/Core/Design/Motion.swift" and re.search(
            r"static let (?:breathe|drift)\b", src.code[max(0, m.start() - 60) : m.start()]
        ):
            continue
        out.append(
            _finding(
                "repeat-forever",
                src,
                m.start(),
                "repeatForever runs this animation indefinitely; bound it and gate it on "
                "Reduce Motion",
            )
        )
    return out


def check_on_tap(src: Source) -> list[Finding]:
    out: list[Finding] = []
    for m in ON_TAP_RE.finditer(src.code):
        tail = src.code[m.start() : m.start() + 260]
        # Accessibility traits/actions give the gesture Button semantics; a
        # backdrop tap that only dismisses the keyboard is not a control.
        if (
            ".accessibilityAddTraits" in tail
            or ".accessibilityAction" in tail
            or "hideKeyboard" in tail
        ):
            continue
        out.append(
            _finding(
                "on-tap-gesture",
                src,
                m.start(),
                ".onTapGesture makes a view tappable without Button semantics; prefer "
                "Button (or add accessibility traits/actions)",
            )
        )
    return out


def check_line_limit_one(src: Source) -> list[Finding]:
    return [
        _finding(
            "line-limit-one",
            src,
            m.start(),
            ".lineLimit(1) may truncate localized copy; confirm the longest string fits",
        )
        for m in LINE_LIMIT_ONE_RE.finditer(src.code)
    ]


def check_gradient_text(src: Source) -> list[Finding]:
    out: list[Finding] = []
    for m in GRADIENT_FOREGROUND_RE.finditer(src.code):
        open_idx = m.end() - 1
        close = match_delim(src.code, open_idx)
        if close < 0:
            continue
        args = src.code[open_idx + 1 : close]
        if not GRADIENT_WORD_RE.search(args):
            continue
        out.append(
            _finding(
                "gradient-text",
                src,
                m.start(),
                f"gradient applied to text via .{m.group(1)}(...); use a solid semantic "
                "text color",
            )
        )
    return out


NEUTRAL_SHADOW_EXPRS: frozenset[str] = frozenset(
    {
        ".black",
        "Color.black",
        ".white",
        "Color.white",
        ".clear",
        "Color.clear",
        "Theme.cardShadow",
        "Theme.ink",
        ".gray",
        "Color.gray",
        ".secondary",
        "Color.secondary",
    }
)


def _strip_outer_parens(expr: str) -> str:
    expr = expr.strip()
    while expr.startswith("(") and match_delim(expr, 0) == len(expr) - 1:
        expr = expr[1:-1].strip()
    return expr


def _strip_trailing_opacity(expr: str) -> str:
    expr = expr.strip()
    while expr.endswith(")"):
        open_idx = match_delim_back(expr, len(expr) - 1)
        if open_idx < 0:
            break
        head = expr[:open_idx].rstrip()
        m = re.search(r"\.opacity\s*$", head)
        if m is None:
            break
        expr = head[: m.start()].strip()
    return expr


def _split_top_level_ternary(expr: str) -> tuple[str, str, str] | None:
    """Split a top-level `cond ? a : b` into its three parts (None if not a ternary)."""
    depth = 0
    n = len(expr)
    i = 0
    while i < n:
        ch = expr[i]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "?" and depth == 0:
            nxt = expr[i + 1] if i + 1 < n else ""
            prev = expr[i - 1] if i > 0 else ""
            if nxt == "?":
                i += 2
                continue
            if nxt in ".[" and prev and (prev.isalnum() or prev in ")]}"):
                i += 1
                continue  # optional chaining / optional subscript, not a ternary
            nest = 0
            d2 = 0
            j = i + 1
            while j < n:
                c = expr[j]
                if c in "([{":
                    d2 += 1
                elif c in ")]}":
                    d2 -= 1
                elif d2 == 0:
                    if c == "?":
                        if j + 1 < n and expr[j + 1] == "?":
                            j += 2
                            continue
                        nest += 1
                    elif c == ":":
                        if nest == 0:
                            return expr[:i].strip(), expr[i + 1 : j].strip(), expr[j + 1 :].strip()
                        nest -= 1
                j += 1
            return None
        i += 1
    return None


def shadow_color_is_colored(expr: str) -> bool:
    """True when a `.shadow(color:)` expression is not a plain neutral shadow color."""
    expr = _strip_trailing_opacity(expr)
    expr = _strip_outer_parens(expr)
    ternary = _split_top_level_ternary(expr)
    if ternary is not None:
        _, when_true, when_false = ternary
        return shadow_color_is_colored(when_true) or shadow_color_is_colored(when_false)
    normalized = re.sub(r"\s+", "", expr)
    return normalized not in NEUTRAL_SHADOW_EXPRS


def check_shadow(src: Source) -> list[Finding]:
    out: list[Finding] = []
    for m in SHADOW_RE.finditer(src.code):
        open_idx = m.end() - 1
        close = match_delim(src.code, open_idx)
        if close < 0:
            continue
        args = src.code[open_idx + 1 : close]
        color_expr = None
        for a, b in split_top_level(args):
            part = args[a:b]
            cm = SHADOW_COLOR_ARG_RE.match(part)
            if cm is not None:
                color_expr = part[cm.end() :].strip()
                break
        if color_expr is None or not color_expr:
            continue
        if not shadow_color_is_colored(color_expr):
            continue
        shown = re.sub(r"\s+", " ", color_expr).strip()
        if len(shown) > 70:
            shown = shown[:67] + "..."
        out.append(
            _finding(
                "colored-glow-shadow",
                src,
                m.start(),
                f"colored glow shadow (color: {shown}); use a neutral shadow or remove it",
            )
        )
    return out


# --- icon-button-unlabeled -------------------------------------------------------------


@dataclass
class _ButtonLabel:
    label_start: int
    label_end: int  # exclusive, just after the label closure's '}'
    expr_end: int  # exclusive, end of the Button expression (for the modifier chain)


def _skip_ws(code: str, i: int) -> int:
    n = len(code)
    while i < n and code[i].isspace():
        i += 1
    return i


def _parse_button(code: str, start: int) -> _ButtonLabel | None:
    """Parse the label closure of a SwiftUI Button starting at `start` (masked code).

    Handles `Button { action } label: { … }`, `Button(action:) { … }`,
    `Button(role:) { action } label: { … }`, `Button(intent:) { … }` and
    `Button(action:, label:)`. Returns None for titled buttons and unknown forms.
    """
    n = len(code)
    i = _skip_ws(code, start + len("Button"))
    if i >= n:
        return None

    if code[i] == "(":
        close = match_delim(code, i)
        if close < 0:
            return None
        args = code[i + 1 : close]
        parts = split_top_level(args)
        label_value: tuple[int, int] | None = None  # (start, end) in args coords
        has_label_arg = False
        for a, b in parts:
            part = args[a:b]
            lm = re.match(r"\s*label\s*:\s*", part)
            if lm is not None:
                has_label_arg = True
                label_value = (a + lm.end(), b)
                break
        if has_label_arg:
            if label_value is None:
                return None
            value_start = _skip_ws(code, i + 1 + label_value[0])
            if value_start >= n or code[value_start] != "{":
                return None  # non-closure label: cannot analyse, do not flag
            value_end = match_delim(code, value_start)
            if value_end < 0:
                return None
            return _ButtonLabel(value_start, value_end + 1, close + 1)

        # No label: argument. Is the first argument a title (unlabelled expression)
        # or a labelled argument (action:, role:, intent:, …)?
        first = args[parts[0][0] : parts[0][1]].strip() if parts else ""
        if not first or re.match(r"[A-Za-z_][A-Za-z0-9_]*\s*:", first) is None:
            return None  # Button("Title") { … } / Button(option.title) { … }: titled
        # Labelled args + trailing closure(s): the first trailing closure is `action`
        # when a `label:` trailing closure follows; otherwise it is the label.
        j = _skip_ws(code, close + 1)
        if j >= n or code[j] != "{":
            return None
        first_end = match_delim(code, j)
        if first_end < 0:
            return None
        after = _skip_ws(code, first_end + 1)
        lm = re.match(r"label\s*:\s*", code[after:])
        if lm is not None:
            label_start = _skip_ws(code, after + lm.end())
            if label_start >= n or code[label_start] != "{":
                return None
            label_end = match_delim(code, label_start)
            if label_end < 0:
                return None
            return _ButtonLabel(label_start, label_end + 1, label_end + 1)
        # Single trailing closure after Button(action:/role:/intent:) → it is the label.
        return _ButtonLabel(j, first_end + 1, first_end + 1)

    if code[i] == "{":
        action_end = match_delim(code, i)
        if action_end < 0:
            return None
        j = _skip_ws(code, action_end + 1)
        lm = re.match(r"label\s*:\s*", code[j:])
        if lm is None:
            return None
        label_start = _skip_ws(code, j + lm.end())
        if label_start >= n or code[label_start] != "{":
            return None
        label_end = match_delim(code, label_start)
        if label_end < 0:
            return None
        return _ButtonLabel(label_start, label_end + 1, label_end + 1)

    return None


def _has_trailing_accessibility_label(code: str, pos: int) -> bool:
    """Scan a Button's modifier chain after its expression for .accessibilityLabel(...)."""
    n = len(code)
    while True:
        pos = _skip_ws(code, pos)
        if pos >= n or code[pos] != ".":
            return False
        m = re.match(r"\.([A-Za-z_][A-Za-z0-9_]*)", code[pos:])
        if m is None:
            return False
        name = m.group(1)
        pos += m.end()
        after = _skip_ws(code, pos)
        if after < n and code[after] == "(":
            close = match_delim(code, after)
            if close < 0:
                return False
            if name == "accessibilityLabel":
                return True
            pos = close + 1
            continue
        if after < n and code[after] == "{":
            close = match_delim(code, after)
            if close < 0:
                return False
            pos = close + 1
            continue
        # Property-style modifier (e.g. .resizable): keep walking the chain.
        if name == "accessibilityLabel":
            return True
        pos = after


def _label_has_text_content(src: Source, label_start: int, label_end: int) -> bool:
    """True when a Button label block visibly carries text beyond the SF Symbol name.

    Catches `Text(...)` / `Label(...)`, text-bearing arguments (`title:`, `name:`, …)
    and any string literal outside an `Image(systemName:)` call. That is how helper
    views such as `DashboardReferenceRow(title: "CarPlay", …)` or `themeTile(name:)`
    are recognised as text-bearing rather than icon-only.
    """
    block = src.code[label_start:label_end]
    if BUTTON_TEXT_RE.search(block) is not None:
        return True
    if re.search(
        r"\b(?:title|subtitle|name|text|label|message|caption|description)\s*:", block
    ):
        return True
    system_name_spans: list[tuple[int, int]] = []
    for m in BUTTON_IMAGE_RE.finditer(block):
        open_idx = block.find("(", m.start())
        close = match_delim(block, open_idx)
        if close >= 0:
            system_name_spans.append((m.start(), close))
    for s, e in src.strings_within(label_start, label_end):
        rel_s = s - label_start
        rel_e = e - label_start
        if not any(a <= rel_s and rel_e <= b for a, b in system_name_spans):
            return True
    return False


def _system_name_for_message(src: Source, label_start: int, label_end: int) -> str:
    """Best-effort extraction of the systemName string for the finding message."""
    m = BUTTON_IMAGE_RE.search(src.code, label_start, label_end)
    if m is None:
        return ""
    # Locate the string literal right after `systemName:` in the original text.
    after = m.end()
    for s, e in src.strings:
        if s >= after - 2 and s <= label_end:
            literal = src.text[s:e].strip()
            inner = literal.strip('"')
            if len(inner) > 40:
                inner = inner[:37] + "..."
            return inner
    return ""


def check_icon_buttons(src: Source) -> list[Finding]:
    out: list[Finding] = []
    for m in BUTTON_RE.finditer(src.code):
        parsed = _parse_button(src.code, m.start())
        if parsed is None:
            continue
        block = src.code[parsed.label_start : parsed.label_end]
        if BUTTON_IMAGE_RE.search(block) is None:
            continue
        if _label_has_text_content(src, parsed.label_start, parsed.label_end):
            continue  # label carries text (directly or via a helper row) → not icon-only
        if ACCESSIBILITY_LABEL_RE.search(block) is not None:
            continue
        if _has_trailing_accessibility_label(src.code, parsed.expr_end):
            continue
        system_name = _system_name_for_message(src, parsed.label_start, parsed.label_end)
        detail = f'Image(systemName: "{system_name}")' if system_name else "Image(systemName:)"
        out.append(
            _finding(
                "icon-button-unlabeled",
                src,
                m.start(),
                f"icon-only Button label has {detail} and no Text/Label or "
                "accessibilityLabel; add .accessibilityLabel(\"…\")",
            )
        )
    return out


# --- emoji-as-icon ----------------------------------------------------------------------


def check_emoji_as_icon(src: Source) -> list[Finding]:
    out: list[Finding] = []
    for m in EMOJI_CALL_RE.finditer(src.code):
        name = m.group(1)
        open_idx = m.end() - 1
        close = match_delim(src.code, open_idx)
        if close < 0:
            continue
        if name == "Image" and IMAGE_SYSTEM_NAME_RE.match(src.code, open_idx + 1) is None:
            continue  # only Image(systemName:) counts, not asset names
        for s, e in src.strings_within(open_idx + 1, close):
            emojis = find_emojis(src.text[s:e])
            if not emojis:
                continue
            shown = "".join(emojis)[:4]
            out.append(
                _finding(
                    "emoji-as-icon",
                    src,
                    m.start(),
                    f'emoji "{shown}" used in a {name}(...) literal; use an SF Symbol '
                    "with an accessibilityLabel instead",
                )
            )
            break
    return out


# --------------------------------------------------------------------------------------
# Inline waivers
# --------------------------------------------------------------------------------------

DIRECTIVE_RE = re.compile(r"impeccable-disable(-next-line)?\b\s*(.*)$")


@dataclass
class Waiver:
    file: str
    line: int
    kind: str  # "same-line" | "next-line"
    rules: tuple[str, ...]
    reason: str
    column: int
    used: set[str] = field(default_factory=set)

    @property
    def target_line(self) -> int:
        return self.line + 1 if self.kind == "next-line" else self.line


def parse_waivers(src: Source) -> tuple[list[Waiver], list[Finding]]:
    """Parse impeccable-disable comments; returns (waivers, waiver hygiene findings)."""
    waivers: list[Waiver] = []
    issues: list[Finding] = []
    for start, end, is_line in src.comments:
        if not is_line:
            continue  # directives live in // comments only
        ctext = src.text[start:end]
        m = DIRECTIVE_RE.search(ctext)
        if m is None:
            continue
        line, column = src.position(start + m.start())
        kind = "next-line" if m.group(1) else "same-line"
        rest = m.group(2).strip()
        spec, sep, reason = rest.partition(":")
        rules = tuple(r.strip() for r in spec.split(",") if r.strip())
        reason = reason.strip()

        if not sep or not reason:
            issues.append(
                Finding(
                    rule="waiver-without-reason",
                    file=src.file,
                    line=line,
                    column=column,
                    message=(
                        "impeccable-disable waiver has no reason and is ignored; use "
                        "`// impeccable-disable-next-line <rule>: <reason>`"
                    ),
                )
            )
            continue
        if not rules:
            issues.append(
                Finding(
                    rule="waiver-unknown-rule",
                    file=src.file,
                    line=line,
                    column=column,
                    message="impeccable-disable waiver names no rule; use a rule id from --list-rules",
                )
            )
            continue

        valid: list[str] = []
        unknown: list[str] = []
        for rule in rules:
            if rule == "*" or rule in RULE_BY_ID:
                valid.append(rule)
            else:
                unknown.append(rule)
        if unknown:
            issues.append(
                Finding(
                    rule="waiver-unknown-rule",
                    file=src.file,
                    line=line,
                    column=column,
                    message=(
                        "impeccable-disable waiver names unknown rule(s): "
                        + ", ".join(unknown)
                    ),
                )
            )
        if not valid:
            continue
        waivers.append(
            Waiver(
                file=src.file,
                line=line,
                kind=kind,
                rules=tuple(valid),
                reason=reason,
                column=column,
            )
        )
    return waivers, issues


def apply_waivers(findings: list[Finding], waivers: list[Waiver]) -> tuple[list[Finding], int]:
    """Drop findings matched by waivers. Meta (waiver hygiene) findings are not waivable."""
    by_target: dict[tuple[str, int], list[Waiver]] = {}
    for waiver in waivers:
        by_target.setdefault((waiver.file, waiver.target_line), []).append(waiver)
    kept: list[Finding] = []
    waived = 0
    for finding in findings:
        if finding.rule in META_RULE_IDS:
            kept.append(finding)
            continue
        matched = False
        for waiver in by_target.get((finding.file, finding.line), ()):
            hit = finding.rule in waiver.rules
            if "*" in waiver.rules:
                waiver.used.add("*")
                hit = True
            if hit:
                if finding.rule in waiver.rules:
                    waiver.used.add(finding.rule)
                matched = True
                break
        if matched:
            waived += 1
        else:
            kept.append(finding)
    return kept, waived


def unused_waiver_entries(waivers: list[Waiver]) -> list[dict[str, Any]]:
    """One entry per unused rule id of each waiver (sorted deterministically)."""
    entries: list[dict[str, Any]] = []
    for waiver in waivers:
        for rule in waiver.rules:
            if rule == "*":
                if "*" not in waiver.used:
                    entries.append(
                        {
                            "file": waiver.file,
                            "line": waiver.line,
                            "kind": waiver.kind,
                            "rule": "*",
                            "reason": waiver.reason,
                        }
                    )
            elif rule not in waiver.used:
                entries.append(
                    {
                        "file": waiver.file,
                        "line": waiver.line,
                        "kind": waiver.kind,
                        "rule": rule,
                        "reason": waiver.reason,
                    }
                )
    entries.sort(key=lambda e: (e["file"], e["line"], e["rule"]))
    return entries


# --------------------------------------------------------------------------------------
# Scanning
# --------------------------------------------------------------------------------------


class ToolError(Exception):
    """A usage/tool error → exit code 1."""


def _excluded(path: str) -> bool:
    return any(fnmatch.fnmatchcase(path, pattern) for pattern in DEFAULT_EXCLUDES)


def _is_swift(path: Path) -> bool:
    return path.is_file() and path.suffix == ".swift"


def _rel_inside(root: Path, p: Path) -> str | None:
    try:
        rel = p.resolve().relative_to(root.resolve())
    except ValueError:
        return None
    return rel.as_posix()


def resolve_paths(root: Path, paths: Sequence[str] | None) -> tuple[list[str], list[str]]:
    """Return (files, roots) for the requested --paths (or the default scan roots)."""
    files: set[str] = set()
    if paths:
        roots: list[str] = []
        for raw in paths:
            p = Path(raw)
            if p.is_absolute():
                target = p
            else:
                target = root / p
            rel = _rel_inside(root, target)
            if rel is None:
                raise ToolError(f"path is outside the scan root: {raw}")
            if not target.exists():
                raise ToolError(f"path does not exist: {raw}")
            roots.append(rel or ".")
            if target.is_dir():
                for child in target.rglob("*.swift"):
                    child_rel = _rel_inside(root, child)
                    if child_rel is None or _excluded(child_rel):
                        continue
                    files.add(child_rel)
            elif _is_swift(target):
                if not _excluded(rel):
                    files.add(rel)
        return sorted(files), roots

    roots = []
    for name in DEFAULT_SCAN_ROOTS:
        base = root / name
        if not base.is_dir():
            continue
        roots.append(name)
        for child in base.rglob("*.swift"):
            child_rel = _rel_inside(root, child)
            if child_rel is None or _excluded(child_rel):
                continue
            files.add(child_rel)
    if not roots:
        raise ToolError(
            "no Polaris/ or PolarisWidget/ directory found under the scan root "
            f"({root}); run from the repository root or pass --root/--paths"
        )
    return sorted(files), roots


def _run_git(root: Path, args: Sequence[str]) -> str:
    try:
        proc = subprocess.run(
            ["git", "-C", str(root), *args],
            capture_output=True,
            text=True,
        )
    except FileNotFoundError as exc:  # pragma: no cover - git is expected on dev/CI
        raise ToolError("git executable not found (required for --changed/--base)") from exc
    if proc.returncode != 0:
        detail = proc.stderr.strip().splitlines()
        msg = detail[-1] if detail else "unknown git error"
        raise ToolError(f"git {' '.join(args)} failed: {msg}")
    return proc.stdout


def git_changed_files(root: Path, base: str | None) -> list[str]:
    """Repo-relative Swift paths changed vs HEAD (--changed) or vs --base (merge-base)."""
    _run_git(root, ["rev-parse", "--is-inside-work-tree"])
    if base is None:
        diff_base = "HEAD"
    else:
        diff_base = _run_git(root, ["merge-base", base, "HEAD"]).strip()
        if not diff_base:
            raise ToolError(f"could not determine merge-base with {base}")
    diff_out = _run_git(
        root, ["diff", "--name-only", "--relative", "--diff-filter=ACMR", diff_base]
    )
    untracked_out = _run_git(root, ["ls-files", "--others", "--exclude-standard"])
    changed = {
        line.strip()
        for line in (diff_out.splitlines() + untracked_out.splitlines())
        if line.strip()
    }
    return sorted(changed)


def scan_files(root: Path, files: Sequence[str]) -> tuple[list[Finding], list[Waiver], int]:
    """Scan the given repo-relative Swift files. Returns (findings, waivers, waived count)."""
    all_findings: list[Finding] = []
    all_waivers: list[Waiver] = []
    for rel in files:
        try:
            text = (root / rel).read_text(encoding="utf-8", errors="replace")
        except OSError as exc:
            raise ToolError(f"cannot read {rel}: {exc}") from exc
        src = Source(rel, text)
        findings = scan_source(src)
        waivers, issues = parse_waivers(src)
        all_findings.extend(findings)
        all_findings.extend(issues)
        all_waivers.extend(waivers)
    final, waived = apply_waivers(all_findings, all_waivers)
    final.sort(key=lambda f: (f.file, f.line, f.column, f.rule))
    return final, all_waivers, waived


def scan_source(src: Source) -> list[Finding]:
    """Run every detector on one prepared source file."""
    findings: list[Finding] = []
    findings.extend(check_raw_color(src))
    findings.extend(check_fonts(src))
    findings.extend(check_animation(src))
    findings.extend(check_icon_buttons(src))
    findings.extend(check_gradient_text(src))
    findings.extend(check_shadow(src))
    findings.extend(check_repeat_forever(src))
    findings.extend(check_on_tap(src))
    findings.extend(check_line_limit_one(src))
    findings.extend(check_emoji_as_icon(src))
    return findings


# --------------------------------------------------------------------------------------
# Counts, baseline and comparison
# --------------------------------------------------------------------------------------


def count_findings(findings: Sequence[Finding]) -> dict[str, Any]:
    by_rule: Counter[str] = Counter()
    by_severity: Counter[str] = Counter()
    files: set[str] = set()
    for f in findings:
        by_rule[f.rule] += 1
        by_severity[RULE_BY_ID[f.rule].severity] += 1
        files.add(f.file)
    return {
        "total": len(findings),
        "byRule": {k: by_rule[k] for k in sorted(by_rule)},
        "bySeverity": {sev: by_severity.get(sev, 0) for sev in SEVERITY_ORDER},
        "filesWithFindings": len(files),
    }


def counts_by_rule_file(findings: Sequence[Finding]) -> list[dict[str, Any]]:
    """Sorted (rule, file) count entries — the stable baseline fingerprint."""
    counts: Counter[tuple[str, str]] = Counter((f.rule, f.file) for f in findings)
    entries = [
        {"rule": rule, "file": file, "count": count}
        for (rule, file), count in counts.items()
    ]
    entries.sort(key=lambda e: (e["rule"], e["file"]))
    return entries


def _git_head(root: Path) -> str | None:
    try:
        proc = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "HEAD"], capture_output=True, text=True
        )
    except OSError:
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout.strip() or None


def build_baseline(
    findings: Sequence[Finding], scanned_files: Sequence[str], root: Path
) -> dict[str, Any]:
    """Build the deterministic baseline document (sorted keys, no timestamps)."""
    counts = count_findings(findings)
    return {
        "schemaVersion": SCHEMA_VERSION,
        "tool": TOOL_NAME,
        "toolVersion": TOOL_VERSION,
        "baseCommit": _git_head(root),
        "scannedFiles": len(scanned_files),
        "total": counts["total"],
        "counts": counts_by_rule_file(findings),
        "byRule": counts["byRule"],
        "bySeverity": counts["bySeverity"],
        "filesWithFindings": counts["filesWithFindings"],
    }


def load_baseline(path: Path) -> dict[tuple[str, str], int]:
    """Load a baseline JSON document into {(rule, file): count}."""
    try:
        raw = path.read_text(encoding="utf-8")
    except FileNotFoundError as exc:
        raise ToolError(f"baseline not found: {path}") from exc
    except OSError as exc:
        raise ToolError(f"cannot read baseline {path}: {exc}") from exc
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ToolError(f"baseline is not valid JSON ({path}): {exc}") from exc
    if not isinstance(data, dict):
        raise ToolError(f"baseline root must be a JSON object: {path}")
    if data.get("schemaVersion") != SCHEMA_VERSION:
        raise ToolError(
            f"unsupported baseline schemaVersion {data.get('schemaVersion')!r} "
            f"(expected {SCHEMA_VERSION}): {path}"
        )
    entries = data.get("counts")
    if not isinstance(entries, list):
        raise ToolError(f"baseline has no 'counts' list: {path}")
    result: dict[tuple[str, str], int] = {}
    for i, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise ToolError(f"baseline counts[{i}] is not an object: {path}")
        rule = entry.get("rule")
        file = entry.get("file")
        count = entry.get("count")
        if not isinstance(rule, str) or not isinstance(file, str):
            raise ToolError(f"baseline counts[{i}] needs string 'rule' and 'file': {path}")
        if isinstance(count, bool) or not isinstance(count, int) or count < 0:
            raise ToolError(f"baseline counts[{i}].count must be a non-negative int: {path}")
        if file.startswith("/") or ".." in file.split("/"):
            raise ToolError(f"baseline counts[{i}].file must be repo-relative: {file}")
        key = (rule, file)
        result[key] = result.get(key, 0) + count
    total = data.get("total")
    if isinstance(total, int) and not isinstance(total, bool) and total != sum(result.values()):
        raise ToolError(
            f"baseline total ({total}) does not match the sum of counts "
            f"({sum(result.values())}): {path}"
        )
    return result


def compare_to_baseline(
    findings: Sequence[Finding],
    baseline_counts: dict[tuple[str, str], int],
    scanned_files: Sequence[str],
) -> tuple[int, dict[str, int], list[dict[str, Any]], int]:
    """Count-based ratchet comparison.

    Returns (new_count, new_by_rule, new_groups, reduced_count). A group is a
    (rule, file) pair whose current count exceeds the baseline count; because the
    baseline is count-based, every current line of such a group is listed.
    """
    current: Counter[tuple[str, str]] = Counter((f.rule, f.file) for f in findings)
    by_pair: dict[tuple[str, str], list[Finding]] = {}
    for f in findings:
        by_pair.setdefault((f.rule, f.file), []).append(f)

    new_count = 0
    new_by_rule: Counter[str] = Counter()
    groups: list[dict[str, Any]] = []
    for key in sorted(current):
        rule, file = key
        cur = current[key]
        base = baseline_counts.get(key, 0)
        if cur <= base:
            continue
        excess = cur - base
        new_count += excess
        new_by_rule[rule] += excess
        lines = [f.line for f in by_pair[key]]
        groups.append(
            {
                "rule": rule,
                "file": file,
                "baseline": base,
                "current": cur,
                "excess": excess,
                "lines": lines,
            }
        )

    scanned = set(scanned_files)
    reduced = 0
    for key, base in baseline_counts.items():
        if key[1] not in scanned:
            continue
        cur = current.get(key, 0)
        if cur < base:
            reduced += base - cur
    return new_count, {k: new_by_rule[k] for k in sorted(new_by_rule)}, groups, reduced


# --------------------------------------------------------------------------------------
# Output
# --------------------------------------------------------------------------------------


def _display_path(path: Path) -> str:
    """Prefer a path relative to cwd for display; never leak an absolute path needlessly."""
    try:
        return path.resolve().relative_to(Path.cwd().resolve()).as_posix()
    except (ValueError, OSError):
        return path.as_posix()


def _severity_label(rule: Rule) -> str:
    return rule.severity + ("*" if rule.advisory else "")


def render_counts_by_rule(counts: dict[str, Any]) -> str:
    lines: list[str] = []
    by_rule: dict[str, int] = counts["byRule"]
    rules = sorted(
        (RULE_BY_ID[rid] for rid in by_rule),
        key=lambda r: (SEVERITY_ORDER.index(r.severity), -by_rule[r.id], r.id),
    )
    width = max([len(r.id) for r in rules] + [10])
    for rule in rules:
        lines.append(f"  {rule.id:<{width}}  {_severity_label(rule):<4}  {by_rule[rule.id]:>5}")
    return "\n".join(lines)


def render_human(report: dict[str, Any]) -> str:
    """Render the human-readable summary for a check report."""
    lines: list[str] = []
    lines.append(f"{TOOL_NAME} {TOOL_VERSION} — Polaris SwiftUI static audit")
    scope = report["scope"]
    scope_text = ", ".join(scope["roots"]) if scope["roots"] else "(no paths)"
    extra = ""
    if scope.get("changedOnly"):
        if scope.get("base"):
            extra = f"; changed since merge-base with {scope['base']}"
        else:
            extra = "; changed vs HEAD"
    lines.append(
        f"Scanned {report['scannedFiles']} Swift file(s) under {scope_text}{extra}."
    )
    if report.get("excluded"):
        lines.append("Excluded: " + ", ".join(report["excluded"]) + ".")

    counts = report["counts"]
    lines.append("")
    lines.append(
        f"Findings: {counts['total']} in {counts['filesWithFindings']} file(s) "
        f"(P1 {counts['bySeverity']['P1']}, P2 {counts['bySeverity']['P2']}, "
        f"P3 {counts['bySeverity']['P3']}); waived: {report['waived']}."
    )
    if counts["total"]:
        lines.append(render_counts_by_rule(counts))
        lines.append("  (* = advisory / review-only rule)")

    baseline = report.get("baseline")
    mode = report["mode"]
    lines.append("")
    if mode == "strict":
        lines.append(
            "Strict mode: baseline ignored — all "
            f"{counts['total']} finding(s) count as failures."
        )
    elif baseline is not None:
        if report["newCount"] > 0:
            lines.append(
                f"Baseline: {baseline['file']} — FAIL: {report['newCount']} new finding(s) "
                "over the recorded debt."
            )
        else:
            lines.append(
                f"Baseline: {baseline['file']} — clean: no new findings vs baseline "
                f"({baseline['total']} recorded)."
            )
        if baseline.get("reduced", 0) > 0:
            lines.append(
                f"Debt reduced by {baseline['reduced']} finding(s) vs baseline "
                "(update the baseline only after review)."
            )
    else:
        lines.append(
            "No baseline supplied — all findings count as new. "
            f"Use --baseline {DEFAULT_BASELINE} for the ratchet gate."
        )

    if report["newCount"] > 0:
        lines.append("")
        if baseline is not None:
            lines.append(f"New findings over baseline ({report['newCount']}):")
            lines.append(
                "  (count-based baseline: when a rule+file exceeds its recorded count, "
                "all current occurrences of that group are listed)"
            )
        else:
            lines.append(f"Findings ({report['newCount']}; all count as new):")
        shown = 0
        for group in report["newGroups"]:
            if shown >= MAX_HUMAN_LOCATIONS:
                break
            lines.append(
                f"  {group['rule']}  {group['file']}  "
                f"(baseline {group['baseline']} → current {group['current']}, "
                f"+{group['excess']})"
            )
            for line in group["lines"]:
                if shown >= MAX_HUMAN_LOCATIONS:
                    break
                lines.append(f"      {group['file']}:{line}")
                shown += 1
        remaining = sum(len(g["lines"]) for g in report["newGroups"]) - shown
        if remaining > 0:
            lines.append(
                f"  … and {remaining} more current occurrence(s) in the groups above "
                "(use --json for the full list)."
            )

    if report.get("reportUnusedIgnores") and report.get("unusedWaivers"):
        lines.append("")
        lines.append(f"Unused waivers ({len(report['unusedWaivers'])}):")
        for entry in report["unusedWaivers"]:
            directive = (
                "impeccable-disable-next-line"
                if entry["kind"] == "next-line"
                else "impeccable-disable"
            )
            lines.append(
                f"  {entry['file']}:{entry['line']}  {directive} {entry['rule']}  "
                f"(no matching finding; reason: {entry['reason']})"
            )
    elif report.get("waiverCount", 0):
        lines.append(
            f"Waivers: {report['waiverCount']} directive(s), {report['waived']} finding(s) "
            "waived (pass --report-unused-ignores to list unused waivers)."
        )

    lines.append("")
    if report["newCount"] == 0 and counts["total"] > 0 and baseline is not None:
        lines.append(
            "Debt note: the recorded findings are legacy baseline debt — not permission for "
            "new violations. Fix or waive findings as you touch code, and do not raise "
            "the baseline to hide new findings."
        )
    elif report["newCount"] > 0:
        lines.append(
            "Debt note: fix the new findings above or add a specific waiver with a reason. "
            "Do not raise the baseline to hide new violations."
        )
    else:
        lines.append("Debt note: no findings — clean.")
    return "\n".join(lines)


def render_list_rules(as_json: bool) -> str:
    if as_json:
        return json.dumps(rules_catalog(), indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    lines: list[str] = []
    lines.append(f"{TOOL_NAME} {TOOL_VERSION} — rules ({len(RULES)})")
    lines.append("")
    for rule in RULES:
        meta = " [waiver hygiene]" if rule.id in META_RULE_IDS else ""
        lines.append(f"{_severity_label(rule):<4} {rule.id}{meta}")
        lines.append(f"     {rule.description}")
        lines.append(f"     fix: {rule.remediation}")
    lines.append("")
    lines.append("Raw-color allowlist (glob patterns; paths are repo-relative):")
    for entry in RAW_COLOR_ALLOWLIST:
        lines.append(f"  {entry.pattern}  — {entry.reason}")
    lines.append("")
    lines.append("Waivers (comment-only, reason required):")
    lines.append(
        "  // impeccable-disable-next-line <rule>[, <rule>...]: <reason>   (next line)"
    )
    lines.append("  // impeccable-disable <rule>[, <rule>...]: <reason>             (same line)")
    lines.append("  `*` waives every rule on the target line; unused waivers: --report-unused-ignores")
    lines.append("")
    lines.append("Exit codes: 0 clean / 2 findings (new vs baseline, all in --strict) / 1 error")
    return "\n".join(lines)


def rules_catalog() -> dict[str, Any]:
    return {
        "tool": TOOL_NAME,
        "version": TOOL_VERSION,
        "rules": [
            {
                "id": rule.id,
                "severity": rule.severity,
                "advisory": rule.advisory,
                "meta": rule.id in META_RULE_IDS,
                "description": rule.description,
                "remediation": rule.remediation,
            }
            for rule in RULES
        ],
        "rawColorAllowlist": [
            {"pattern": entry.pattern, "reason": entry.reason} for entry in RAW_COLOR_ALLOWLIST
        ],
        "waiverSyntax": {
            "next-line": "// impeccable-disable-next-line <rule>[, <rule>...]: <reason>",
            "same-line": "// impeccable-disable <rule>[, <rule>...]: <reason>",
            "wildcard": "*",
        },
        "exitCodes": {
            "0": "no new findings vs baseline (clean)",
            "2": "findings: new vs baseline, or all under --strict / without a baseline",
            "1": "tool or usage error",
        },
    }


# --------------------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------------------


class _ArgumentParser(argparse.ArgumentParser):
    """ArgumentParser whose usage errors exit 1 (2 is reserved for findings)."""

    def error(self, message: str) -> None:  # pragma: no cover - exercised via subprocess
        self.print_usage(sys.stderr)
        self.exit(EXIT_ERROR, f"{self.prog}: error: {message}\n")


def build_parser() -> argparse.ArgumentParser:
    parser = _ArgumentParser(
        prog="impeccable_ui_check.py",
        description=(
            "Deterministic static UI-compliance checker for Polaris SwiftUI sources. "
            "Exit codes: 0 clean, 2 findings, 1 tool error."
        ),
        epilog=(
            "Waivers: // impeccable-disable-next-line <rule>: <reason> (next line) or "
            "// impeccable-disable <rule>: <reason> (same line)."
        ),
    )
    parser.add_argument("--json", action="store_true", help="emit machine-readable JSON only")
    parser.add_argument(
        "--baseline",
        metavar="PATH",
        help="baseline JSON to compare against (per rule+file counts, count-based ratchet)",
    )
    parser.add_argument(
        "--update-baseline",
        metavar="PATH",
        help="write the current findings as a baseline JSON (full scan only) and exit 0",
    )
    parser.add_argument("--list-rules", action="store_true", help="list rule ids and metadata")
    parser.add_argument(
        "--strict",
        action="store_true",
        help="ignore the baseline: every current finding fails the check",
    )
    parser.add_argument(
        "--changed",
        action="store_true",
        help="scan only Swift files changed vs HEAD (working tree, staged and untracked)",
    )
    parser.add_argument(
        "--base",
        metavar="REF",
        help="scan only files changed since merge-base with REF (implies --changed)",
    )
    parser.add_argument(
        "--report-unused-ignores",
        action="store_true",
        help="list inline waivers that did not suppress any finding (non-failing warning)",
    )
    parser.add_argument(
        "--paths",
        nargs="+",
        action="append",
        metavar="PATH",
        help="scan only these files/directories (relative to the scan root; repeatable)",
    )
    parser.add_argument(
        "--root",
        default=".",
        metavar="DIR",
        help="scan root / repository root (default: cwd)",
    )
    parser.add_argument("--version", action="version", version=f"{TOOL_NAME} {TOOL_VERSION}")
    return parser


def _flatten_paths(path_args: list[list[str]] | None) -> list[str] | None:
    if not path_args:
        return None
    out: list[str] = []
    for group in path_args:
        out.extend(group)
    return out


def _atomic_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _run(args: argparse.Namespace) -> int:
    if args.list_rules:
        sys.stdout.write(render_list_rules(args.json))
        return EXIT_OK

    if args.update_baseline and args.strict:
        raise ToolError("--update-baseline cannot be combined with --strict")
    if args.update_baseline and args.baseline:
        raise ToolError("use either --baseline or --update-baseline, not both")
    if args.update_baseline and (args.paths or args.changed or args.base):
        raise ToolError(
            "--update-baseline requires a full scan; it cannot be combined with "
            "--paths/--changed/--base (a subset would silently drop debt)"
        )

    root = Path(args.root).expanduser().resolve()
    if not root.is_dir():
        raise ToolError(f"scan root is not a directory: {args.root}")

    paths = _flatten_paths(args.paths)
    changed_only = bool(args.changed or args.base)
    changed_set: set[str] | None = None
    if changed_only:
        changed_set = set(git_changed_files(root, args.base))

    files, roots = resolve_paths(root, paths)
    if changed_set is not None:
        files = [f for f in files if f in changed_set]

    findings, waivers, waived = scan_files(root, files)
    counts = count_findings(findings)
    unused = unused_waiver_entries(waivers)
    waiver_hygiene = {
        "directives": len(waivers),
        "unusedRules": len(unused),
        "withoutReason": sum(1 for f in findings if f.rule == "waiver-without-reason"),
        "unknownRule": sum(1 for f in findings if f.rule == "waiver-unknown-rule"),
    }

    scope = {
        "roots": roots,
        "paths": paths or list(DEFAULT_SCAN_ROOTS),
        "changedOnly": changed_only,
        "base": args.base,
    }

    # ---- --update-baseline: write and exit 0 -----------------------------------------
    if args.update_baseline:
        baseline_path = Path(args.update_baseline).expanduser()
        document = build_baseline(findings, files, root)
        _atomic_write(
            baseline_path,
            json.dumps(document, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
        )
        shown = _display_path(baseline_path)
        if args.json:
            payload = {
                "tool": TOOL_NAME,
                "version": TOOL_VERSION,
                "mode": "update-baseline",
                "baselineFile": shown,
                "scannedFiles": len(files),
                "counts": counts,
                "waived": waived,
                "waivers": waiver_hygiene,
                "written": True,
                "exitCode": EXIT_OK,
            }
            sys.stdout.write(json.dumps(payload, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
        else:
            print(f"{TOOL_NAME} {TOOL_VERSION} — wrote baseline")
            print(f"Baseline: {shown}")
            print(
                f"Recorded {counts['total']} finding(s) in {counts['filesWithFindings']} "
                f"file(s) across {len(counts['byRule'])} rule(s); scanned {len(files)} Swift "
                f"file(s); waived {waived}."
            )
            if counts["total"]:
                print(render_counts_by_rule(counts))
            print(
                "Review the diff before committing: update the baseline only when debt "
                "went down or a reviewed rule change lands."
            )
        return EXIT_OK

    # ---- check mode -------------------------------------------------------------------
    baseline_info: dict[str, Any] | None = None
    baseline_counts: dict[tuple[str, str], int] | None = None
    if args.baseline and not args.strict:
        baseline_path = Path(args.baseline).expanduser()
        baseline_counts = load_baseline(baseline_path)
        baseline_info = {
            "file": _display_path(baseline_path),
            "total": sum(baseline_counts.values()),
            "reduced": 0,
        }

    if args.strict:
        mode = "strict"
        new_count, new_by_rule, new_groups, reduced = compare_to_baseline(findings, {}, files)
    elif baseline_counts is not None:
        mode = "baseline"
        new_count, new_by_rule, new_groups, reduced = compare_to_baseline(
            findings, baseline_counts, files
        )
        assert baseline_info is not None
        baseline_info["reduced"] = reduced
    else:
        mode = "no-baseline"
        new_count, new_by_rule, new_groups, reduced = compare_to_baseline(findings, {}, files)

    if mode == "strict" or mode == "baseline":
        exit_code = EXIT_FINDINGS if new_count > 0 else EXIT_OK
    else:
        exit_code = EXIT_FINDINGS if counts["total"] > 0 else EXIT_OK

    report: dict[str, Any] = {
        "tool": TOOL_NAME,
        "version": TOOL_VERSION,
        "mode": mode,
        "scannedFiles": len(files),
        "scope": scope,
        "excluded": list(DEFAULT_EXCLUDES),
        "counts": counts,
        "findings": [f.to_json() for f in findings],
        "waived": waived,
        "waivers": waiver_hygiene,
        "unusedWaivers": unused,
        "baseline": baseline_info,
        "newCount": new_count,
        "newByRule": new_by_rule,
        "newGroups": new_groups,
        "exitCode": exit_code,
    }
    # The JSON document always carries unusedWaivers (cheap, deterministic); the human
    # summary only shows them when --report-unused-ignores is passed.
    report["waiverCount"] = len(waivers)
    report["reportUnusedIgnores"] = bool(args.report_unused_ignores)

    if args.json:
        sys.stdout.write(json.dumps(report, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
    else:
        sys.stdout.write(render_human(report) + "\n")
    return exit_code


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:  # --help/--version (0) and our usage errors (1)
        return int(exc.code or 0)
    try:
        return _run(args)
    except ToolError as exc:
        print(f"{TOOL_NAME}: error: {exc}", file=sys.stderr)
        return EXIT_ERROR
    except BrokenPipeError:  # pragma: no cover - piping to head
        return EXIT_OK
    except Exception as exc:  # pragma: no cover - defensive: never traceback by default
        print(f"{TOOL_NAME}: internal error: {type(exc).__name__}: {exc}", file=sys.stderr)
        return EXIT_ERROR


if __name__ == "__main__":
    sys.exit(main())
