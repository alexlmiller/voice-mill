"""Package verified on-device speech models as Apple Archives (.aar) and write Shared/ModelCatalog.json."""
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
RELEASE_TAG = "models-v1"
SPECS = [
    (
        "parakeet",
        ROOT / "Tools/model.json",
        ROOT / ".build/models/parakeet",
        "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve",
    ),
    (
        "nemotron",
        ROOT / "Tools/nemotron.json",
        ROOT / ".build/models/nemotron",
        "https://huggingface.co/mattt/nemotron-3.5-asr-streaming-0.6b-coreml/resolve",
    ),
    (
        "fluid-speech-pro",
        ROOT / "Tools/fluid-speech-pro.json",
        ROOT / ".build/models/fluid-speech-pro",
        "https://huggingface.co/FluidVoice-Labs/fluid-speech-pro-coreml/resolve",
    ),
    (
        "fluid-speech-mini",
        ROOT / "Tools/fluid-speech-mini.json",
        ROOT / ".build/models/fluid-speech-mini",
        "https://huggingface.co/FluidVoice-Labs/fluid-speech-mini-coreml/resolve",
    ),
]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_directory(directory: Path, manifest: dict) -> None:
    expected = manifest["files"]
    actual = {str(p.relative_to(directory)) for p in directory.rglob("*") if p.is_file()}
    if actual != set(expected):
        raise SystemExit(f"Model file set differs from manifest in {directory}")
    for rel, want in expected.items():
        got = sha256_file(directory / rel)
        if got != want:
            raise SystemExit(f"Unexpected digest for {directory.name}/{rel}: {got} != {want}")


def main() -> None:
    out_dir = ROOT / ".build/model-releases"
    out_dir.mkdir(parents=True, exist_ok=True)
    catalog_models = []
    checksum_lines = []

    for model_id, manifest_path, source_dir, source_root in SPECS:
        manifest = json.loads(manifest_path.read_text())
        verify_directory(source_dir, manifest)
        revision = manifest["revision"]
        archive_name = f"{model_id}-{revision[:8]}.aar"
        archive_path = out_dir / archive_name
        tmp_path = out_dir / (archive_name + ".tmp")
        if tmp_path.exists():
            tmp_path.unlink()
        subprocess.run(
            [
                "aa", "archive",
                "-d", str(source_dir),
                "-o", str(tmp_path),
                "-a", "lzfse",
                "-b", "4m",
                "-exclude-field", "attr,xat,acl",
                "-exclude-name", ".DS_Store",
            ],
            check=True,
        )
        tmp_path.replace(archive_path)
        digest = sha256_file(archive_path)
        size = archive_path.stat().st_size
        checksum_lines.append(f"{digest}  {archive_name}")
        catalog_models.append({
            "id": model_id,
            "revision": revision,
            "archive": archive_name,
            "archiveSHA256": digest,
            "archiveBytes": size,
            "sourceBaseURL": f"{source_root}/{revision}",
            "files": manifest["files"],
        })
        print(f"Packaged {archive_name}: {size / (1024 * 1024):.1f} MiB  sha256={digest}")

    (out_dir / "SHA256SUMS.txt").write_text("\n".join(checksum_lines) + "\n")
    catalog = {
        "releaseTag": RELEASE_TAG,
        "models": catalog_models,
    }
    catalog_path = ROOT / "Shared/ModelCatalog.json"
    catalog_path.write_text(json.dumps(catalog, indent=2, sort_keys=False) + "\n")
    print(f"Wrote {catalog_path}")


if __name__ == "__main__":
    main()
