import SwiftUI

struct StylesView: View {
  @Bindable var controller: AppController

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Styles")
            .font(.largeTitle.weight(.bold))
          Text("Automatically adapt formatting, punctuation, and tone to the app you're writing in.")
            .foregroundStyle(.secondary)
        }

        // Global quick override bar
        HStack {
          Label("Active Mode", systemImage: "wand.and.stars")
            .font(.headline)
          Spacer()
          Picker("Active Mode", selection: $controller.prefs.styles.manualPreset) {
            ForEach(QuickStylePreset.allCases) { preset in
              Text(preset.title).tag(preset)
            }
          }
          .labelsHidden()
          .frame(width: 220)
        }
        .padding(14)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        if controller.prefs.styles.manualPreset != .auto {
          Text("Manual override is active. Switch Active Mode back to “Auto by App” to use per-category styles below.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        // Four Wispr-style app category cards
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
          ForEach(AppCategory.allCases) { category in
            categoryCard(category)
          }
        }
        .opacity(controller.prefs.styles.manualPreset == .auto ? 1.0 : 0.65)
      }
      .padding(24)
    }
    .navigationTitle("Styles")
  }

  private func categoryCard(_ category: AppCategory) -> some View {
    let binding = Binding<StyleProfile>(
      get: { controller.prefs.styles.profile(for: category) },
      set: { controller.prefs.styles.setProfile($0, for: category) }
    )

    return VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        Image(systemName: category.symbol)
          .font(.title3)
          .foregroundStyle(VoiceMillTheme.accent)
          .frame(width: 24)
        VStack(alignment: .leading, spacing: 2) {
          Text(category.title).font(.headline)
          Text(category.examples)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      Divider()

      Picker("Formatting", selection: binding.depth) {
        ForEach(FormattingDepth.allCases) { depth in
          Text(depth.title).tag(depth)
        }
      }

      Picker("Tone", selection: binding.tone) {
        ForEach(WritingTone.allCases) { tone in
          Text(tone.title).tag(tone)
        }
      }
      .disabled(binding.wrappedValue.depth == .literal)

      Toggle("Paragraph breaks on topic shifts", isOn: binding.paragraphBreaks)
        .disabled(binding.wrappedValue.depth == .literal)
      Toggle("Format spoken lists automatically", isOn: binding.autoLists)
        .disabled(binding.wrappedValue.depth != .smartClean)
      Toggle("Drop trailing period on quick 1-sentence messages", isOn: binding.dropTrailingPeriodOnSingleSentence)
      Toggle("Straight ASCII quotes only", isOn: binding.straightQuotesOnly)
    }
    .padding(16)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}
