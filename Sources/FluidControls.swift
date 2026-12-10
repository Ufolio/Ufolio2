import SwiftUI

// Project Fluid: controls drawn by Ufolio itself, light enough to build in a moment and animated
// with nothing but shapes (no pictures, blur or extra windows, so they cost next to no memory).

/// A switch like the iPhone's: the knob glides across on a soft spring, the track fills with the
/// accent colour, and the knob stretches a little while you hold it. Replaces macOS's own switch
/// control, which was a separate AppKit view per switch: a Settings page with twenty of them took
/// noticeably longer to open.
struct FluidSwitchStyle: ToggleStyle {
    var size = CGSize(width: 38, height: 22)

    func makeBody(configuration: Configuration) -> some View {
        // The Mac's own switch (Liquid Glass on macOS 26).
        Toggle(isOn: configuration.$isOn) { configuration.label }
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(size.height < 20 ? .mini : .small)
    }
}

struct LegacyFluidSwitch: View {
    @Binding var isOn: Bool
    var size = CGSize(width: 38, height: 22)
    @Environment(\.isEnabled) private var enabled

    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.72)

    var body: some View {
        Button { withAnimation(Self.spring) { isOn.toggle() } } label: { EmptyView() }
            .buttonStyle(Track(isOn: isOn, size: size))
            .opacity(enabled ? 1 : 0.45)
            // A change from elsewhere (a menu, another window) glides too.
            .animation(Self.spring, value: isOn)
    }

    private struct Track: ButtonStyle {
        let isOn: Bool
        let size: CGSize

        func makeBody(configuration: Configuration) -> some View {
            let inset: CGFloat = 2
            let knob = size.height - inset * 2
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Color.accentColor : Color.primary.opacity(0.13))
                Capsule().strokeBorder(Color.primary.opacity(isOn ? 0 : 0.06), lineWidth: 0.5)
                Knob(pressed: configuration.isPressed, width: knob + (configuration.isPressed ? 6 : 0), height: knob)
                    .padding(inset)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Capsule())
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: configuration.isPressed)
        }
    }
}

/// A drop-down drawn by Ufolio: the chosen value with up/down arrows, which opens a small panel of
/// choices that glide in one after another; picking one slides the tick across to it before the
/// panel closes. Replaces macOS's pop-up button in Settings, each of which was an AppKit view of
/// its own that the page had to build, lay out and track the pointer for. Shapes and text only;
/// the panel exists only while open.
struct LegacyFluidPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    @State private var open = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    init(selection: Binding<Value>, options: [(Value, String)]) {
        _selection = selection
        self.options = options.map { (value: $0.0, label: $0.1) }
    }

    /// The chosen value's name, or "Custom" for one that isn't in the list (left by an older
    /// version, say): the button used to go blank.
    private var current: String { options.first { $0.value == selection }?.label ?? "Custom" }

    var body: some View {
        Button { open.toggle() } label: {
            // Every dropdown is the same size as every Settings button (they used to fit their words).
            HStack(spacing: 6) {
                Text(current)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(hovering || open ? Color.accentColor : Color.primary)
            .padding(.leading, 14).padding(.trailing, 12)
            .frame(width: SettingsButtonStyle.size.width, height: SettingsButtonStyle.size.height)
            .background(Capsule().fill(hovering || open ? SettingsColors.violetSoft : SettingsColors.raised))
            .scaleEffect(open ? 0.97 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.18), value: hovering)
        .animation(LegacyFluidSwitch.spring, value: open)
        .animation(.easeOut(duration: 0.15), value: selection)
        .fixedSize()
        .glassPopover(isPresented: $open, arrowEdge: .bottom) {
            FluidPickerList(options: options, selection: selection) { picked in
                withAnimation(.easeOut(duration: 0.15)) { selection = picked }
                // A moment to see the tick move, then the panel goes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { open = false }
            }
        }
        .accessibilityRepresentation {
            Picker("", selection: $selection) { ForEach(options, id: \.value) { Text($0.label).tag($0.value) } }
        }
    }
}

