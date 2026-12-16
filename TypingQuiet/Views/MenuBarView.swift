import AppKit
import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.isReadyToMonitor {
                Color.clear
                    .frame(width: 1, height: 1)
                    .onAppear {
                        DispatchQueue.main.async { showSettings() }
                    }
            } else {
                permissionContent
            }
        }
    }

    private var permissionContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            PermissionSummaryView()
            InputControls()

            if let error = model.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func showSettings() {
        NotificationCenter.default.post(name: .showTypingQuietDashboard, object: nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "settings")

        // MenuBarExtra is a non-activating panel. Give SwiftUI a moment to
        // create or restore its window, then explicitly bring it forward.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApplication.shared.activate(ignoringOtherApps: true)
            let settingsWindow = NSApplication.shared.windows.first {
                $0.title == "TypingNoiseMonitor Settings"
            }
            settingsWindow?.makeKeyAndOrderFront(nil)
        }
    }
}

extension Notification.Name {
    static let showTypingQuietDashboard = Notification.Name("TypingQuiet.showDashboard")
}

struct PermissionSummaryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("初期設定")
                .font(.headline)

            Text("キーボード監視とマイクの権限がそろうと、計測画面を表示します。")
                .font(.caption)
                .foregroundStyle(.secondary)

            permissionRow(
                title: "キーボード監視",
                state: model.inputPermission == .granted,
                actionTitle: model.inputPermission == .denied ? "設定を開く" : "許可する",
                action: {
                    if model.inputPermission == .denied { model.openInputMonitoringSettings() }
                    else { model.requestInputMonitoring() }
                }
            )

            permissionRow(
                title: "マイク",
                state: model.microphonePermission == .granted,
                actionTitle: "許可を要求",
                action: { model.requestMicrophone() }
            )

            HStack {
                Button("権限を再確認") { model.refreshPermissions() }
                    .font(.caption)
                Spacer()
                Button("終了") { model.quit() }
            }
        }
    }

    private func permissionRow(title: String, state: Bool, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: state ? "checkmark.circle.fill" : "circle")
            Text(title)
            Spacer()
            if !state { Button(actionTitle, action: action) }
        }
    }
}

struct InputControls: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("入力マイク", selection: Binding(get: { model.selectedUID }, set: model.selectInput)) {
                let name = model.microphones.first { $0.device == model.defaultInput }?.name ?? "なし"
                Text("システム既定（\(name)）").tag("")
                if !model.selectedUID.isEmpty && model.selectedInput == nil {
                    Text("未接続").tag(model.selectedUID)
                }
                ForEach(model.microphones) { mic in Text(mic.name).tag(mic.id) }
            }
            if model.monitoringEnabled {
                InputMeter(level: model.inputMeter)
            }
            if let warning = model.inputWarning {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("再接続") { model.startMonitoring() }
            } else if model.signalMissing {
                Label("入力が小さすぎます。マイクの選択と入力音量を確認してください。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if !model.monitoringEnabled {
                Text("両方の権限を許可すると入力レベルを表示します。").foregroundStyle(.secondary)
            } else if model.isMeasuringAmbientBaseline {
                Text("環境音を測定中です。約3秒間、静かにしてください。").foregroundStyle(.secondary)
            } else {
                Text("このアプリだけの設定です。Macの既定の入力は変わりません。").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct InputMeter: View {
    @ObservedObject var level: MenuBarAudioLevel

    var body: some View {
        HStack {
            Image(systemName: "mic.fill").foregroundStyle(.secondary)
            ProgressView(value: min(1, max(0, (level.decibels + 100) / 100)))
                .accessibilityLabel("入力レベル")
            Text("\(Int(level.decibels)) dBFS").monospacedDigit().font(.caption)
        }
    }
}
