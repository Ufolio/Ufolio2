import SwiftUI

/// The window's controls, Liquid Glass style: groups of buttons that float in capsules of glass (Liquid
/// Glass on macOS 26, frosted before), as in Safari. One cluster per job: the sidebar, back and
/// forward, and the tools at the right.
struct GlassCluster<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        // Buttons edge to edge, with the same 2-point margin at the ends as above and below
        // (Chrome.controlHeight 34 round ToolbarIcon.button's 30), so they sit flush in the glass.
        HStack(spacing: 0) { content }
            .padding(.horizontal, (Chrome.controlHeight - ToolbarIcon.button.height) / 2)
            .frame(height: Chrome.controlHeight)
            .ufolioGlass(in: Capsule(), edge: 0.12)
    }
}

/// "+" in the toolbar's tools: a new tab (the tab row only shows once there's more than one).
struct NewTabToolbarButton: View {
    let model: BrowserModel
    var body: some View {
        ToolbarIconButton(symbol: "plus", help: "New Tab (⌘T)") { model.newTab(focus: true) }
    }
}

/// Empty space in the title bar moves the window, and a double-click does what you chose in
/// System Settings › Desktop & Dock (zoom, fill, minimise or nothing), as a real title bar does.
struct WindowDragArea: View {
    let model: BrowserModel
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .simultaneousGesture(TapGesture(count: 2).onEnded { TitleBarDoubleClick.perform(in: model.window) })
    }
}

enum TitleBarDoubleClick {
    /// (It always zoomed, even for people who set a double-click to minimise or do nothing.)
    static func perform(in window: NSWindow?) {
        guard let window else { return }
        let defaults = UserDefaults.standard   // includes the Mac-wide settings
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        case nil where defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"): window.performMiniaturize(nil)   // older setting
        default: window.performZoom(nil)   // Zoom, and Fill (the closest a window can do itself)
        }
    }
}
