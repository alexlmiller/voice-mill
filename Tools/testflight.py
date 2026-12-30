"""Export and verify a tester-neutral TestFlight IPA using local signing settings."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def check(ok, message):
    if not ok:
        raise SystemExit(message)


def load_config(path):
    cfg_path = Path(path)
    check(cfg_path.is_file(), f"Missing local release config: {cfg_path}")
    return json.loads(cfg_path.read_text())


def verify(ipa, cfg, *, internal=False):
    bundle = cfg["bundle_id"]
    team = cfg["team_id"]
    targets = {"VoiceMill": "", "VoiceMillKeyboard": ".keyboard", "VoiceMillSpeech": ".speech"}
    version = re.search(r'CURRENT_PROJECT_VERSION="(\d+)"', (ROOT / "Tools/project.py").read_text())[1]
    markers = [m.encode() for m in cfg.get("forbidden_markers", []) if m]
    markers.extend([
        b"ExportVoiceMillFeedback",
        b"ExportVoiceMillTypingTraces",
        b"PersonalTypingTraceStore",
        b"personal-typing-traces.bin",
        b".vmtraces",
        b"calibration-result",
        b"report-probe",
        b"format-probe",
    ])

    scratch = subprocess.check_output([sys.executable, ROOT / "scripts/apple-storage.py", "root"], text=True).rstrip("\n")
    with tempfile.TemporaryDirectory(dir=scratch) as tmp:
        with zipfile.ZipFile(ipa) as archive:
            for name in archive.namelist():
                check(
                    not name.endswith((".vmreport", ".vmtraces", "personal-typing-traces.bin", ".wav", "apple-trace.txt")),
                    "Unexpected fixture",
                )
        subprocess.run(["ditto", "-x", "-k", str(ipa), tmp], check=True)
        app = Path(tmp) / "Payload/VoiceMill.app"
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
        for target, suffix in targets.items():
            root = app if not suffix else app / "PlugIns" / (target + ".appex")
            info_bytes = (root / "Info.plist").read_bytes()
            info = plistlib.loads(info_bytes)
            check(info["CFBundleIdentifier"] == bundle + suffix, target + " bundle mismatch")
            check(info["CFBundleVersion"] == version, "Unmatched build number")
            check(info.get("VoiceMillBaseID") == bundle, target + " VoiceMillBaseID mismatch")
            check(info.get("VoiceMillAppGroup") == "group." + bundle, target + " VoiceMillAppGroup mismatch")
            check(str(info.get("VoiceMillModelBaseURL", "")).startswith("https://"),
                  target + " missing HTTPS VoiceMillModelBaseURL")
            check((root / "ModelCatalog.json").read_bytes() ==
                  (ROOT / "Shared/ModelCatalog.json").read_bytes(), target + " missing or stale ModelCatalog.json")
            if not suffix or "TFInternalTestingOnly" in info:
                check(info.get("TFInternalTestingOnly", False) is internal,
                      target + " wrong TestFlight audience")
            if suffix != ".speech":
                check(info.get("VoiceMillReportRecipient", "") == "",
                      target + " must not ship personal report recipient")
                check(info.get("VoiceMillTimeZone", "GMT") == "GMT",
                      target + " must use neutral GMT timezone")
            if not suffix:
                for filename, expected in [
                    ("model.int8.onnx", "9d611f445fe4a46186080fe161be6059d87d72eb88d3a8cb00c1a06e83a6067e"),
                    ("bpe.vocab", "e118b7ad88c54db562517df49e1cffd4836d166c34fb190fd311d7f34eb238f5"),
                ]:
                    check(hashlib.sha256((root / filename).read_bytes()).hexdigest() == expected,
                          target + " wrong formatting resource " + filename)
                check((root / "FormatNotices.txt").read_bytes() ==
                      (ROOT / ".build/formatter/FormatNotices.txt").read_bytes(), "Missing licenses")
            if suffix == ".keyboard":
                for filename in ("model.int8.onnx", "bpe.vocab"):
                    check(not (root / filename).exists(),
                          target + " must not ship unused formatting resource " + filename)
                check(hashlib.sha256((root / "English/context_model.bin").read_bytes()).hexdigest()
                      == "16aa7f82f71ab07e41f5f5d77e0f7298a35c09f45ebc429766af94b596f17ace",
                      "Wrong context model")
            if suffix == ".speech":
                for model_dir in ("parakeet", "nemotron", "fluid-speech-pro", "fluid-speech-mini"):
                    check(not (root / model_dir).exists(),
                          target + " must not bundle downloadable model " + model_dir)
            binary = (root / target).read_bytes()
            for marker in markers:
                check(marker not in binary and marker not in info_bytes,
                      target + " contains personal or debug settings")
            entitlements = plistlib.loads(subprocess.check_output(
                ["codesign", "-d", "--entitlements", ":-", str(root)], stderr=subprocess.DEVNULL))
            profile = plistlib.loads(subprocess.check_output(
                ["security", "cms", "-D", "-i", str(root / "embedded.mobileprovision")]))
            check("ProvisionedDevices" not in profile, "Device-limited profile")
            for ent in [entitlements, profile["Entitlements"]]:
                check(ent.get("application-identifier") == team + "." + bundle + suffix,
                      "Wrong application identifier")
                check(ent.get("beta-reports-active") and not ent.get("get-task-allow"),
                      "Expected distribution signing")
                check(ent.get("com.apple.security.application-groups") == ["group." + bundle],
                      target + " missing App Group entitlement")
                if suffix == ".keyboard":
                    check(ent.get("inter-app-audio"), "Missing keyboard audio entitlement")
            if suffix != ".speech":
                check(entitlements["keychain-access-groups"] == [team + "." + bundle + ".shared"],
                      "Wrong Keychain group")
            print(target, version, "distribution and privacy checks passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", default=str(ROOT / ".local/config.json"))
    parser.add_argument("--verify-internal", action="store_true")
    parser.add_argument("--ipa", help="Verify an existing IPA without exporting")
    args = parser.parse_args()

    cfg = load_config(args.config)
    folder = ROOT / ".build"
    if args.verify_internal:
        verify(Path(args.ipa) if args.ipa else folder / "export/VoiceMill.ipa", cfg, internal=True)
        return
    if args.ipa:
        verify(Path(args.ipa), cfg, internal=False)
        return

    subprocess.run([sys.executable, ROOT / "scripts/apple-storage.py", "check"], check=True)
    export_plist = ROOT / cfg["testflight_export_plist"]
    options = plistlib.loads(export_plist.read_bytes())
    check(options["method"] == "app-store-connect" and options["destination"] == "export",
          "Expected local App Store Connect export")
    options["testFlightInternalTestingOnly"] = False
    path = folder / "TestFlight.plist"
    path.write_bytes(plistlib.dumps(options))
    subprocess.run([
        "xcodebuild", "-exportArchive",
        "-archivePath", str(folder / "VoiceMill.xcarchive"),
        "-exportPath", str(folder / "export"),
        "-exportOptionsPlist", str(path),
    ], check=True)
    verify(folder / "export/VoiceMill.ipa", cfg, internal=False)


if __name__ == "__main__":
    main()
