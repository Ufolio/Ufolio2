import SwiftUI
import AppKit

/// Project Butter: popovers that glide out the moment you click.
///
/// SwiftUI's own `.popover` builds its whole panel from scratch inside the window's update, every
/// time it opens: the More menu held its first frame back by 80–180 ms, Sync by 55–100. These are
/// built once, ahead of time while the browser is idle, then kept: opening one just shows it.
extension View {
    func butterPopover<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        // The plain value as well as the binding: SwiftUI only updates the anchor when what it was
        // handed changes, and a binding alone looks the same open or shut.
        background(ButterPopoverAnchor(shown: isPresented.wrappedValue, isPresented: isPresented, content: content))
    }
}

/// How many times the panel has been opened. Rows reset their hover glow when it changes (a kept
/// panel would otherwise reopen with the row you last pointed at still lit).
private struct ButterOpenCountKey: EnvironmentKey { static let defaultValue = 0 }
extension EnvironmentValues {
    var butterOpenCount: Int {
        get { self[ButterOpenCountKey.self] }
        set { self[ButterOpenCountKey.self] = newValue }
    }
}

private struct ButterPopoverAnchor<Content: View>: NSViewRepresentable {
    let shown: Bool
    @Binding var isPresented: Bool
    let content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.anchor = view
        // Its own hosting view starts a fresh environment: Stealth is passed on, or icons shown in
        // a Stealth window's panels were saved to disk.
        let privately = context.environment.isPrivateWindow
        context.coordinator.build = { AnyView(content().environment(\.isPrivateWindow, privately).popupGlass()) }
        context.coordinator.prewarmSoon()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        let privately = context.environment.isPrivateWindow
        coordinator.build = { AnyView(content().environment(\.isPrivateWindow, privately).popupGlass()) }
        coordinator.closed = { if isPresented { isPresented = false } }
        if shown { coordinator.show() } else { coordinator.close() }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.close()
        coordinator.popover = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSPopoverDelegate {
        weak var anchor: NSView?
        var build: () -> AnyView = { AnyView(EmptyView()) }
        var closed: () -> Void = {}
        var popover: NSPopover?
        private var host: NSHostingController<AnyView>?
        private var opens = 0
        /// When a click on the button itself closed the panel (that same click then reaches the button).
        private var closedByButton: CFTimeInterval = 0

        /// Builds the panel a little after the window settles, so the first click is quick too.
        func prewarmSoon() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double.random(in: 0...1.5)) { [weak self] in
                guard let self, self.anchor?.window != nil, self.popover == nil else { return }
                self.prepare()
                guard let view = self.host?.view else { return }
                // Laid out and drawn once in a window nobody sees, so its text, symbols and layers
                // are ready: the first opening was otherwise 60–130 ms, the rest about 30.
                Butter.drawOffscreen(view, appearance: NSAppearance(named: .darkAqua))
            }
        }

        private func prepare() {
            guard popover == nil else { return }
            let host = NSHostingController(rootView: AnyView(build().environment(\.butterOpenCount, opens)))
            host.sizingOptions = .preferredContentSize
            let popover = NSPopover()
            popover.contentViewController = host
            popover.behavior = .transient
            popover.animates = true
            // The glass reaches into the arrow too, as in SwiftUI's own popovers: otherwise the
            // arrow kept the system's shade, with a seam where the panel began.
            popover.hasFullSizeContent = true
            popover.delegate = self
            self.host = host
            self.popover = popover
        }

        func show() {
            guard let anchor, anchor.window != nil else { return }
            if popover?.isShown == true { return }
            // The click on the button that closed it (a transient popover closes on any click
            // outside it, the button included) shouldn't open it again.
            if CACurrentMediaTime() - closedByButton < 1 {
                closedByButton = 0
                DispatchQueue.main.async { self.closed() }
                return
            }
            prepare()
            opens += 1
            // Fresh values for this opening; the panel itself is already built, so it's a quick update.
            host?.rootView = AnyView(build().environment(\.butterOpenCount, opens))
            popover?.appearance = NSAppearance(named: .darkAqua)   // every popup is dark glass
            popover?.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }

        func close() {
            guard let popover, popover.isShown else { return }
            popover.performClose(nil)
        }

        func popoverWillClose(_ notification: Notification) {
            guard let anchor, let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === anchor.window else { return }
            let point = anchor.convert(event.locationInWindow, from: nil)
            if anchor.bounds.insetBy(dx: -4, dy: -4).contains(point) { closedByButton = CACurrentMediaTime() }
        }

        func popoverDidClose(_ notification: Notification) {
            closed()
        }
    }
}

@MainActor
enum Butter {
    /// Lays a view out and draws it once in a window nobody sees, so the first time it's really
    /// shown its text, symbols and layers (and SwiftUI's own first-time work) are already done.
    static func drawOffscreen(_ view: NSView, appearance: NSAppearance?) {
        let size = view.fittingSize
        let stage = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: max(size.width, 1), height: max(size.height, 1)),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        stage.isReleasedWhenClosed = false
        stage.appearance = appearance
        stage.contentView = view
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: rep) }
        stage.contentView = nil
    }
}
