import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DictionaryView: View {
  @Bindable var controller: AppController
  @State private var searchText = ""
  @State private var editingRule: Rule?
  @State private var showingNewRule = false
  @State private var draftHeard = ""
  @State private var draftIntended = ""
  @State private var draftPronunciation = ""
  @State private var transferBanner: String?
  @State private var transferError: String?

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
        HStack(spacing: 8) {
          Button {
            importDictionaryJSON()
          } label: {
            Label("Import…", systemImage: "square.and.arrow.down")
          }
          .buttonStyle(.bordered)

          Button {
            exportDictionaryJSON()
          } label: {
            Label("Export…", systemImage: "square.and.arrow.up")
          }
          .buttonStyle(.bordered)
          .disabled(controller.prefs.rules.isEmpty)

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
      }
      .padding(24)

      if let banner = transferBanner {
        HStack(spacing: 8) {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(VoiceMillTheme.accent)
          Text(banner)
            .font(.caption.weight(.medium))
          Spacer()
          Button {
            transferBanner = nil
          } label: {
            Image(systemName: "xmark")
              .font(.caption2)
          }
          .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(VoiceMillTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
      }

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
    .alert("Dictionary Import / Export Failed", isPresented: Binding(
      get: { transferError != nil },
      set: { if !$0 { transferError = nil } }
    )) {
      Button("OK") { transferError = nil }
    } message: {
      Text(transferError ?? "")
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
          if let existing = editingRule {
            var remaining = controller.prefs.rules
            remaining.removeAll {
              $0.id == existing.id || $0.normalizedHeardKey == updated.normalizedHeardKey
            }
            remaining.insert(updated, at: 0)
            controller.prefs.rules = Rule.deduplicated(remaining)
          } else {
            var rules = controller.prefs.rules
            rules.removeAll { $0.normalizedHeardKey == updated.normalizedHeardKey }
            rules.insert(updated, at: 0)
            controller.prefs.rules = Rule.deduplicated(rules)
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

  private func exportDictionaryJSON() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.json]
    panel.nameFieldStringValue = "voicemill-dictionary.json"
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let data = try Rule.encodeJSON(controller.prefs.rules)
      try data.write(to: url, options: .atomic)
      transferBanner = "Exported \(Rule.deduplicated(controller.prefs.rules).count) entries to \(url.lastPathComponent)."
    } catch {
      transferError = error.localizedDescription
    }
  }

  private func importDictionaryJSON() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let data = try Data(contentsOf: url)
      let imported = try Rule.decodeJSON(data)
      let merged = Rule.merged(existing: controller.prefs.rules, incoming: imported)
      controller.prefs.rules = merged.rules
      transferBanner = "Imported \(imported.count) entries (\(merged.added) added, \(merged.updated) updated)."
    } catch {
      transferError = "Could not read dictionary JSON: \(error.localizedDescription)"
    }
  }
}
