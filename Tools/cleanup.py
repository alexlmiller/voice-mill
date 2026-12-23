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
CACHES = ("dd", "mac-cache")
TESTS = ("check", "conventions", "drafts", "model-input", "model-store-tests", "practice", "report-tests",
         "routing-tests", "format-tests", "mac-tests", "taps", "voice-tests", "words", "touch", "shadow", "spatial", "context-slips")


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


def plan(root):
    for name in CACHES + TESTS:
        path = root / name
        if local(path) and (path.is_dir() if name in CACHES else path.is_file()):
            yield path
    for channel, keep in [("duo", 2), ("testflight", 1)]:
        builds = sorted(releases(root, channel), reverse=True)
        good = [n for n, verified, _, _ in builds if verified]
        if len(good) < keep:
            continue
        for number, _, ipa, app in builds:
            if number < good[keep - 1]:
                if channel == "duo":
                    if (ipa.parents[1] / "symbols").exists():
                        continue
                    yield app
                yield ipa


def cleanup(root, apply):
    # Validate both sets before removing anything. Preserve dSYMs, receipts,
    # reports, signing settings, models and the complete TestFlight archives.
    paths = list(plan(root))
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
    args = parser.parse_args()
    cleanup(Path(__file__).resolve().parents[1] / ".build", args.apply)
