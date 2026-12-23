import SwiftUI

struct DictionaryView: View {
  @Bindable var controller: AppController
  @State private var searchText = ""
  @State private var editingRule: Rule?
  @State private var showingNewRule = false
  @State private var draftHeard = ""
  @State private var draftIntended = ""
  @State private var draftPronunciation = ""

  private var filteredRules: [Rule] {
    guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return controller.prefs.rules }
    let q = searchText.lowercased()
    return controller.prefs.rules.filter {
      $0.heard.lowercased().contains(q)
        || $0.intended.lowercased().contains(q)
        || ($0.pronunciation?.lowercased().contains(q) ?? false)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("Dictionary")
            .font(.largeTitle.weight(.bold))
          Text("Custom spellings, product names, acronyms, and phonetic pronunciations protected from rewriting.")
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          draftHeard = ""
          draftIntended = ""
          draftPronunciation = ""
          editingRule = nil
          showingNewRule = true
        } label: {
          Label("Add Entry", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
      }
      .padding(24)

      HStack {
        TextField("Filter dictionary…", text: $searchText)
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 320)
        Spacer()
        Text("\(controller.prefs.rules.count) entries")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 24)
      .padding(.bottom, 12)

      Divider()

      if filteredRules.isEmpty {
        ContentUnavailableView(
          "No Dictionary Entries",
          systemImage: "character.book.closed",
          description: Text("Add names, technical terms, or jargon so Voice Mill always spells them the way you want.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          ForEach(filteredRules) { rule in
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                  Text(rule.heard)
                    .font(.body)
                    .foregroundStyle(.secondary)
                  Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                  Text(rule.intended)
                    .font(.body.weight(.semibold))
                }
                if let pron = rule.pronunciation, !pron.isEmpty {
                  Text("Sounds like: \(pron)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
              Spacer()
              Button("Edit") {
                draftHeard = rule.heard
                draftIntended = rule.intended
                draftPronunciation = rule.pronunciation ?? ""
                editingRule = rule
                showingNewRule = true
              }
              .buttonStyle(.bordered)
              .controlSize(.small)

              Button(role: .destructive) {
                controller.prefs.rules.removeAll { $0.id == rule.id }
              } label: {
                Image(systemName: "trash")
              }
              .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
          }
        }
      }
    }
    .navigationTitle("Dictionary")
    .sheet(isPresented: $showingNewRule) {
      ruleEditorSheet
    }
  }

  private var ruleEditorSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(editingRule == nil ? "New Dictionary Entry" : "Edit Dictionary Entry")
        .font(.headline)

      Form {
        TextField("When heard (e.g. parakeet)", text: $draftHeard)
        TextField("Replace with (e.g. Parakeet)", text: $draftIntended)
        TextField("Optional phonetic hint (e.g. para keet)", text: $draftPronunciation)
      }
      .formStyle(.grouped)

      HStack {
        Spacer()
        Button("Cancel") { showingNewRule = false }
        Button("Save") {
          let heard = draftHeard.trimmingCharacters(in: .whitespacesAndNewlines)
          let intended = draftIntended.trimmingCharacters(in: .whitespacesAndNewlines)
          let pron = draftPronunciation.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !heard.isEmpty, !intended.isEmpty else { return }
          let updated = Rule(
            id: editingRule?.id ?? UUID(),
            heard: heard,
            intended: intended,
            pronunciation: pron.isEmpty ? nil : pron
          )
          if let existing = editingRule,
            let index = controller.prefs.rules.firstIndex(where: { $0.id == existing.id })
          {
            controller.prefs.rules[index] = updated
          } else {
            controller.prefs.rules.insert(updated, at: 0)
          }
          showingNewRule = false
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
        .disabled(
          draftHeard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || draftIntended.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
      }
    }
    .padding(20)
    .frame(width: 440)
  }
}
