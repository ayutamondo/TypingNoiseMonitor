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
