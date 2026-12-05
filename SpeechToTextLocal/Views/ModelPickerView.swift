import DictationKit
import SwiftUI

/// The speech models, as on the Mac: English (fast, live, accurate) and Hindi + English (fast, accurate), each
/// language remembering its own choice. All of them ship inside the app, so dictation works offline from the start.
struct ModelPickerView: View {
    @EnvironmentObject private var flow: FlowController

    var body: some View {
        List {
            Section {
                Picker("Language", selection: Binding(
                    get: { flow.settings.language },
                    set: { language in flow.updateSettings { $0.language = language } })
                ) {
                    ForEach(SpeechLanguage.allCases, id: \.self) { language in
                        Text(language.title).tag(language)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("models.language")
            } footer: {
                Text("The keyboard's EN / HI+EN key switches between the two. Hindi + English is typed in Roman letters, as you'd text it.")
            }

            ForEach(SpeechLanguage.allCases, id: \.self) { language in
                Section {
                    ForEach(language.tiers, id: \.self) { tier in
                        row(language, tier)
                    }
                } header: {
                    Text(language == flow.settings.language ? "\(language.title) (in use)" : language.title)
                }
            }

            Section {
                LabeledContent("Engine", value: flow.engine.name)
                Text("The models are part of the app: nothing is downloaded and dictation audio stays on this device. In the app, the Hindi + English models use the GPU; the keyboard's dictations run while the app is in the background, where iOS allows only the CPU, so they're slower.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Speech models")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ language: SpeechLanguage, _ tier: SpeechTier) -> some View {
        let model = flow.models.first { $0.language == language && $0.tier == tier }
        let selected = flow.settings.tier(for: language) == tier
        let installed = model.map(flow.engine.isInstalled) ?? false
        return Button {
            flow.updateSettings { $0.setTier(tier, for: language) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(language.title) · \(tier.title)")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if let model {
                        Text(model.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text(tier.summary(for: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let warning = model?.memoryWarning(physicalMemory: ProcessInfo.processInfo.physicalMemory) {
                        Label(warning, systemImage: "memorychip")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    if let model {
                        Text(model.sizeText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(installed ? "Built in" : "Missing")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(installed ? Color.green : Color.orange)
                }

                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("models.\(language.rawValue).\(tier.rawValue)")
    }
}
