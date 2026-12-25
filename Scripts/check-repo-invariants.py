#!/usr/bin/env python3
"""Enforce repository invariants that protect packaging, cold launch, notifications,
Mac Catalyst signing, runtime backend resolution, and release automation.

Pure Python 3 stdlib — requires no device toolchain.

usage: check-repo-invariants.py [--mac-only] [repo-root]
"""

from __future__ import annotations

import argparse
import json
import plistlib
import posixpath
import re
import sys
from pathlib import Path
from urllib.parse import urlparse


def strip_swift_comments(text: str, *, blank_strings: bool = False) -> str:
    """Remove Swift // and nested /* */ comments while preserving line numbers.

    When blank_strings is True, string literal contents are replaced with spaces
    (preserving newlines) so keyword searches ignore literal text.
    """
    out: list[str] = []
    i = 0
    n = len(text)

    while i < n:
        ch = text[i]

        # Line comment
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue

        # Nested block comment
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                    depth += 1
                    i += 2
                elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    if text[i] == "\n":
                        out.append("\n")
                    i += 1
            continue

        # String literal (regular, multiline, or raw #"..."#)
        raw_hashes = 0
        if ch == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            if j < n and text[j] == '"':
                raw_hashes = j - i
                ch = '"'
                if not blank_strings:
                    out.append(text[i:j])
                else:
                    out.append(" " * raw_hashes)
                i = j

        if ch == '"':
            # Multiline string literal
            if text[i : i + 3] == '"""':
                closing = '"""' + ("#" * raw_hashes)
                out.append('"""' if not blank_strings else "   ")
                i += 3
                while i < n:
                    if text.startswith(closing, i):
                        out.append(closing if not blank_strings else " " * len(closing))
                        i += len(closing)
                        break
                    if text[i] == "\\" and raw_hashes == 0 and i + 1 < n:
                        if blank_strings:
                            out.append("\n" if text[i + 1] == "\n" else "  ")
                        else:
                            out.append(text[i : i + 2])
                        i += 2
                        continue
                    out.append(text[i] if (not blank_strings or text[i] == "\n") else " ")
                    i += 1
                continue

            # Single-line string literal
            closing = '"' + ("#" * raw_hashes)
            out.append('"' if not blank_strings else " ")
            i += 1
            while i < n:
                if text[i] == "\n":
                    out.append("\n")
                    i += 1
                    break
                if text.startswith(closing, i):
                    out.append(closing if not blank_strings else " " * len(closing))
                    i += len(closing)
                    break
                if text[i] == "\\" and raw_hashes == 0 and i + 1 < n:
                    if blank_strings:
                        out.append("  ")
                    else:
                        out.append(text[i : i + 2])
                    i += 2
                    continue
                out.append(text[i] if not blank_strings else " ")
                i += 1
            continue

        out.append(ch)
        i += 1

    return "".join(out)


def strip_c_style_comments(text: str) -> str:
    """Remove // and /* */ comments from xcconfig/pbxproj files while preserving strings."""
    out: list[str] = []
    i = 0
    n = len(text)
    in_string = False

    while i < n:
        ch = text[i]
        if in_string:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue

        if ch == '"':
            in_string = True
            out.append(ch)
            i += 1
            continue

        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue

        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i < n and not (text[i] == "*" and i + 1 < n and text[i + 1] == "/"):
                if text[i] == "\n":
                    out.append("\n")
                i += 1
            i += 2
            continue

        out.append(ch)
        i += 1

    return "".join(out)


