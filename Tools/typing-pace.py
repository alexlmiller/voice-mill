"""Instrument a disposable simulator checkout, never the working tree."""
from pathlib import Path
import sys
root = Path(__file__).resolve().parent.parent
target = Path(sys.argv[1]).resolve()
assert target.parent == root / ".build" and target.name.startswith("bench-")
path = target / "Keyboard/Keyboard.swift"
assert path.resolve() == path
text = path.read_text()
assert "VM_PERF" not in text
a = text.index("    private func exerciseTyping()")
b = text.index("    private func sampleAudio()",a)
text = text[:a] + (root/"Tests/TypingPace.swift").read_text() + text[b:]
text = text.replace('    defer { syncKeyboard(consumed: true) }', '''    defer {
      let start = CACurrentMediaTime()
      syncKeyboard(consumed: true)
      paceSync += CACurrentMediaTime() - start
    }''',1)
s = '    if !typing.handle(value, proxy: p, tracking: window != nil) { edit(value) }'
assert s in text
text = text.replace(s, '''    let started = CACurrentMediaTime()
    let handled = typing.handle(value, proxy: p, tracking: window != nil)
    let ready = CACurrentMediaTime()
    if !handled { edit(value) }
    paceLookup += ready - started
    paceEdit += CACurrentMediaTime() - ready''')
path.write_text(text)
