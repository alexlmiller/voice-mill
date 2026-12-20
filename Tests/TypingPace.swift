// Injected by Tools/typing-pace.py only into simulator fixture copies.
private var paceLookup = 0.0
private var paceEdit = 0.0
private var paceSync = 0.0
private func exerciseTyping() {
  guard let owner = field, textDocumentProxy.documentContextBeforeInput?.isEmpty != false,
    textDocumentProxy.documentContextAfterInput?.isEmpty != false
  else { return }
  Task { @MainActor [weak self] in
    guard let self else { return }
    let phrase = "audio queue coffee bookkeeper beautiful vowels"
    func memory() -> Int {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(
        MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
      let rc = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
      }
      return rc == KERN_SUCCESS ? Int(info.phys_footprint / 1024) : -1
    }
    for pass in 0..<6 {
      guard self.field == owner, self.view.window != nil else { return }
      var times = [[Double]]()
      let enabled = pass != 3 && pass != 4
      var opt = Preferences()
      opt.suggestions = enabled
      self.typing.clear()
      self.typing.setup(self.board, opt, storage: false)
      let mem0 = memory()
      var mem1 = mem0
      var failures = 0
      var prefix = ""
      let interval = 0.024
      var due = CACurrentMediaTime()
      for key in phrase {
        let wait = due - CACurrentMediaTime()
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard self.field == owner, self.view.window != nil else { return }
        self.paceLookup = 0
        self.paceEdit = 0
        self.paceSync = 0
        let start = CACurrentMediaTime()
        self.board.type(key == " " ? "space" : String(key))
        let returned = CACurrentMediaTime()
        self.board.layoutIfNeeded()
        let now = CACurrentMediaTime()
        times.append([
          now - start, self.paceLookup, self.paceEdit, self.paceSync, now - returned,
          max(0, start - due),
        ])
        due += interval
        prefix.append(key)
        if self.textDocumentProxy.documentContextBeforeInput?.lowercased().hasSuffix(prefix) != true
        {
          failures += 1
        }
        mem1 = max(memory(), mem1)
      }
      let match = self.textDocumentProxy.documentContextBeforeInput?.lowercased() == phrase
      var line =
        "VM_PERF pass=\(pass) predict=\(enabled) count=\(times.count) ok=\(match) mismatches=\(failures) startKiB=\(mem0) peakKiB=\(mem1)"
      for (i, label) in ["total", "lookup", "edit", "sync", "layout", "late"].enumerated() {
        let samples = times.map { $0[i] }.sorted()
        func ms(_ q: Double) -> String {
          String(format: "%.2f", samples[Int(ceil(Double(samples.count - 1) * q))] * 1000)
        }
        line += " \(label)=\(ms(0.50))/\(ms(0.95))/\(ms(1))"
      }
      NSLog("%@", line)
      if pass == 5 {
        self.typing.clear()
        self.board.show(match ? "Pace passed" : "Pace mismatch")
        return
      }
      guard match else {
        self.board.show("Check pace")
        return
      }
      self.typing.clear()
      for _ in phrase { self.textDocumentProxy.deleteBackward() }
      try? await Task.sleep(for: .milliseconds(220))
      self.syncKeyboard(consumed: true)
    }
  }
}
