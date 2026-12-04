import AppKit

/// What happens after a region is captured, following lite-notes: copy, or pin on top of the screen.
@MainActor
final class ShotPresenter {
    static let shared = ShotPresenter()

    private var resultPanel: NSPanel?
    private var resultClose: DispatchWorkItem?
    private var pins: [PinPanel] = []

    func present(file: URL) {
        guard let image = NSImage(contentsOf: file), image.isValid, image.size.width > 1 else { return }
        copyToClipboard(image)
        showResult(image)
    }

    func copyToClipboard(_ image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        pasteboard.setData(png, forType: .png)
    }

    private func showResult(_ image: NSImage) {
        resultClose?.cancel()
        resultPanel?.orderOut(nil)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = resultView(image: image, panel: panel)
        place(panel, height: 72)
        panel.orderFrontRegardless()
        resultPanel = panel

        let work = DispatchWorkItem { [weak self, weak panel] in
            panel?.orderOut(nil)
            if self?.resultPanel === panel {
                self?.resultPanel = nil
            }
        }
        resultClose = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func resultView(image: NSImage, panel: NSPanel) -> NSView {
        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 360, height: 72))
        root.material = .hudWindow
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = 14
        root.layer?.masksToBounds = true

        let thumb = NSImageView(frame: NSRect(x: 10, y: 10, width: 72, height: 52))
        thumb.image = image
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 6
        thumb.layer?.masksToBounds = true
        root.addSubview(thumb)

        let title = NSTextField(labelWithString: String(localized: "Copied to the clipboard"))
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = .labelColor
        title.frame = NSRect(x: 94, y: 40, width: 250, height: 18)
        root.addSubview(title)

        let pin = button(String(localized: "Pin to Screen"), x: 94) { [weak self, weak panel] in
            guard let self else { return }
            panel?.orderOut(nil)
            self.resultPanel = nil
            self.resultClose?.cancel()
            self.pin(image)
        }
        let copy = button(String(localized: "Copy"), x: 188) { [weak self] in
            self?.copyToClipboard(image)
        }
        let close = button(String(localized: "Close"), x: 258) { [weak self, weak panel] in
            panel?.orderOut(nil)
            self?.resultPanel = nil
            self?.resultClose?.cancel()
        }
        root.addSubview(pin)
        root.addSubview(copy)
        root.addSubview(close)
        return root
    }

    private func button(_ title: String, x: CGFloat, action: @escaping () -> Void) -> NSButton {
        let button = ActionButton(title: title, target: nil, action: nil)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.frame = NSRect(x: x, y: 10, width: 64, height: 24)
        button.onClick = action
        return button
    }

    private func pin(_ image: NSImage) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let scale = screen?.backingScaleFactor ?? 2
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        var width = image.size.width / scale
        var height = image.size.height / scale
        let fit = min(visible.width * 0.85 / width, visible.height * 0.85 / height, 1)
        width = max(width * fit, 48)
        height = max(height * fit, 48)

        let panel = PinPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.title = String(localized: "Pinned Screenshot")

        let imageView = PinImageView(frame: NSRect(origin: .zero, size: NSSize(width: width, height: height)))
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 8
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 1
        imageView.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        imageView.onDoubleClick = { [weak self, weak panel] in
            self?.closePin(panel)
        }
        panel.contentView = imageView

        let close = ActionButton(title: "", target: nil, action: nil)
        close.bezelStyle = .circular
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close"))
        close.frame = NSRect(x: width - 28, y: height - 28, width: 20, height: 20)
        close.onClick = { [weak self, weak panel] in
            self?.closePin(panel)
        }
        imageView.addSubview(close)

        panel.onEscape = { [weak self, weak panel] in
            self?.closePin(panel)
        }
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - width / 2,
            y: visible.midY - height / 2
        ))
        panel.orderFrontRegardless()
        pins.append(panel)
    }

    private func closePin(_ panel: PinPanel?) {
        guard let panel else { return }
        panel.orderOut(nil)
        pins.removeAll { $0 === panel }
    }

    private func place(_ panel: NSPanel, height: CGFloat) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - 180,
            y: visible.minY + 28
        ))
        _ = height
    }
}

private final class ActionButton: NSButton {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

private final class PinPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

private final class PinImageView: NSImageView {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            onDoubleClick?()
            return
        }
        window?.performDrag(with: event)
    }
}
