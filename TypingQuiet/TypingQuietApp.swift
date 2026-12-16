import SwiftUI

@main
struct TypingQuietApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(model)
        } label: {
            MenuBarStatusLabel(model: model, audioLevel: model.menuBarAudioLevel)
        }
        .menuBarExtraStyle(.window)

        Window("TypingNoiseMonitor Settings", id: "settings") {
            SettingsView()
                .environmentObject(model)
        }
        .defaultSize(width: 700, height: 680)
    }
}

private struct MenuBarStatusLabel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var audioLevel: MenuBarAudioLevel

    var body: some View {
#if DEBUG
        Text(debugStatusText)
            .font(.caption2.bold())
            .monospacedDigit()
#else
        HStack(spacing: 3) {
            Image(systemName: "keyboard")
            if model.monitoringEnabled || model.inputWarning != nil {
                if model.isTypingMeasurementUnavailable {
                    Text("計測不可")
                        .accessibilityLabel("打鍵の計測不可")
                } else {
                    Text(model.recentSamples.isEmpty ? "—" : "\(Int(model.currentScore))")
                        .monospacedDigit()
                    Text("E\(Int(audioLevel.decibels))")
                        .monospacedDigit()
                        .accessibilityLabel("環境音 \(Int(audioLevel.decibels)) デシベル")
                }
                if !model.isTypingMeasurementUnavailable && model.hasLoudTyping {
                    Text("🔴")
                        .accessibilityLabel("Loud")
                }
            }
        }
#endif
    }

#if DEBUG
    private var debugStatusText: String {
        guard model.monitoringEnabled else { return "DEBUG --/--" }
        if model.isTypingMeasurementUnavailable {
            return "DEBUG 計測不可/\(Int(audioLevel.decibels))"
        }
        return "DEBUG \(Int(model.currentScore))/\(Int(audioLevel.decibels))"
    }
#endif
}
