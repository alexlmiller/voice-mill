"""Regression checks for the direct-device export gate."""
import base64
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
from zipfile import ZipFile


def check(package, expected, *options):
    result = subprocess.run(
        [sys.executable, "-B", "Tools/verify-duo.py", package, *options],
        capture_output=True, text=True,
    )
    assert (result.returncode == 0) == expected, result.stderr


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    archive = root / "VoiceMillPersonal.xcarchive"
    app = archive / "Products/Applications/VoiceMill.app"
    keyboard = app / "PlugIns/VoiceMillKeyboard.appex"
    keyboard.mkdir(parents=True)
    recipient = base64.b64encode(bytes(range(32))).decode()
    for folder in (app, keyboard):
        (folder / "Info.plist").write_bytes(plistlib.dumps({"VoiceMillReportRecipient": recipient}))
    (app / "VoiceMill").write_bytes(b"ExportVoiceMillTypingTraces")
    (keyboard / "VoiceMillKeyboard").write_bytes(b"PersonalTypingTraceStore")
    options = root / "options.plist"
    options.write_bytes(plistlib.dumps({"method": "release-testing", "destination": "export"}))
    check(archive, True, "--options", options)
    options.write_bytes(plistlib.dumps({"method": "app-store-connect", "destination": "upload"}))
    check(archive, False, "--options", options)

    ipa = root / "VoiceMill.ipa"
    for path, replacement in [
        (None, None),
        (app / "VoiceMill", b"standard"),
        (keyboard / "VoiceMillKeyboard", b"standard"),
        (app / "Info.plist", plistlib.dumps({})),
        (keyboard / "Info.plist", plistlib.dumps({"VoiceMillReportRecipient": recipient[::-1]})),
        (keyboard / "Info.plist", plistlib.dumps({"VoiceMillReportRecipient": "A" * 43 + "="})),
    ]:
        with ZipFile(ipa, "w") as out:
            for file in app.rglob("*"):
                if file.is_file():
                    out.writestr("Payload/VoiceMill.app/" + str(file.relative_to(app)),
                                 replacement if file == path else file.read_bytes())
        check(ipa, path is None)
print("Duo export checks passed")