def strip_shell_comments(text: str) -> str:
    """Remove shell comments (#...) outside single/double quotes, preserving newlines."""
    out: list[str] = []
    for line in text.splitlines(keepends=True):
        in_single = False
        in_double = False
        i = 0
        n = len(line)
        kept: list[str] = []
        while i < n:
            ch = line[i]
            if not in_single and not in_double and ch == "\\":
                kept.append(line[i : i + 2])
                i += 2
                continue
            if not in_double and ch == "'":
                in_single = not in_single
                kept.append(ch)
                i += 1
                continue
            if not in_single and ch == '"':
                in_double = not in_double
                kept.append(ch)
                i += 1
                continue
            if not in_single and not in_double and ch == "#":
                if i == 0 or line[i - 1] in " \t;|&(":
                    if line.endswith("\n"):
                        kept.append("\n")
                    break
            kept.append(ch)
            i += 1
        out.append("".join(kept))
    return "".join(out)


def extract_brace_block(text: str, open_brace_index: int) -> str:
    """Return text inside balanced braces starting at open_brace_index."""
    depth = 0
    for idx in range(open_brace_index, len(text)):
        if text[idx] == "{":
            depth += 1
        elif text[idx] == "}":
            depth -= 1
            if depth == 0:
                return text[open_brace_index : idx + 1]
    return text[open_brace_index:]


def load_plist(path: Path, errors: list[str]) -> dict | None:
    if not path.is_file():
        errors.append(f"{path}: file is missing")
        return None
    raw = path.read_bytes()
    try:
        data = plistlib.loads(raw)
    except Exception as first_exc:
        # Apple's plutil accepts `--` inside XML comments (e.g. CLI flags in
        # entitlements notes), while Python's expat rejects it per strict XML.
        cleaned = re.sub(rb"<!--.*?-->", b"", raw, flags=re.DOTALL)
        try:
            data = plistlib.loads(cleaned)
        except Exception:
            errors.append(f"{path}: failed to parse plist: {first_exc}")
            return None
    if not isinstance(data, dict):
        errors.append(f"{path}: expected top-level dictionary in plist")
        return None
    return data


def load_xcstrings(root: Path, errors: list[str]) -> dict[str, dict] | None:
    path = root / "Xrash/Resources/Localizable.xcstrings"
    if not path.is_file():
        errors.append("Xrash/Resources/Localizable.xcstrings: file is missing")
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        errors.append(f"Xrash/Resources/Localizable.xcstrings: failed to parse JSON: {exc}")
        return None
    strings = data.get("strings")
    if not isinstance(strings, dict):
        errors.append("Xrash/Resources/Localizable.xcstrings: missing top-level 'strings' object")
        return None
    return strings


# ---------------------------------------------------------------------------
# 1. Notification key alignment
# ---------------------------------------------------------------------------
def check_notification_keys(root: Path, errors: list[str]) -> None:
    strings = load_xcstrings(root, errors)
    if strings is None:
        return

    poster_path = root / "xrashd/NoticePoster.swift"
    if not poster_path.is_file():
        errors.append("xrashd/NoticePoster.swift: file is missing")
        return

    poster_code = strip_swift_comments(poster_path.read_text(encoding="utf-8"))
    keys_with_sources: list[tuple[str, str]] = []

    for match in re.finditer(r'\bcrashedTitleKey\b[^=\n]*=\s*"([^"]+)"', poster_code):
        keys_with_sources.append((match.group(1), "xrashd/NoticePoster.swift (crashedTitleKey)"))

    for match in re.finditer(
        r'localizedUserNotificationString\([^)]*forKey:\s*"([^"]+)"',
        poster_code,
        re.DOTALL,
    ):
        keys_with_sources.append((match.group(1), "xrashd/NoticePoster.swift (localizedUserNotificationString)"))

    # Extract bodyKey(_:) literals from NoticePoster.swift when present.
    body_key_match = re.search(r"\bfunc\s+bodyKey\b[^{]*\{", poster_code)
    if body_key_match:
        block = extract_brace_block(poster_code, body_key_match.end() - 1)
        for case_match in re.finditer(
            r'\bcase\s+\.[A-Za-z_][A-Za-z0-9_]*\s*:\s*(?:return\s+)?"([^"]+)"',
            block,
        ):
            keys_with_sources.append((case_match.group(1), "xrashd/NoticePoster.swift (bodyKey)"))

    # Extract ReportKind.englishLabel literals from Model.swift when present.
    model_path = root / "Packages/XrashKit/Sources/XrashReport/Model.swift"
    if model_path.is_file():
        model_code = strip_swift_comments(model_path.read_text(encoding="utf-8"))
        english_label_match = re.search(r"\b(?:var|func)\s+englishLabel\b[^{]*\{", model_code)
        if english_label_match:
            block = extract_brace_block(model_code, english_label_match.end() - 1)
            for case_match in re.finditer(
                r'\bcase\s+\.[A-Za-z_][A-Za-z0-9_]*\s*:\s*(?:return\s+)?"([^"]+)"',
                block,
            ):
                keys_with_sources.append(
                    (case_match.group(1), "Packages/XrashKit/Sources/XrashReport/Model.swift (ReportKind.englishLabel)")
                )

    if not keys_with_sources:
        errors.append(
            "xrashd/NoticePoster.swift: could not extract any notification localization keys; "
            "update Scripts/check-repo-invariants.py if NoticePoster's key declarations changed"
        )
        return

    seen: set[tuple[str, str]] = set()
    for key, source in keys_with_sources:
        if (key, source) in seen:
            continue
        seen.add((key, source))
        if key not in strings:
            errors.append(
                f'{source}: notification key "{key}" is missing from Xrash/Resources/Localizable.xcstrings '
                "(the daemon resolves localizedUserNotificationString against the app's catalogue)"
            )


