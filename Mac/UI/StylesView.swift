import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StylesView: View {
  @Bindable var controller: AppController
  @State private var showingAddOverride = false
  @State private var customBundleID = ""

  private var sortedOverrideBundleIDs: [String] {
    controller.prefs.styles.appOverrides.keys.sorted {
      appDisplayName(for: $0).localizedCaseInsensitiveCompare(appDisplayName(for: $1)) == .orderedAscending
    }
  }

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
          Text("Manual override is active. Switch Active Mode back to “Auto by App” to use per-category and per-app styles below.")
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

        // Per-app formatting overrides
        perAppOverridesSection
          .opacity(controller.prefs.styles.manualPreset == .auto ? 1.0 : 0.65)
      }
      .padding(24)
    }
    .navigationTitle("Styles")
    .sheet(isPresented: $showingAddOverride) {
      addAppOverrideSheet
    }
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

      styleControls(binding)
    }
    .padding(16)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  private var perAppOverridesSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Per-App Overrides")
            .font(.title3.weight(.semibold))
          Text("Pin a custom formatting style for individual apps. Overrides take precedence over category defaults.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          customBundleID = ""
          showingAddOverride = true
        } label: {
          Label("Add App Override", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
      }

      if sortedOverrideBundleIDs.isEmpty {
        HStack(spacing: 10) {
          Image(systemName: "app.badge.checkmark")
            .foregroundStyle(.secondary)
          Text("No per-app overrides yet. Add one to give a specific app (like Slack, Mail, or Ghostty) its own formatting profile.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      } else {
        VStack(spacing: 12) {
          ForEach(sortedOverrideBundleIDs, id: \.self) { bundleID in
            appOverrideRow(bundleID: bundleID)
          }
        }
      }
    }
  }

  private func appOverrideRow(bundleID: String) -> some View {
    let defaultProfile = StyleProfile.preset(for: AppStyleRouter.category(for: bundleID))
    let binding = Binding<StyleProfile>(
      get: { controller.prefs.styles.appOverrides[bundleID] ?? defaultProfile },
      set: { controller.prefs.styles.appOverrides[bundleID] = $0 }
    )
    let category = AppStyleRouter.category(for: bundleID)

    return VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        if let icon = appIcon(for: bundleID) {
          Image(nsImage: icon)
            .resizable()
            .frame(width: 24, height: 24)
        } else {
          Image(systemName: category.symbol)
            .font(.title3)
            .foregroundStyle(VoiceMillTheme.accent)
            .frame(width: 24, height: 24)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(appDisplayName(for: bundleID))
            .font(.headline)
          Text("\(bundleID) · Default category: \(category.title)")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button(role: .destructive) {
          controller.prefs.styles.appOverrides.removeValue(forKey: bundleID)
        } label: {
          Label("Remove", systemImage: "trash")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }

      Divider()

      styleControls(binding)
    }
    .padding(16)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  @ViewBuilder
  private func styleControls(_ binding: Binding<StyleProfile>) -> some View {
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

  private var addAppOverrideSheet: some View {
    let runningApps = NSWorkspace.shared.runningApplications
      .filter { app in
        app.activationPolicy == .regular
          && app.bundleIdentifier != nil
          && app.bundleIdentifier != Bundle.main.bundleIdentifier
      }
      .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }

    return VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Add Per-App Override")
          .font(.headline)
        Spacer()
        Button("Choose App…") {
          pickApplicationBundle()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }

      if !runningApps.isEmpty {
        Text("Running Apps")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        ScrollView {
          VStack(spacing: 6) {
            ForEach(runningApps, id: \.processIdentifier) { app in
              if let bid = app.bundleIdentifier {
                let alreadyAdded = controller.prefs.styles.appOverrides[bid] != nil
                Button {
                  addOverride(for: bid)
                  showingAddOverride = false
                } label: {
                  HStack(spacing: 10) {
                    if let icon = app.icon {
                      Image(nsImage: icon)
                        .resizable()
                        .frame(width: 20, height: 20)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                      Text(app.localizedName ?? bid)
                        .font(.body.weight(.medium))
                      Text(bid)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if alreadyAdded {
                      Text("Added")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                      Image(systemName: "plus.circle")
                        .foregroundStyle(VoiceMillTheme.accent)
                    }
                  }
                  .padding(.horizontal, 10)
                  .padding(.vertical, 6)
                  .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(alreadyAdded)
              }
            }
          }
        }
        .frame(maxHeight: 200)
      }

      Divider()

      VStack(alignment: .leading, spacing: 6) {
        Text("Or enter bundle identifier")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        TextField("e.g. com.apple.mail", text: $customBundleID)
          .textFieldStyle(.roundedBorder)
      }

      HStack {
        Spacer()
        Button("Cancel") { showingAddOverride = false }
        Button("Add") {
          let trimmed = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !trimmed.isEmpty else { return }
          addOverride(for: trimmed)
          showingAddOverride = false
        }
        .buttonStyle(.borderedProminent)
        .tint(VoiceMillTheme.accent)
        .disabled(customBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(20)
    .frame(width: 440)
  }

  private func pickApplicationBundle() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    if panel.runModal() == .OK,
      let url = panel.url,
      let bundleID = Bundle(url: url)?.bundleIdentifier
    {
      addOverride(for: bundleID)
      showingAddOverride = false
    }
  }

  private func addOverride(for bundleID: String) {
    if controller.prefs.styles.appOverrides[bundleID] == nil {
      let category = AppStyleRouter.category(for: bundleID)
      controller.prefs.styles.appOverrides[bundleID] = controller.prefs.styles.profile(for: category)
    }
  }

  private func appDisplayName(for bundleID: String) -> String {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
      return FileManager.default.displayName(atPath: url.path)
    }
    return bundleID
  }

  private func appIcon(for bundleID: String) -> NSImage? {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      return nil
    }
    return NSWorkspace.shared.icon(forFile: url.path)
  }
}
