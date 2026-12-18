import AgentBarCore
import SwiftUI

extension SettingsView {
    var quotaSection: some View {
        Section {
            ForEach(QuotaAlertKind.allCases, id: \.self) { kind in
                if let cell = model.preferences.quotaCells[kind] {
                    alertRow(kind, cell)
                }
            }
            ruleStepper(
                "First threshold", \.lower, 1...(model.preferences.quotaRules.upper - 1), "%")
            ruleStepper(
                "Second threshold", \.upper, (model.preferences.quotaRules.lower + 1)...100, "%")
            ruleStepper("Usage increase", \.jumpPoints, 2...100, " pp")
            ruleStepper("Within", \.minutes, 5...30, " min")
            if let message = model.quotaMessage {
                Text(message.text).font(.caption)
                    .foregroundStyle(message.isFault ? ColorToken.stateFailed.color : .secondary)
            }
        } header: {
            sectionHeader(SettingsSection.quota.title, anchor: .quota)
        }
    }

    @ViewBuilder
    private func alertRow(_ kind: QuotaAlertKind, _ cell: QuotaAlertCell) -> some View {
        let title: String =
            switch kind {
            case .threshold: String(localized: "Usage threshold")
            case .reset: String(localized: "Window renewed")
            case .jump: String(localized: "Rapid increase")
            }
        HStack {
            Toggle(
                title,
                isOn: Binding(
                    get: { cell.isEnabled },
                    set: { enabled in
                        model.commit { $0.quotaCells[kind]?.isEnabled = enabled }
                        model.quotaMessage = nil
                    })
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            Picker(
                "Sound",
                selection: Binding(
                    get: { cell.soundID },
                    set: { sound in
                        model.commit { $0.quotaCells[kind]?.soundID = sound }
                        model.services.previewSound(id: sound)
                    })
            ) {
                ForEach(model.soundChoices) { choice in Text(choice.name).tag(choice.id) }
            }
            .labelsHidden()
            .accessibilityLabel("\(title) sound")
            Button("Test") { Task { await model.testQuota(kind) } }
                .disabled(model.isTestingQuota)
                .accessibilityLabel("Test \(title)")
        }
        .padding(.vertical, 3)
        if let problem = cell.problem {
            Text(problem).foregroundStyle(ColorToken.stateFailed.color)
        }
    }

    private func ruleStepper(
        _ title: LocalizedStringKey, _ key: WritableKeyPath<QuotaAlertRules, Int>,
        _ range: ClosedRange<Int>, _ unit: String
    ) -> some View {
        let binding = Binding(
            get: { model.preferences.quotaRules[keyPath: key] },
            set: { number in model.commit { $0.quotaRules[keyPath: key] = number } })
        return Stepper(value: binding, in: range) {
            LabeledContent(title) { Text("\(binding.wrappedValue)\(unit)") }
        }
    }
}

extension SettingsModel {
    func testQuota(_ kind: QuotaAlertKind) async {
        guard !isTestingQuota else { return }
        isTestingQuota = true
        defer { isTestingQuota = false }
        let result = await services.testQuota(kind)
        quotaMessage = Message(text: result.text, isFault: result.isFault)
    }
}
