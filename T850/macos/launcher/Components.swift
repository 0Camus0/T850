import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255.0,
                  green: Double((hex >> 8) & 0xFF) / 255.0,
                  blue: Double(hex & 0xFF) / 255.0,
                  opacity: 1.0)
    }

    static let t850Background = Color(hex: 0x1B1B2F)
    static let t850Surface = Color(hex: 0x162447)
    static let t850Surface2 = Color(hex: 0x1F4068)
    static let t850Accent = Color(hex: 0x6C63FF)
    static let t850AccentHover = Color(hex: 0x8B85FF)
    static let t850Text = Color(hex: 0xE0E0E0)
    static let t850Subtext = Color(hex: 0xA6ADC8)
    static let t850Green = Color(hex: 0xA6E3A1)
    static let t850Red = Color(hex: 0xF38BA8)
    static let t850Yellow = Color(hex: 0xF9E2AF)
    static let t850YellowDim = Color(hex: 0xE8D9A0)
    static let t850Dark = Color(hex: 0x1E1E2E)
    static let t850Output = Color(hex: 0x0D1117)
    static let t850OutputText = Color(hex: 0xC9D1D9)
}

struct SectionCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.t850Accent)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.t850Surface)
        .cornerRadius(8)
    }
}

struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(.t850Subtext)
    }
}

struct ChoiceOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

struct RadioRow<Value: Hashable>: View {
    let options: [ChoiceOption<Value>]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 12) {
            ForEach(options) { option in
                Button(action: { selection = option.value }) {
                    HStack(spacing: 5) {
                        ZStack {
                            Circle()
                                .stroke(Color.t850Subtext, lineWidth: 1.5)
                                .frame(width: 14, height: 14)
                            if selection == option.value {
                                Circle()
                                    .fill(Color.t850Accent)
                                    .frame(width: 8, height: 8)
                            }
                        }
                        Text(option.label)
                            .font(.system(size: 12))
                            .foregroundColor(.t850Text)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct LauncherButton: View {
    let title: String
    let background: Color
    let foreground: Color
    var height: CGFloat = 32
    var fontSize: CGFloat = 13
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundColor(foreground)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(background.opacity(isEnabled ? 1.0 : 0.45))
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }
}

struct LauncherTextField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat? = nil

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(.t850Text)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .frame(width: width)
            .background(Color.t850Surface2)
            .cornerRadius(4)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.t850Surface2, lineWidth: 1))
    }
}

struct LauncherPicker<Value: Hashable>: View {
    let options: [ChoiceOption<Value>]
    @Binding var selection: Value

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options) { option in
                Text(option.label).tag(option.value)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .tint(.t850Text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct OutputPanel: View {
    let text: String
    var maxHeight: CGFloat = 160
    var isError: Bool = false
    @State private var followTail = true

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        // First after the view update, then after layout has grown the text.
        DispatchQueue.main.async {
            guard followTail else { return }
            proxy.scrollTo("outputEnd", anchor: .bottom)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                guard followTail else { return }
                proxy.scrollTo("outputEnd", anchor: .bottom)
            }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? " " : text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(isError ? Color.t850Red : Color.t850OutputText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .id("outputEnd")
                    .background(ScrollBottomObserver(followTail: $followTail).frame(width: 0, height: 0))
            }
            .frame(maxHeight: maxHeight)
            .background(Color.t850Output)
            .cornerRadius(4)
            .onAppear {
                scrollToEnd(proxy)
            }
            .onChange(of: text) { _, newValue in
                if newValue.isEmpty {
                    followTail = true
                    return
                }
                scrollToEnd(proxy)
            }
        }
    }
}

/// Observes the enclosing SwiftUI ScrollView's clip view and reports whether
/// the visible rect is at the bottom, so OutputPanel can follow new output
/// unless the user scrolled up.
private struct ScrollBottomObserver: NSViewRepresentable {
    @Binding var followTail: Bool

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onAtBottom = { atBottom in
            if followTail != atBottom { followTail = atBottom }
        }
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onAtBottom = { atBottom in
            if followTail != atBottom { followTail = atBottom }
        }
        nsView.attachIfNeeded()
    }

    static func dismantleNSView(_ nsView: ObserverView, coordinator: ()) {
        nsView.detach()
    }

    final class ObserverView: NSView {
        weak var scrollView: NSScrollView?
        var token: NSObjectProtocol?
        var onAtBottom: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfNeeded()
        }

        func attachIfNeeded() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let found = self.enclosingScrollView else { return }
                if self.scrollView === found, self.token != nil { return }
                self.detach()
                self.scrollView = found
                found.contentView.postsBoundsChangedNotifications = true
                self.token = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                     object: found.contentView,
                                                                     queue: .main) { [weak self] _ in
                    self?.notify()
                }
            }
        }

        func detach() {
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
        }

        private func notify() {
            guard let scrollView, let documentView = scrollView.documentView else { return }
            let visibleMaxY = scrollView.contentView.bounds.maxY
            let atBottom = documentView.frame.height - visibleMaxY <= 4
            onAtBottom?(atBottom)
        }
    }
}
