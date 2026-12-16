import AppKit
import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class NotificationManager {
    private var alertPanel: NSPanel?
    private var toastGeneration = UUID()

    func inputDisconnected() {
        let content = UNMutableNotificationContent()
        content.title = "マイクが切断されました"
        content.body = "打鍵音の計測を停止しました。「権限・一般」で入力を確認してください。"
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "input-disconnected", content: content, trigger: nil))
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    func sendFrequentLoudTypingAlert(threshold: Double, count: Int, message: String, imageURL: URL?) {
        // Do not stack alerts while the in-app toast is already visible.
        // Once it closes, the next qualifying key press can notify again.
        guard alertPanel?.isVisible != true else { return }

        let content = UNMutableNotificationContent()
        content.title = "TypingNoiseMonitor"
        content.subtitle = "大きめの打鍵が続いています"
        content.body = message
        content.sound = nil
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)

        // This in-app toast is intentionally independent of system notification
        // settings, so the person always receives the alert while monitoring.
        showInAppLoudAlert(threshold: Int(threshold), count: count, message: message, imageURL: imageURL)
    }

    private func showInAppLoudAlert(threshold: Int, count: Int, message: String, imageURL: URL?) {
        let panel: NSPanel
        let content = NSHostingView(rootView: LoudTypingToast(threshold: threshold, count: count, message: message, imageURL: imageURL) { [weak self] in
            self?.dismissToast()
        })
        content.sizingOptions = []
        content.frame = NSRect(x: 0, y: 0, width: 410, height: 160)
        if let existing = alertPanel {
            panel = existing
            panel.contentView = content
        } else {
            panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 410, height: 160),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel.contentView = content
            alertPanel = panel
        }
        panel.setContentSize(NSSize(width: 410, height: 160))

        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 24, y: frame.maxY - panel.frame.height - 24))
        }
        panel.orderFrontRegardless()

        let generation = UUID()
        toastGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            Task { @MainActor [weak self] in
                guard self?.toastGeneration == generation else { return }
                self?.alertPanel?.orderOut(nil)
            }
        }
    }

    private func dismissToast() {
        // Invalidate the pending auto-dismiss callback for this presentation.
        toastGeneration = UUID()
        alertPanel?.orderOut(nil)
    }
}

private struct LoudTypingToast: View {
    let threshold: Int
    let count: Int
    let message: String
    let imageURL: URL?
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            CharacterImageView(url: imageURL)
                .frame(width: 96, height: 96)
                .clipped()

            VStack(alignment: .leading, spacing: 4) {
                Label("TypingNoiseMonitor", systemImage: "speaker.wave.3.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.title3.weight(.bold))
                Text("直近10分にしきい値を超える音量を\(count)回検出しました")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("基準: \(threshold) 以上")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("指先をゆるめて深呼吸しましょう。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 410, height: 160, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.orange.opacity(0.25), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(10)
            .accessibilityLabel("アラートを閉じる")
        }
    }
}

struct CharacterImageView: NSViewRepresentable {
    let url: URL?

    func makeNSView(context: Context) -> CharacterImageContainer {
        CharacterImageContainer()
    }

    func updateNSView(_ view: CharacterImageContainer, context: Context) {
        view.setImage(url.flatMap(NSImage.init(contentsOf:)) ?? NSImage(named: "LoudTypingAlert"))
    }
}

final class CharacterImageContainer: NSView {
    private let imageView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 10
        imageView.imageScaling = .scaleAxesIndependently
        imageView.imageAlignment = .alignCenter
        imageView.animates = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setImage(_ image: NSImage?) {
        imageView.image = image
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else {
            imageView.frame = bounds
            return
        }

        let boundsAspect = bounds.width / max(bounds.height, 1)
        let imageAspect = image.size.width / image.size.height
        if imageAspect > boundsAspect {
            let height = bounds.height
            let width = height * imageAspect
            imageView.frame = NSRect(x: (bounds.width - width) / 2, y: 0, width: width, height: height)
        } else {
            let width = bounds.width
            let height = width / imageAspect
            imageView.frame = NSRect(x: 0, y: (bounds.height - height) / 2, width: width, height: height)
        }
    }
}
