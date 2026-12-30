"""Keep new model inputs beside disposable Apple scratch, outside its cleanup scope."""
from pathlib import Path
import subprocess
import sys

REPO = Path(__file__).resolve().parents[1]


def prepare(name):
    if name not in {"models", "formatter", "formatter-macos"}:
        raise ValueError(name)
    build = REPO / ".build"
    if build.is_symlink():
        raise SystemExit("Refusing to download through a redirected .build directory")
    link = build / name
    if link.is_dir() and not link.is_symlink():
        return  # Keep existing inputs in place, even after changing build volumes.

    helper = REPO / "scripts/apple-storage.py"
    scratch = Path(subprocess.check_output([sys.executable, helper, "root"], text=True).rstrip("\n"))
    if scratch.parent == build:
        if link.is_symlink():
            raise SystemExit(f"Reconnect the original model volume before fetching {name}")
        return  # The existing fetchers create their local directories.

    cache = scratch.parent.resolve() / "voice-mill-models" / scratch.name / name
    if cache.resolve() != cache or (link.is_symlink() and link.readlink() != cache):
        raise SystemExit(f"Refusing to download through a redirected {name} cache")
    if cache.exists() and not link.is_symlink() and any(cache.iterdir()):
        raise SystemExit(f"Inspect existing model inputs before linking {cache}")
    build.mkdir(exist_ok=True)
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    marker = cache.parent / ".checkout"
    try:
        with marker.open("x") as file:
            file.write(str(REPO))
    except FileExistsError:
        if marker.is_symlink() or not marker.is_file() or marker.read_text() != str(REPO):
            raise SystemExit(f"Unexpected model owner in {cache.parent}")
    if not link.is_symlink():
        link.symlink_to(cache, target_is_directory=True)


if __name__ == "__main__":
    prepare(sys.argv[1])