private struct FluidPickerList<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    let selection: Value
    let choose: (Value) -> Void
    @State private var shown = false
    @State private var picked: Value?
    @State private var hovered: Value?
    @Namespace private var tick

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(options.enumerated()), id: \.element.value) { index, option in
                let chosen = (picked ?? selection) == option.value
                Button { picked = option.value; choose(option.value) } label: {
                    HStack(spacing: 7) {
                        ZStack {
                            if chosen {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                                    .matchedGeometryEffect(id: "tick", in: tick)
                            }
                        }
                        .frame(width: 12)
                        Text(option.label).font(.system(size: 13)).lineLimit(1)
                        Spacer(minLength: 10)
                    }
                    .foregroundStyle(hovered == option.value ? Color.white : Color.primary)
                    .padding(.horizontal, 9)
                    .frame(height: 27)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovered == option.value ? Color.accentColor : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in if inside { hovered = option.value } else if hovered == option.value { hovered = nil } }
                // Each choice glides in just after the one above it.
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : -5)
                .animation(.spring(response: 0.32, dampingFraction: 0.82).delay(Double(min(index, 10)) * 0.015), value: shown)
            }
        }
        .padding(6)
        .frame(minWidth: 170)
        .animation(.easeOut(duration: 0.15), value: picked)
        .animation(.snappy(duration: 0.12), value: hovered)
        .onAppear { shown = true }
    }
}


/// Settings' one button style, the website's pill: every button the same width and height, its
/// words centred (shrinking a little rather than growing the button). Soft grey, turning violet
/// under the pointer; red for destructive ones.
struct SettingsButtonStyle: ButtonStyle {
    static let size = CGSize(width: 164, height: 32)
    /// The main action (Add, Save): filled with the accent colour, white words.
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(configuration: configuration, prominent: prominent)
    }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        private var fill: Color {
            if prominent { return Color.accentColor.opacity(lit ? 0.88 : 1) }
            if lit { return destructive ? Color.red.opacity(0.1) : SettingsColors.violetSoft }
            return SettingsColors.raised
        }

        private var destructive: Bool { configuration.role == .destructive }
        private var lit: Bool { hovering && enabled }

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .tracking(-0.1)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(prominent ? Color.white : destructive ? Color.red : lit ? Color.accentColor : Color.primary)
                .padding(.horizontal, 14)
                .frame(width: SettingsButtonStyle.size.width, height: SettingsButtonStyle.size.height)
                .background(Capsule().fill(fill))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(SettingsMotion.hover, value: hovering)
                .animation(.spring(response: 0.22, dampingFraction: 0.8), value: configuration.isPressed)
        }
    }
}

/// Settings' text boxes: the same height and pill shape as its buttons, soft grey, with a violet
/// ring while you type in one.
struct SettingsFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        Field(field: configuration)
    }

    private struct Field: View {
        let field: TextField<SettingsFieldStyle._Label>
        @FocusState private var focused: Bool
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            field
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .padding(.horizontal, 14)
                .frame(height: SettingsButtonStyle.size.height)
                .background(Capsule().fill(SettingsColors.raised))
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(focused ? 0.6 : 0), lineWidth: 1.5))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Capsule())
                .onTapGesture { focused = true }
                .animation(SettingsMotion.hover, value: focused)
        }
    }
}


/// The switch's knob. On macOS 26, Liquid Glass: pressed, it swells into a clear lens with the
/// track glowing through it, then settles back to solid white as it lets go. Before 26, the
/// white knob, stretching a little as it's pressed.
private struct Knob: View {
    let pressed: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        if #available(macOS 26.0, *) {
            Capsule()
                .fill(Color.white.opacity(pressed ? 0.12 : 1))
                .frame(width: width, height: height)
                .glassEffect(.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(pressed ? 0.55 : 0), lineWidth: 0.75))
                .shadow(color: .black.opacity(pressed ? 0.1 : 0.16), radius: pressed ? 5 : 2.5, y: 1.5)
                .scaleEffect(pressed ? 1.35 : 1)
                .animation(.spring(response: 0.28, dampingFraction: 0.62), value: pressed)
        } else {
            Capsule()
                .fill(Color.white)
                .frame(width: width, height: height)
                .shadow(color: .black.opacity(0.08), radius: 0.5, y: 0.5)
                .shadow(color: .black.opacity(0.14), radius: 3, y: 1.5)
        }
    }
}


/// A switch on its own: the Mac's own.
struct FluidSwitch: View {
    @Binding var isOn: Bool
    var size = CGSize(width: 38, height: 22)
    var body: some View {
        Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(size.height < 20 ? .mini : .small)
    }
}

/// A choice from a list: the Mac's own pop-up menu.
struct FluidPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    init(selection: Binding<Value>, options: [(Value, String)]) {
        _selection = selection
        self.options = options.map { (value: $0.0, label: $0.1) }
    }

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.value) { option in Text(option.label).tag(option.value) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
    }
}
