import AppKit
import SwiftUI
import Bonsplit

/// Lightweight, value-type description of a workspace's floating pane. Owned by
/// `Workspace` (`floatingPaneState`) and serialized by session persistence.
struct FloatingPaneState: Equatable {
    /// The `UUID` of the floating `TerminalPanel` living in `Workspace.panels`.
    var panelId: UUID
    /// Panel window frame in screen coordinates (AppKit bottom-up origin).
    var frame: CGRect
    /// Whether the user intends the pane to be visible. The actual window is
    /// still hidden while the owning workspace is not selected.
    var isVisible: Bool
}

/// NSPanel subclass for the floating terminal so it can become key (accept
/// keyboard input for the hosted terminal) while never becoming the app's main
/// window.
private final class FloatingTerminalPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// SwiftUI content hosted inside the floating panel. Renders the same
/// `TerminalPanelView` the split layout uses; the per-window terminal portal
/// (`TerminalWindowPortalRegistry`) binds the live Ghostty surface into this
/// panel's NSWindow automatically once the view is mounted.
private struct FloatingTerminalPaneHostView: View {
    @ObservedObject var panel: TerminalPanel
    let paneId: PaneID
    let appearance: PanelAppearance

    var body: some View {
        TerminalPanelView(
            panel: panel,
            paneId: paneId,
            isFocused: true,
            isVisibleInUI: true,
            // The floating pane owns its own window, so the portal for that
            // window only ever hosts this one surface. Priority is irrelevant
            // across windows; keep it high for clarity.
            portalPriority: 1_000,
            isSplit: false,
            appearance: appearance,
            hasUnreadNotification: false,
            onFocus: {},
            onTriggerFlash: {}
        )
    }
}

/// Hosts a single floating terminal pane in a detached, always-on-top NSPanel.
///
/// Lifecycle: created and strongly retained by the owning `Workspace`
/// (`floatingController`). Native title-bar drag and edge resize come for free
/// from the titled/resizable panel; frame changes are reported back via
/// `onFrameChange` so the workspace can persist them.
@MainActor
final class FloatingTerminalPaneController: NSObject, NSWindowDelegate {

    let panel: TerminalPanel
    private let nsPanel: FloatingTerminalPanel
    private let hostingView: NSHostingView<FloatingTerminalPaneHostView>
    /// Synthetic anchor id — this pane is not a bonsplit pane, but the terminal
    /// view still wants a stable `PaneID`.
    private let paneId = PaneID()
    private var isTearingDown = false

    /// Called after a user-driven move/resize with the new panel frame.
    var onFrameChange: ((CGRect) -> Void)?
    /// Called when the user closes the panel window (title-bar close button).
    var onClose: (() -> Void)?

    static let minSize = NSSize(width: 240, height: 120)

    init(panel: TerminalPanel, frame: CGRect, appearance: PanelAppearance) {
        self.panel = panel

        let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        let contentRect = FloatingTerminalPaneController.sanitizedFrame(frame)
        let nsPanel = FloatingTerminalPanel(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        nsPanel.identifier = NSUserInterfaceItemIdentifier("cmux.floating-terminal")
        nsPanel.level = .floating
        nsPanel.hidesOnDeactivate = false
        nsPanel.isReleasedWhenClosed = false
        nsPanel.isMovableByWindowBackground = false
        nsPanel.minSize = FloatingTerminalPaneController.minSize
        nsPanel.title = String(localized: "floatingPane.title", defaultValue: "Floating Terminal")
        nsPanel.titlebarAppearsTransparent = true
        nsPanel.backgroundColor = GhosttyBackgroundTheme.currentColor()
        // Keep the pane on screen across Spaces and while in full-screen apps.
        nsPanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        self.nsPanel = nsPanel

        let hostingView = NSHostingView(
            rootView: FloatingTerminalPaneHostView(panel: panel, paneId: paneId, appearance: appearance)
        )
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = hostingView

        super.init()

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hostingView)
        nsPanel.contentView = container
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        nsPanel.delegate = self

        #if DEBUG
        dlog("floating.init panel=\(panel.id.uuidString.prefix(5)) size=\(Int(contentRect.width))x\(Int(contentRect.height))")
        #endif
    }

    // MARK: - Visibility

    /// Show the panel. When `focus` is true, make it key and focus the terminal
    /// so it accepts input; otherwise just order it front (used on restore and
    /// workspace selection so it doesn't steal focus).
    func show(focus: Bool = true) {
        if focus {
            nsPanel.makeKeyAndOrderFront(nil)
            panel.focus()
        } else {
            nsPanel.orderFront(nil)
        }
    }

    /// Order the panel window out without changing the user's visibility intent.
    func hideWindow() {
        nsPanel.orderOut(nil)
    }

    var isWindowVisible: Bool { nsPanel.isVisible }

    var frame: CGRect { nsPanel.frame }

    func setFrame(_ rect: CGRect) {
        nsPanel.setFrame(FloatingTerminalPaneController.sanitizedFrame(rect), display: true)
    }

    // MARK: - Teardown

    func teardown() {
        guard !isTearingDown else { return }
        isTearingDown = true
        nsPanel.delegate = nil
        panel.close()
        nsPanel.orderOut(nil)
        nsPanel.contentView = nil
        #if DEBUG
        dlog("floating.teardown panel=\(panel.id.uuidString.prefix(5))")
        #endif
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard !isTearingDown else { return }
        onFrameChange?(nsPanel.frame)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isTearingDown else { return }
        onFrameChange?(nsPanel.frame)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Route the close through the workspace so it can drop its floating
        // state and controller; the workspace calls teardown().
        onClose?()
        return false
    }

    // MARK: - Frame helpers

    /// Default frame: centered on the key/main window (or main screen), 640x400.
    static func defaultFrame() -> CGRect {
        let size = NSSize(width: 640, height: 400)
        let anchor = NSApp.keyWindow?.frame
            ?? NSApp.mainWindow?.frame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: anchor.midX - size.width / 2,
            y: anchor.midY - size.height / 2
        )
        return sanitizedFrame(NSRect(origin: origin, size: size))
    }

    /// Clamp a requested frame to a sane minimum size and keep it on a screen.
    static func sanitizedFrame(_ rect: CGRect) -> CGRect {
        var result = rect
        result.size.width = max(result.size.width, minSize.width)
        result.size.height = max(result.size.height, minSize.height)

        let hasFiniteOrigin = result.origin.x.isFinite && result.origin.y.isFinite
        if !hasFiniteOrigin || (result.origin == .zero && rect.size == .zero) {
            return defaultFrame()
        }

        // Keep at least part of the title bar reachable on some screen.
        let screens = NSScreen.screens
        let intersectsAnyScreen = screens.contains { $0.visibleFrame.intersects(result) }
        if !intersectsAnyScreen, let visible = NSScreen.main?.visibleFrame {
            result.origin = NSPoint(
                x: visible.midX - result.size.width / 2,
                y: visible.midY - result.size.height / 2
            )
        }
        return result
    }
}
