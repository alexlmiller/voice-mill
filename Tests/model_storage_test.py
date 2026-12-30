"""Test model routing without network access or real checkout data."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile


with tempfile.TemporaryDirectory() as tmp:
    repo = Path(tmp).resolve() / "checkout"
    source = Path(__file__).resolve().parents[1]
    build = repo / ".build"
    for file in ("Tools/model_storage.py", "scripts/apple-storage.py"):
        (repo / file).parent.mkdir(parents=True)
        shutil.copyfile(source / file, repo / file)

    def run(script, action, *, fail=False, root=repo.parent / "external cache"):
        cmd = [sys.executable, "-B", repo / script, action]
        result = subprocess.run(cmd, env=dict(os.environ, DEV_BUILD_ROOT=str(root)), capture_output=True)
        assert (result.returncode != 0) == fail, result.stderr
        return result.stdout.decode().strip()

    setup = "Tools/model_storage.py"
    storage = "scripts/apple-storage.py"
    scratch = Path(run(storage, "root"))
    run(setup, "models")
    link = build / "models"
    assert link.is_symlink() and link.resolve() == scratch.parent / "voice-mill-models" / scratch.name / "models"
    assert (link.resolve().parent / ".checkout").read_text() == str(repo)
    (link / "input").touch()
    run(setup, "models")
    run(storage, "clean")
    assert not scratch.exists() and (link / "input").is_file()
    (build / "formatter").mkdir()
    run(setup, "formatter")
    assert not (build / "formatter").is_symlink()
    run(setup, "formatter-macos", root=build)
    assert not (build / "formatter-macos").is_symlink()
    shared = repo.parent / "shared"
    shared.mkdir()
    (build / "formatter-macos").symlink_to(shared)
    run(setup, "formatter-macos", fail=True)
    assert not list(shared.iterdir())

print("Model routing, retention, local fallback and shared input protection passed")