# ---------------------------------------------------------------------------
# 2. Notification declarations
# ---------------------------------------------------------------------------
def check_notification_declarations(root: Path, errors: list[str]) -> None:
    info_path = root / "Configuration/Xrash-Info.plist"
    info = load_plist(info_path, errors)
    if info is not None and info.get("SBAppUsesLocalNotifications") is not True:
        errors.append(
            "Configuration/Xrash-Info.plist: SBAppUsesLocalNotifications must be true "
            "(system apps receive no notification data provider or Settings page without it)"
        )

    ent_key = "com.apple.private.usernotifications.bundle-identifiers"
    for rel in ("Packaging/Xrash.entitlements", "Packaging/Xrashd.entitlements"):
        ent = load_plist(root / rel, errors)
        if ent is None:
            continue
        identifiers = ent.get(ent_key)
        if not isinstance(identifiers, list) or "wiki.qaq.xrash" not in identifiers:
            errors.append(
                f"{rel}: {ent_key} must include 'wiki.qaq.xrash' "
                "(usernotificationsd refuses platform binaries without it)"
            )


# ---------------------------------------------------------------------------
# 3. Maintainer hook safety & uikittools
# ---------------------------------------------------------------------------
def check_maintainer_hooks(root: Path, errors: list[str]) -> None:
    mkdir_p_re = re.compile(
        r"(?:^|[\s;&|(])mkdir\s+(?:[^;&|\n]*\s)?(?:-[A-Za-z]*p[A-Za-z]*|--parents)(?:[\s;&|)]|$)",
        re.MULTILINE,
    )

    for hook in ("postinst", "prerm", "postrm"):
        rel = f"Packaging/DEBIAN/{hook}"
        path = root / rel
        if not path.is_file():
            errors.append(f"{rel}: maintainer script is missing")
            continue
        code = strip_shell_comments(path.read_text(encoding="utf-8"))
        if mkdir_p_re.search(code):
            errors.append(
                f"{rel}: must not run 'mkdir -p' as root "
                "(leaves intermediate directories like /var/mobile/Documents owned by root on roothide)"
            )
        if hook == "postinst":
            if not re.search(r"\[\s+-L\b", code):
                errors.append(
                    f"{rel}: must guard directory creation against symlinks ('[ -L ...') before mkdir/chown"
                )
            if not re.search(r"\bchown\b[^\n;&|]*\b501:501\b", code):
                errors.append(
                    f"{rel}: must chown created app-data directories to 501:501 (mobile)"
                )

    control_rel = "Packaging/DEBIAN/control"
    control_path = root / control_rel
    if not control_path.is_file():
        errors.append(f"{control_rel}: file is missing")
        return
    control_text = control_path.read_text(encoding="utf-8")
    depends_match = re.search(r"^Depends:\s*(.+)$", control_text, re.MULTILINE)
    if not depends_match:
        errors.append(f"{control_rel}: missing Depends field")
        return
    deps = [entry.strip() for entry in depends_match.group(1).split(",")]
    if not any(re.match(r"^uikittools(?:\s|\(|$)", dep) for dep in deps):
        errors.append(
            f"{control_rel}: Depends must include 'uikittools' "
            "(its dpkg triggers register and unregister Xrash.app)"
        )
    if not any(re.match(r"^com\.icli\.icli\s*\(", dep) for dep in deps):
        errors.append(
            f"{control_rel}: Depends must include 'com.icli.icli' with a version "
            "(the maintainer scripts load xrashd through it)"
        )


