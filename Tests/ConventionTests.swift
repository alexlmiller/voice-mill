import Foundation

@main enum ConventionTests {
  static func main() {
    for line in [
      "", "   ", "Hello. ", "Really? ", "Yes! “", "He said “Hi.” ", "hello\n", "word\n   (", "... ",
      "OK!  ",
    ] {
      precondition(Conventions.upper(line, mode: .sentences), line)
      precondition(!Conventions.upper(line, mode: .off))
    }
    for line in [
      "Hello ", "hello, ", "www.site.", "3.14", "that's ", "hello. T", "https://foo.com/",
    ] {
      precondition(!Conventions.upper(line, mode: .sentences), line)
      precondition(Conventions.upper(line, mode: .all))
    }
    precondition(Conventions.upper("Evan ", mode: .words))
    precondition(!Conventions.upper("Evan", mode: .words))
    for value in ["Hello", "Steve”", "(done)", "7", "🙂"] {
      precondition(Conventions.canEnd(value, after: ""))
    }
    for value in [
      "", "  ", "no?", "wow!", "test.", "a,", "a:", "www.test", "example@domain.com",
      "https://site.org",
    ] { precondition(!Conventions.canEnd(value, after: "")) }
    precondition(!Conventions.canEnd("Foo", after: "bar"))
    var s = PeriodShortcut()
    let field = UUID()
    let a = Boundary(field: field, before: "Hi ", after: "")
    let b = Boundary(field: field, before: "Hi. ", after: "")
    let other = Boundary(field: UUID(), before: "Hi ", after: "")
    for (key, position, time, outcome) in [
      (" ", a, 0.2, PeriodShortcut.Action.period), (" ", a, 0.75, .normal), (" ", b, 0.2, .normal),
      (" ", other, 0.2, .normal), ("h", a, 0.2, .normal),
    ] {
      s.rememberSpace(a, at: 1)
      precondition(s.action(key, at: position, before: "Hi ", after: "", now: 1 + time) == outcome)
      precondition(s.action(key, at: a, before: "Hi ", after: "", now: 1.3) == .normal)
    }
    s.rememberPeriod(b)
    precondition(s.action("delete", at: b, before: "Hi. ", after: "", now: 2) == .undo)
    precondition(Conventions.quote("'", before: "can't") == "’")
    precondition(Conventions.quote("\"", before: "Hi ") == "“")
    print("Case, quotes, double-space eligibility, timing, field ownership and undo passed")
  }
}
