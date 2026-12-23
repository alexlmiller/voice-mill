import SwiftUI

struct SnippetsView: View {
  @Bindable var controller: AppController
  @State private var searchText = ""
  @State private var showingEditor = false
  @State private var editingSnippet: VoiceSnippet?
  @State private var draftTrigger = ""
  @State private var draftExpansion = ""

  private var filteredSnippets: [VoiceSnippet] {
    guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return controller.prefs.snippets }
    let q = searchText.lowercased()
    return controller.prefs.snippets.filter {
      $0.trigger.lowercased().contains(q) || $0.expansion.lowercased().contains(q)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("Snippets")
            .font(.largeTitle.weight(.bold))
          Text("Voice shortcuts that expand short spoken triggers into links, signatures, or multi-line templates verbatim.")
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          draftTrigger = ""
          draftExpansion = ""
          editingSnippet = nil
          showingEditor = true
        } label: {
          Label("Add Snippet", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
      }
      .padding(24)

      HStack {
        TextField("Search snippets…", text: $searchText)
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 320)
        Spacer()
        Text("\(controller.prefs.snippets.count) snippets")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 24)
      .padding(.bottom, 12)

      Divider()

      if filteredSnippets.isEmpty {
        ContentUnavailableView(
          "No Snippets Yet",
          systemImage: "text.badge.plus",
          description: Text("Create triggers like “my calendar link” or “pr checklist” to expand boilerplate with your voice.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          ForEach(filteredSnippets) { snippet in
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text("“\(snippet.trigger)”")
                  .font(.headline)
                  .foregroundStyle(VoiceMillTheme.accent)
                Spacer()
                Button("Edit") {
                  draftTrigger = snippet.trigger
                  draftExpansion = snippet.expansion
                  editingSnippet = snippet
                  showingEditor = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                  controller.prefs.snippets.removeAll { $0.id == snippet.id }
                } label: {
                  Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
              }
              Text(snippet.expansion)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            }
            .padding(.vertical, 6)
          }
        }
      }
    }
    .navigationTitle("Snippets")
    .sheet(isPresented: $showingEditor) {
      snippetEditorSheet
    }
  }

  private var snippetEditorSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(editingSnippet == nil ? "New Voice Snippet" : "Edit Voice Snippet")
        .font(.headline)

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("Spoken Trigger")
            .font(.subheadline.weight(.medium))
          Spacer()
          Text("\(draftTrigger.count)/\(VoiceSnippet.maxTriggerChars)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(draftTrigger.count > VoiceSnippet.maxTriggerChars ? .red : .secondary)
        }
        TextField("e.g. my calendar link", text: $draftTrigger)
          .textFieldStyle(.roundedBorder)
      }

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("Expansion Text")
            .font(.subheadline.weight(.medium))
          Spacer()
          Text("\(draftExpansion.count)/\(VoiceSnippet.maxExpansionChars)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(draftExpansion.count > VoiceSnippet.maxExpansionChars ? .red : .secondary)
        }
        TextEditor(text: $draftExpansion)
          .font(.body)
          .frame(height: 150)
          .padding(6)
          .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
          )
      }

      HStack {
        Spacer()
        Button("Cancel") { showingEditor = false }
        Button("Save") {
          let trigger = String(draftTrigger.trimmingCharacters(in: .whitespacesAndNewlines).prefix(VoiceSnippet.maxTriggerChars))
          let expansion = String(draftExpansion.prefix(VoiceSnippet.maxExpansionChars))
          guard !trigger.isEmpty, !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
          let updated = VoiceSnippet(id: editingSnippet?.id ?? UUID(), trigger: trigger, expansion: expansion)
          if let existing = editingSnippet,
            let idx = controller.prefs.snippets.firstIndex(where: { $0.id == existing.id })
          {
            controller.prefs.snippets[idx] = updated
          } else {
            controller.prefs.snippets.insert(updated, at: 0)
          }
          showingEditor = false
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
        .disabled(
          draftTrigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || draftExpansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || draftTrigger.count > VoiceSnippet.maxTriggerChars
            || draftExpansion.count > VoiceSnippet.maxExpansionChars
        )
      }
    }
    .padding(20)
    .frame(width: 480)
  }
}