# ---------------------------------------------------------------------------
# 4. Cold launch & ExecutableWatch
# ---------------------------------------------------------------------------
def check_cold_launch_and_executable_watch(root: Path, errors: list[str]) -> None:
    xrash_dir = root / "Xrash"
    for swift_file in sorted(xrash_dir.rglob("*.swift")):
        code = strip_swift_comments(swift_file.read_text(encoding="utf-8"), blank_strings=True)
        for match in re.finditer(r"(?<![A-Za-z0-9_])@main\b", code):
            line = code.count("\n", 0, match.start()) + 1
            rel = swift_file.relative_to(root)
            errors.append(
                f"{rel}:{line}: '@main' is forbidden in Xrash/ "
                "(Xrash/main.swift owns manual UIApplicationMain so cold launch clears saved scenes first)"
            )

    main_path = root / "Xrash/main.swift"
    if not main_path.is_file():
        errors.append("Xrash/main.swift: file is missing")
    else:
        main_code = strip_swift_comments(main_path.read_text(encoding="utf-8"), blank_strings=True)
        reset_match = re.search(r"\bSceneRestorationReset\b|\bremoveSavedState\b", main_code)
        ui_main_match = re.search(r"\bUIApplicationMain\s*\(", main_code)
        if not reset_match:
            errors.append(
                "Xrash/main.swift: must invoke SceneRestorationReset before UIApplicationMain "
                "so leftover saved scenes do not restore stale delegates"
            )
        elif not ui_main_match:
            errors.append("Xrash/main.swift: must call UIApplicationMain")
        elif reset_match.start() >= ui_main_match.start():
            errors.append(
                "Xrash/main.swift: SceneRestorationReset must run before UIApplicationMain"
            )

    delegate_path = root / "Xrash/Application/AppDelegate.swift"
    if not delegate_path.is_file():
        errors.append("Xrash/Application/AppDelegate.swift: file is missing")
    else:
        delegate_code = strip_swift_comments(delegate_path.read_text(encoding="utf-8"), blank_strings=True)
        launch_match = re.search(r"\bfunc\s+application\b[^{]*didFinishLaunchingWithOptions[^{]*\{", delegate_code)
        if not launch_match:
            errors.append(
                "Xrash/Application/AppDelegate.swift: missing application(_:didFinishLaunchingWithOptions:)"
            )
        else:
            launch_body = extract_brace_block(delegate_code, launch_match.end() - 1)
            starts_directly = bool(re.search(r"\bExecutableWatch\.start\b", launch_body))
            starts_via_update_notice = bool(re.search(r"\bUpdateNotice\.shared\.startWatching\s*\(", launch_body))
            if starts_via_update_notice:
                notice_path = root / "Xrash/Application/UpdateNotice.swift"
                if not notice_path.is_file():
                    errors.append(
                        "Xrash/Application/UpdateNotice.swift: missing (AppDelegate calls UpdateNotice.shared.startWatching())"
                    )
                else:
                    notice_code = strip_swift_comments(
                        notice_path.read_text(encoding="utf-8"), blank_strings=True
                    )
                    if not re.search(r"\bExecutableWatch\.start\b", notice_code):
                        errors.append(
                            "Xrash/Application/UpdateNotice.swift: startWatching() must start ExecutableWatch"
                        )
            elif not starts_directly:
                errors.append(
                    "Xrash/Application/AppDelegate.swift: didFinishLaunchingWithOptions must start "
                    "ExecutableWatch (directly or via UpdateNotice.shared.startWatching())"
                )

    daemon_dir = root / "xrashd"
    for swift_file in sorted(daemon_dir.rglob("*.swift")):
        code = strip_swift_comments(swift_file.read_text(encoding="utf-8"), blank_strings=True)
        for match in re.finditer(r"\bExecutableWatch\b", code):
            line = code.count("\n", 0, match.start()) + 1
            rel = swift_file.relative_to(root)
            errors.append(
                f"{rel}:{line}: xrashd must never reference ExecutableWatch "
                "(postinst restarts the daemon after unpacking finishes)"
            )


