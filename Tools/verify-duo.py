"""Check that both halves of the personal typing trace pipeline are present."""
import argparse
import base64
import plistlib
from pathlib import Path
from zipfile import ZipFile


def verify(read):
    recipient = None
    for directory, executable, marker in (
        ("", "VoiceMill", b"ExportVoiceMillTypingTraces"),
        ("PlugIns/VoiceMillKeyboard.appex/", "VoiceMillKeyboard", b"PersonalTypingTraceStore"),
    ):
        info = plistlib.loads(read(directory + "Info.plist"))
        key = base64.b64decode(info.get("VoiceMillReportRecipient", ""), validate=True)
        if len(key) != 32 or (recipient is not None and recipient != key):
            raise SystemExit(f"{executable}: missing or mismatched personal report recipient")
        recipient = key
        if marker not in read(directory + executable):
            raise SystemExit(f"{executable}: personal typing traces missing, rebuild with make personal-archive")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    parser.add_argument("--options", type=Path)
    args = parser.parse_args()
    if args.options:
        options = plistlib.loads(args.options.read_bytes())
        if options.get("destination", "export") != "export" or options.get("method") not in (
            "release-testing", "debugging", "ad-hoc", "development"
        ):
            raise SystemExit("Duo requires a local device export")
    if args.package.suffix == ".xcarchive":
        app = args.package / "Products/Applications/VoiceMill.app"
        verify(lambda name: (app / name).read_bytes())
    else:
        with ZipFile(args.package) as ipa:
            verify(lambda name: ipa.read("Payload/VoiceMill.app/" + name))
    print("Duo personal app, keyboard traces and matching report recipient verified")


if __name__ == "__main__":
    main()
