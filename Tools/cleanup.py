"""Reclaim disposable Voice Mill outputs in this checkout only."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil

def configured_app():
    if os.getenv("VOICEMILL_BASE_ID"):
        return os.environ["VOICEMILL_BASE_ID"]
    local_cfg = Path(__file__).resolve().parents[1] / ".local/config.json"
    if local_cfg.is_file():
        data = json.loads(local_cfg.read_text())
        if data.get("bundle_id"):
            return data["bundle_id"]
    return "org.example.voicemill"

APP = configured_app()
PRESERVED = ("formatter", "formatter-macos", "models")
CACHES = ("dd", "mac-cache", "English", "export", "duo-export",
          "VoiceMill.xcarchive", "VoiceMillPersonal.xcarchive", "VoiceMillMac.xcarchive", "model-releases")
DISPOSABLE_FILES = ("TestFlight.plist",)
TESTS = ("check", "conventions", "drafts", "lifecycle-tests", "model-input", "model-store-tests",
         "practice", "report-tests", "routing-tests", "format-tests", "mac-tests", "taps",
         "voice-tests", "words", "touch", "shadow", "spatial", "context-slips")
LAB_PREFIXES = ("decoder-", "format-")


def local(path):
    # Skip redirected release directories, including symlinked parents.
    return path.exists() and path.resolve() == path


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def releases(root, channel):
    for directory in root.glob(channel + "-*"):
        match = re.fullmatch(channel + r"-([1-9][0-9]*)", directory.name)
        if not match:
            continue
        version = match[1]
        ipa = directory / "export/VoiceMill.ipa"
        archive = directory / "VoiceMill.xcarchive"
        app = archive / "Products/Applications/VoiceMill.app"
        receipt = directory / ("duo/verified.json" if channel == "duo" else "upload.json")
        if not all(local(p) for p in (ipa, app, receipt, archive / "Info.plist", archive / "dSYMs")):
            continue
        if not ipa.is_file() or not app.is_dir() or not any((archive / "dSYMs").glob("*.dSYM")):
            continue
        props = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
        if props.get("CFBundleIdentifier") != APP or props.get("CFBundleVersion") != version:
            continue
        data = json.loads(receipt.read_text())
        if channel == "duo":
            if data.get("app") != APP or data.get("buildAfter") != version:
                continue
            if digest(ipa) != data.get("directExportSHA256"):
                raise ValueError(f"Installer checksum mismatch in {directory}")
            verified = data.get("launchVerified") and data.get("processVerified")
        else:
            verified = (data.get("uploaded") is True and data.get("fileName") == ipa.name
                        and data.get("fileSize") == ipa.stat().st_size)
            if not verified:
                continue
        yield int(version), verified, ipa, app


def versioned_dirs(root, prefix):
    for directory in sorted(root.glob(prefix + "*")):
        match = re.fullmatch(re.escape(prefix) + r"([1-9][0-9]*)", directory.name)
        if match and local(directory) and directory.is_dir():
            yield int(match[1]), directory


def plan(root, include_all=False):
    for name in CACHES:
        path = root / name
        if local(path) and path.is_dir():
            yield path
    for name in DISPOSABLE_FILES + TESTS:
        path = root / name
        if local(path) and path.is_file():
            yield path
    for prefix in LAB_PREFIXES:
        for _, directory in versioned_dirs(root, prefix):
            yield directory
    if include_all:
        for channel in ("duo", "testflight"):
            for _, directory in versioned_dirs(root, channel + "-"):
                yield directory
        for name in PRESERVED:
            path = root / name
            if local(path) and path.is_dir():
                yield path
        return
    for channel, keep in [("duo", 2), ("testflight", 1)]:
        builds = sorted(releases(root, channel), reverse=True)
        good = [n for n, verified, _, _ in builds if verified]
        if len(good) >= keep:
            for number, _, ipa, app in builds:
                if number < good[keep - 1]:
                    if channel == "duo":
                        if (ipa.parents[1] / "symbols").exists():
                            continue
                        yield app
                    yield ipa
        all_dirs = sorted(versioned_dirs(root, channel + "-"), reverse=True)
        if len(all_dirs) > 1:
            newest = all_dirs[0][0]
            receipt_rel = "duo/verified.json" if channel == "duo" else "upload.json"
            for number, directory in all_dirs:
                if number >= newest:
                    continue
                if (directory / receipt_rel).exists() or (directory / "symbols").exists():
                    continue
                yield directory


def cleanup(root, apply, include_all=False):
    # Validate both sets before removing anything. Preserve dSYMs, receipts,
    # reports, signing settings, models, formatter runtimes and retained
    # TestFlight archives unless --all is explicitly passed.
    paths = list(plan(root, include_all=include_all))
    for path in paths:
        print("Removing" if apply else "Would remove", path.relative_to(root))
        if apply and local(path):
            if path.is_dir():
                shutil.rmtree(path)
                if path.name == "VoiceMill.app":
                    # Don't leave a partial bundle that looks exportable.
                    path.parents[2].rename(path.parents[3] / "symbols")
            else:
                path.unlink()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument(
        "--all",
        dest="include_all",
        action="store_true",
        help="Also remove cached formatter runtimes, downloaded models, and retained release directories",
    )
    args = parser.parse_args()
    cleanup(Path(__file__).resolve().parents[1] / ".build", args.apply, include_all=args.include_all)