# ---------------------------------------------------------------------------
# 5. Mac Catalyst & signing invariants (also runs under --mac-only)
# ---------------------------------------------------------------------------
def check_mac_catalyst_and_signing(root: Path, errors: list[str]) -> None:
    mac_ent_rel = "Packaging/macOS/Xrash.entitlements"
    mac_ent = load_plist(root / mac_ent_rel, errors)
    if mac_ent is not None and len(mac_ent) > 0:
        keys = ", ".join(sorted(mac_ent.keys()))
        errors.append(
            f"{mac_ent_rel}: must have zero entitlement keys (empty <dict/>), found: {keys} "
            "(macOS refuses to launch an iOS-family Catalyst binary carrying ungranted entitlements)"
        )

    info_path = root / "Configuration/Xrash-Info.plist"
    info = load_plist(info_path, errors)
    if info is not None and info.get("LSSupportsOpeningDocumentsInPlace") is not True:
        errors.append(
            "Configuration/Xrash-Info.plist: LSSupportsOpeningDocumentsInPlace must be true "
            "(macOS Catalyst does not support NO)"
        )

    forbidden_settings = (
        ("INFOPLIST_KEY_LSSupportsOpeningDocumentsInPlace", "must not override LSSupportsOpeningDocumentsInPlace from Xrash-Info.plist"),
        ("DEVELOPMENT_TEAM", "must never be committed to shared xcconfig or project.pbxproj (Mac builds sign ad-hoc or via Developer ID)"),
        ("CODE_SIGN_ENTITLEMENTS", "must never be set in xcconfig or project.pbxproj (entitlements are applied by packaging scripts only)"),
    )

    config_files = sorted((root / "Configuration").glob("*.xcconfig"))
    pbxproj = root / "Xrash.xcodeproj/project.pbxproj"
    if pbxproj.is_file():
        config_files.append(pbxproj)
    else:
        errors.append("Xrash.xcodeproj/project.pbxproj: file is missing")

    for cfg_path in config_files:
        stripped = strip_c_style_comments(cfg_path.read_text(encoding="utf-8"))
        rel = cfg_path.relative_to(root)
        for setting, reason in forbidden_settings:
            for match in re.finditer(rf"\b{setting}\b", stripped):
                line = stripped.count("\n", 0, match.start()) + 1
                errors.append(f"{rel}:{line}: forbidden build setting '{setting}' — {reason}")


