// A transient, non-focus-stealing confirmation panel.
//
// OCR is invisible work: without feedback you cannot tell a successful capture
// from a silent failure until you paste somewhere. This shows what landed on
// the clipboard for a moment, then exits the process — it owns the run loop,
// so `show` never returns.

import AppKit

enum HUD {
    /// The dwell below is the whole lifetime of a TextShot process, and that is
    /// shorter than an update check. Quitting on schedule would cut Sparkle off
    /// mid-fetch, or close its window under the user, so hand the process over
    /// to the updater whenever it has something in flight instead.
    private static var handedOver = false

    private static func finish() {
        #if canImport(Sparkle)
        if !handedOver, let updater = UpdaterHost.current, updater.isBusy {
            handedOver = true
            updater.exitWhenIdle(grace: 0, limit: 600)
        }
        if handedOver { return }
        #endif
        exit(0)
    }

    static func show(title: String, body: String?, ok: Bool) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        // This is the only run loop TextShot ever runs — captures are otherwise
        // straight-line work that exits — so the scheduled background update
        // check gets its chance here, once a day, while the HUD is on screen.
        #if canImport(Sparkle)
        UpdaterHost.start()
        #endif

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: ok ? "checkmark.circle.fill"
                                                  : "exclamationmark.triangle.fill",
                             accessibilityDescription: nil)
        icon.contentTintColor = ok ? .systemGreen : .systemOrange
        icon.symbolConfiguration = .init(pointSize: 20, weight: .semibold)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        let textStack = NSStackView(views: [titleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        if let body, !body.isEmpty {
            let bodyLabel = NSTextField(labelWithString: body)
            bodyLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            bodyLabel.textColor = .secondaryLabelColor
            bodyLabel.lineBreakMode = .byTruncatingTail
            bodyLabel.maximumNumberOfLines = 1
            bodyLabel.preferredMaxLayoutWidth = 460
            textStack.addArrangedSubview(bodyLabel)
        }

        let row = NSStackView(views: [icon, textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 18)

        let size = row.fittingSize
        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 14
        backdrop.layer?.masksToBounds = true
        backdrop.addSubview(row)
        row.frame = backdrop.bounds

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 120)

        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = backdrop
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.orderFrontRegardless()

        let dwell: TimeInterval = ok ? 1.4 : 1.8
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell) {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.35
                panel.animator().alphaValue = 0
            } completionHandler: {
                finish()
            }
        }
        // Never let a stuck animation keep the process alive.
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell + 2.0) { finish() }

        app.run()
        exit(0)
    }
}
