"""Fail closed if tracked or staged files contain secrets, local paths, or personal data."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
FORBIDDEN_SUFFIXES = (".mobileprovision", ".provisionprofile", ".p8", ".p12", ".pfx", ".pem",
                      ".key", ".cer", ".ipa", ".vmreport", ".wav")
FORBIDDEN_PREFIXES = (".local/", ".build/", ".worktrees/")
SKIP_CONTENT_PATHS = {"VoiceMill.xcodeproj/project.pbxproj", "Tools/check-privacy.py"}
TEXT_SUFFIXES = {".swift", ".py", ".sh", ".md", ".txt", ".json", ".plist", ".entitlements",
                 ".xcprivacy", ".mjs", ".html", ".yml", ".yaml", ".xcconfig", ".csv", ""}
GENERIC_PATTERNS = [
    ("local-path", re.compile(r"(?:/Users/|/home/|/Volumes/|~/)(?!example\b)")),
    ("private-key", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("token", re.compile(r"\b(?:github_pat_|gh[pousr]_|xox[baprs]-|AKIA[0-9A-Z]{16}|sk-[\w-]{16,})")),
    ("email", re.compile(r"(?i)(?<![A-Za-z0-9._%+-])(?!feedback@blackboxin\.com\b)[\w.+-]+@(?!example\.(?:com|org|net|invalid)\b|users\.noreply\.github\.com\b|openai\.com\b)[\w.-]+\.[a-z]{2,}\b")),
]


def load_local_rules():
    cfg = ROOT / ".local/privacy.json"
    if not cfg.is_file():
        return [], []
    data = json.loads(cfg.read_text())
    patterns = [(name, re.compile(expr)) for name, expr in data.get("patterns", {}).items()]
    literals = [(name, val) for name, val in data.get("literals", {}).items() if val]
    return patterns, literals


def tracked_files(staged):
    cmd = ["git", "-C", str(ROOT)]
    if staged:
        cmd += ["diff", "--cached", "--name-only", "--diff-filter=ACMR"]
    else:
        cmd += ["ls-files", "--cached", "--others", "--exclude-standard"]
    out = subprocess.check_output(cmd, text=True)
    return [line for line in out.splitlines() if line]


def read_blob(path, staged):
    if staged:
        return subprocess.check_output(["git", "-C", str(ROOT), "show", ":" + path])
    return (ROOT / path).read_bytes()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--staged", action="store_true", help="Check only staged changes")
    args = parser.parse_args()

    local_patterns, local_literals = load_local_rules()
    all_patterns = GENERIC_PATTERNS + local_patterns
    findings = []

    for rel in tracked_files(args.staged):
        if rel.startswith(FORBIDDEN_PREFIXES) or rel.endswith(FORBIDDEN_SUFFIXES) or rel == "Local.xcconfig":
            findings.append((rel, 0, "forbidden-path", rel))
            continue
        if rel in SKIP_CONTENT_PATHS:
            continue
        p = Path(rel)
        if p.suffix.lower() not in TEXT_SUFFIXES and p.name != "Makefile":
            continue
        raw = read_blob(rel, args.staged)
        if b"\x00" in raw:
            continue
        text = raw.decode("utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), 1):
            for name, pat in all_patterns:
                m = pat.search(line)
                if m:
                    findings.append((rel, lineno, name, line.strip()[:100]))
            for name, lit in local_literals:
                if lit in line:
                    findings.append((rel, lineno, name, line.strip()[:100]))

    if findings:
        print(f"Privacy check failed ({len(findings)} finding(s)):")
        for rel, lineno, kind, snippet in findings[:30]:
            loc = f"{rel}:{lineno}" if lineno else rel
            print(f"  [{kind}] {loc}: {snippet}")
        return 1
    scope = "staged files" if args.staged else "tracked files"
    extra = " (+ .local/privacy.json)" if (local_patterns or local_literals) else ""
    print(f"Privacy check passed for {scope}{extra}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