# ---------------------------------------------------------------------------
# 6. Runtime backend / no hardcoded packaging flags or install prefix
# ---------------------------------------------------------------------------
def check_runtime_backend_invariants(root: Path, errors: list[str]) -> None:
    forbidden_if_re = re.compile(
        r"^\s*#(?:el)?if\b[^\n]*\b(ROOTHIDE|ROOTLESS|PRIVILEGED)\b",
        re.MULTILINE,
    )

    swift_roots = (
        root / "Xrash",
        root / "xrashd",
        root / "Packages/XrashKit/Sources",
    )
    for base in swift_roots:
        if not base.is_dir():
            continue
        for swift_file in sorted(base.rglob("*.swift")):
            code = strip_swift_comments(swift_file.read_text(encoding="utf-8"), blank_strings=True)
            for match in forbidden_if_re.finditer(code):
                line = code.count("\n", 0, match.start()) + 1
                rel = swift_file.relative_to(root)
                errors.append(
                    f"{rel}:{line}: forbidden compilation condition '{match.group(1)}' — "
                    "backend and packaging layout must be resolved at runtime, never by build flags"
                )

    # No hardcoded /var/jb install prefix in Xrash/ or xrashd/ Swift sources
    # (or in Packages/XrashKit/Sources outside XrashBlame's dpkg rootless path mapper).
    allowed_var_jb = {
        "Packages/XrashKit/Sources/XrashBlame/Blame.swift",
        "Packages/XrashKit/Sources/XrashBlame/DpkgIndex.swift",
    }
    for base in swift_roots:
        if not base.is_dir():
            continue
        for swift_file in sorted(base.rglob("*.swift")):
            rel = swift_file.relative_to(root).as_posix()
            if rel in allowed_var_jb:
                continue
            code = strip_swift_comments(swift_file.read_text(encoding="utf-8"), blank_strings=False)
            for match in re.finditer(r"/var/jb\b", code):
                line = code.count("\n", 0, match.start()) + 1
                errors.append(
                    f"{rel}:{line}: hardcoded '/var/jb' install prefix in Swift — "
                    "derive the install root from the daemon's proc_pidpath handshake instead"
                )


# ---------------------------------------------------------------------------
# 7. Platform-neutral user-facing copy
# ---------------------------------------------------------------------------
def check_platform_neutral_copy(root: Path, errors: list[str]) -> None:
    strings = load_xcstrings(root, errors)
    if strings is None:
        return

    banned_phrases = (
        (re.compile(r"\bthis device\b", re.IGNORECASE), "this device"),
        (re.compile(r"\bas root\b", re.IGNORECASE), "as root"),
        (re.compile(r"\biOS version\b", re.IGNORECASE), "iOS version"),
    )

    for key in sorted(strings.keys()):
        for pattern, label in banned_phrases:
            if pattern.search(key):
                errors.append(
                    f'Xrash/Resources/Localizable.xcstrings: key "{key}" uses platform-specific '
                    f'wording "{label}" — user-facing copy must read naturally on iOS, iPadOS, and macOS'
                )


