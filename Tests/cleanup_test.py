"""Exercise release retention with disposable fixtures only."""
import contextlib
import io
import json
from pathlib import Path
import plistlib
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from Tools.cleanup import APP, cleanup, digest, plan


def fixture(root, channel, n, launched=True):
    directory = root / f"{channel}-{n}"
    archive = directory / "VoiceMill.xcarchive"
    (archive / "Products/Applications/VoiceMill.app").mkdir(parents=True)
    (archive / "dSYMs/VoiceMill.app.dSYM").mkdir(parents=True)
    props = {"CFBundleIdentifier": APP, "CFBundleVersion": str(n)}
    (archive / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": props}))
    ipa = directory / "export/VoiceMill.ipa"
    ipa.parent.mkdir()
    ipa.write_bytes(b"release")
    if channel == "duo":
        file = directory / "duo/verified.json"
        file.parent.mkdir()
        data = dict(app=APP, buildAfter=str(n), launchVerified=launched,
                    processVerified=launched, directExportSHA256=digest(ipa))
    else:
        file = directory / "upload.json"
        data = dict(fileName=ipa.name, fileSize=ipa.stat().st_size, uploaded=True)
    file.write_text(json.dumps(data))
    return ipa


with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
    base = Path(tmp).resolve()
    root = base / ".build"
    old, prev, current = [fixture(root, "duo", n) for n in [9, 10, 11]]
    pending = fixture(root, "duo", 12, launched=False)
    older, latest = [fixture(root, "testflight", n) for n in [7, 8]]
    unrelated = fixture(base, "duo", 1)
    (root / "duo-1").symlink_to(unrelated.parents[1])
    (root / "dd").symlink_to(base)
    for name in ["models", "mac-cache"]:
        (root / name).mkdir()
    cleanup(root, False)
    assert old.exists() and older.exists()
    current.write_bytes(b"bad")
    try:
        cleanup(root, True)
    except ValueError:
        pass
    else:
        raise AssertionError("invalid rollback installer accepted")
    assert old.exists() and older.exists() and (root / "mac-cache").exists()
    current.write_bytes(b"release")
    cleanup(root, True)
    assert all(p.exists() for p in [unrelated, prev, current, latest, pending, root / "models"])
    assert not any(p.exists() for p in [old, older, root / "mac-cache"])
    assert (root / "duo-9/symbols/dSYMs/VoiceMill.app.dSYM").exists()
    assert (root / "duo-9/duo/verified.json").exists()
    assert (root / "testflight-7/VoiceMill.xcarchive/Products/Applications/VoiceMill.app").exists()
    assert not list(plan(root))

print("Cleanup preview, rollback, checksum, symbols, model and symlink protection passed")
