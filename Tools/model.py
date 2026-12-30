"""Verify the exact files shipped to the device, or restore the pinned model locally."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
from zipfile import ZipFile

parser = argparse.ArgumentParser()
parser.add_argument("--fetch", action="store_true")
parser.add_argument("--ipa", type=Path)
parser.add_argument("--nemotron", action="store_true")
parser.add_argument("--fluid", action="store_true")
parser.add_argument("--fluid-mini", action="store_true")
args = parser.parse_args()
if args.fetch and not args.ipa:
    from model_storage import prepare
    prepare("models")
manifest = json.loads(Path("Tools/model.json").read_text())
base = Path(".build/models/parakeet")
source = "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve/" + manifest["revision"]
prefix = "Payload/VoiceMill.app/PlugIns/VoiceMillSpeech.appex/parakeet/"
if args.nemotron:
    manifest = json.loads(Path("Tools/nemotron.json").read_text())
    base = base.with_name("nemotron")
    source = "https://huggingface.co/mattt/nemotron-3.5-asr-streaming-0.6b-coreml/resolve/" + manifest["revision"]
    prefix = prefix.replace("parakeet/", "nemotron/")
elif args.fluid:
    manifest = json.loads(Path("Tools/fluid-speech-pro.json").read_text())
    base = base.with_name("fluid-speech-pro")
    source = "https://huggingface.co/FluidVoice-Labs/fluid-speech-pro-coreml/resolve/" + manifest["revision"]
    prefix = "VoiceMillMac.app/Contents/Resources/fluid-speech-pro/"
elif args.fluid_mini:
    manifest = json.loads(Path("Tools/fluid-speech-mini.json").read_text())
    base = base.with_name("fluid-speech-mini")
    source = "https://huggingface.co/FluidVoice-Labs/fluid-speech-mini-coreml/resolve/" + manifest["revision"]
    prefix = "Payload/VoiceMill.app/PlugIns/VoiceMillSpeech.appex/fluid-speech-mini/"
archive = ZipFile(args.ipa) if args.ipa else None

def digest(stream):
    hash = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024*1024),b""):
        hash.update(chunk)
    return hash.hexdigest()

for name, sha in manifest["files"].items():
    file = base / name
    if not archive and args.fetch and not file.exists():
        file.parent.mkdir(parents=True, exist_ok=True)
        pending = file.with_suffix(".partial")
        subprocess.run(["curl","--proto","=https","--retry","2","-fsSL",source+"/"+name+"?download=true","-o",str(pending)],check=True)
        with pending.open("rb") as stream:
            if digest(stream) != sha:
                raise SystemExit(f"Bad download: {name}")
        pending.replace(file)
    with (archive.open(prefix+name) if archive else file.open("rb")) as stream:
        if digest(stream) != sha:
            raise SystemExit(f"Unexpected digest: {name}")
if archive:
    names = {n[len(prefix):] for n in archive.namelist() if n.startswith(prefix) and not n.endswith("/")}
else:
    names = {str(p.relative_to(base)) for p in base.rglob("*") if p.is_file()}
if names != set(manifest["files"]):
    raise SystemExit("Model file set differs from manifest")
print("Verified",len(names),base.name, "files",args.ipa or base)