# ---------------------------------------------------------------------------
# 8. Release & Pages invariants
# ---------------------------------------------------------------------------
def check_release_and_pages(root: Path, errors: list[str]) -> None:
    release_rel = ".github/workflows/release.yml"
    release_path = root / release_rel
    if not release_path.is_file():
        errors.append(f"{release_rel}: file is missing")
    else:
        release_text = release_path.read_text(encoding="utf-8")
        if not re.search(r'^name:\s*(["\']?)Release\1\s*(?:#.*)?$', release_text, re.MULTILINE):
            errors.append(
                f"{release_rel}: top-level workflow name must be 'name: Release' "
                "(so .github/workflows/pages.yml workflow_run triggers after releases)"
            )

    depiction_rel = "Documents/Site/depiction.json"
    depiction_path = root / depiction_rel
    readme_rel = "README.md"
    readme_path = root / readme_rel
    if not depiction_path.is_file():
        errors.append(f"{depiction_rel}: file is missing")
        return
    if not readme_path.is_file():
        errors.append(f"{readme_rel}: file is missing")
        return

    try:
        depiction = json.loads(depiction_path.read_text(encoding="utf-8"))
    except Exception as exc:
        errors.append(f"{depiction_rel}: failed to parse JSON: {exc}")
        return

    header_image = depiction.get("headerImage")
    if not isinstance(header_image, str) or not header_image.strip():
        errors.append(f"{depiction_rel}: missing or empty 'headerImage'")
        return

    header_basename = posixpath.basename(urlparse(header_image).path)
    readme_text = readme_path.read_text(encoding="utf-8")
    readme_image_refs = re.findall(r"!\[[^\]]*\]\(([^)\s]+)", readme_text) + re.findall(
        r'<img[^>]+src=["\']([^"\']+)["\']',
        readme_text,
        re.IGNORECASE,
    )
    readme_basenames = {posixpath.basename(urlparse(ref).path) for ref in readme_image_refs}

    if not header_basename or header_basename not in readme_basenames:
        errors.append(
            f"{depiction_rel}: headerImage '{header_basename}' does not match any banner image "
            f"referenced in {readme_rel} ({sorted(readme_basenames) or 'none found'})"
        )


# ---------------------------------------------------------------------------
# 9. Daemon minimum runtime
# ---------------------------------------------------------------------------
def check_daemon_minimum_runtime(root: Path, errors: list[str]) -> None:
    rel = "xrashd/DaemonServer.swift"
    path = root / rel
    if not path.is_file():
        errors.append(f"{rel}: file is missing")
        return

    code = strip_swift_comments(path.read_text(encoding="utf-8"), blank_strings=True)
    seconds_match = re.search(
        r"\bminimumRuntime\b[^=\n]*=\s*\.seconds\(\s*(\d+)\s*\)",
        code,
    )
    millis_match = re.search(
        r"\bminimumRuntime\b[^=\n]*=\s*\.milliseconds\(\s*(\d+)\s*\)",
        code,
    )

    if seconds_match:
        seconds = int(seconds_match.group(1))
    elif millis_match:
        seconds = int(millis_match.group(1)) / 1000.0
    else:
        errors.append(
            f"{rel}: must declare minimumRuntime (>= 10 seconds) so launchd does not throttle xrashd"
        )
        return

    if seconds < 10:
        errors.append(
            f"{rel}: minimumRuntime is {seconds}s, must be >= 10s "
            "(exiting before launchd's 10s minimum runtime triggers exponential throttling)"
        )

    if len(re.findall(r"\bminimumRuntime\b", code)) < 2:
        errors.append(
            f"{rel}: minimumRuntime is declared but not used when scheduling idle exit"
        )


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Validate Xrash repository invariants.")
    parser.add_argument(
        "--mac-only",
        action="store_true",
        help="Run only Mac Catalyst and signing invariants (needs no device toolchain).",
    )
    parser.add_argument(
        "repo_root",
        nargs="?",
        default=str(Path(__file__).resolve().parent.parent),
        help="Repository root directory (defaults to parent of Scripts/).",
    )
    args = parser.parse_args(argv)
    root = Path(args.repo_root).resolve()

    errors: list[str] = []
    if args.mac_only:
        check_mac_catalyst_and_signing(root, errors)
        scope = "Mac Catalyst & signing"
    else:
        check_notification_keys(root, errors)
        check_notification_declarations(root, errors)
        check_maintainer_hooks(root, errors)
        check_cold_launch_and_executable_watch(root, errors)
        check_mac_catalyst_and_signing(root, errors)
        check_runtime_backend_invariants(root, errors)
        check_platform_neutral_copy(root, errors)
        check_release_and_pages(root, errors)
        check_daemon_minimum_runtime(root, errors)
        scope = "all repository"

    if errors:
        for message in errors:
            print(f"error: {message}", file=sys.stderr)
        return 65

    print(f"ok: {scope} invariants passed")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
