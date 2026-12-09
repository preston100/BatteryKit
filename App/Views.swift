import SwiftUI
import Charts
import AppKit

@main
struct BatteryKitApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        MenuBarExtra {
            ContentView().environmentObject(model)
        } label: {
            MenuLabel(m: model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuLabel: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: m.menuSymbol)
            Text("\(m.battery?.percent ?? 0)%")
        }
    }
}

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var m: Model

    var body: some View {
        ZStack {
            // Solid backdrop for Dark / Light so nothing behind the panel shows through.
            switch m.theme {
            case .dark: Color.black
            case .light: Color(white: 0.95)
            default: Color.clear
            }

            // One container for every glass shape, so they are lit and blended as one surface.
            // It stays in place for every theme: swapping it in and out would rebuild the whole
            // panel, theme picker included, in the middle of a click.
            GlassEffectContainer(spacing: 4) { PanelStack() }
        }
        .frame(width: 420)
        // Liquid Glass: the menu bar window's own backdrop is removed, so each module is real
        // glass over whatever is behind the panel, the way Control Center's modules are.
        .background(WindowBackdrop(clear: m.theme == .glass))
        .animation(.smooth(duration: 0.3), value: m.selectedMetric)
        .animation(.smooth(duration: 0.3), value: m.showSettings)
        .animation(.smooth(duration: 0.3), value: m.showWelcome)
        .animation(.smooth(duration: 0.3), value: m.simple)
        .environment(\.colorScheme, m.theme.scheme ?? m.systemScheme)
        // Explicit text colour: black on Light, white on Dark (secondary text follows automatically).
        .foregroundStyle(m.theme == .light ? Color.black : (m.theme == .dark ? Color.white : Color.primary))
        .onAppear {
            m.scheduleAppearance()
            m.setVisible(true)
        }
        .onDisappear { m.setVisible(false) }
    }
}

/// Everything in the panel, top to bottom.
struct PanelStack: View {
    @EnvironmentObject var m: Model

    var body: some View {
        VStack(spacing: 10) {
            HeaderView()
            if let b = m.banner {
                BannerView(text: b.text, color: b.color)
            }
            if m.updateAvailable, let v = m.latestVersion {
                UpdateBanner(version: v)
            }
            if m.simple {
                SimpleLimitModule()
            } else {
                LimitModule()
                HeatModule()
            }
            if m.showWelcome {
                WelcomePanel()
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else if m.showSettings {
                SettingsPanel()
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else if m.simple {
                SimpleStats()
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else if let metric = m.selectedMetric {
                MetricDetail(metric: metric)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else {
                StatsGrid()
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            FooterView()
        }
        .padding(14)
    }
}

/// Shows or removes the backdrop that the menu bar window draws behind the panel.
/// With it gone, glass panels sample the desktop instead of a flat grey sheet.
struct WindowBackdrop: NSViewRepresentable {
    let clear: Bool

    final class Probe: NSView {
        var clear = false { didSet { apply() } }
        private var hiddenBackdrops: [NSView] = []
        private var original: (opaque: Bool, color: NSColor?)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
            // The window finishes building its chrome after the content is attached.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard let window else { return }
            for v in hiddenBackdrops { v.isHidden = false }
            hiddenBackdrops = []
            // Remember how the window was set up, and put exactly that back for the other themes.
            if original == nil { original = (window.isOpaque, window.backgroundColor) }
            window.isOpaque = clear ? false : (original?.opaque ?? window.isOpaque)
            window.backgroundColor = clear ? .clear : (original?.color ?? window.backgroundColor)
            guard clear, let root = window.contentView?.superview ?? window.contentView else { return }
            hideBackdrops(in: root)
            window.invalidateShadow()
            #if DEBUG
            dump(root, 0)
            #endif
        }

        /// Hides material / glass backdrop views that are not part of our own content.
        private func hideBackdrops(in view: NSView) {
            for sub in view.subviews {
                if isDescendant(of: sub) || sub === self {
                    hideBackdrops(in: sub)      // on the path to our content: look at its siblings
                    continue
                }
                let name = String(describing: type(of: sub))
                let isBackdrop = sub is NSVisualEffectView || name.contains("GlassEffect")
                    || name.contains("Backdrop") || name.contains("BackgroundView")
                if isBackdrop && !sub.isHidden {
                    sub.isHidden = true
                    hiddenBackdrops.append(sub)
                }
            }
        }

        #if DEBUG
        private func dump(_ v: NSView, _ depth: Int) {
            FileHandle.standardError.write("\(String(repeating: "  ", count: depth))\(type(of: v)) hidden=\(v.isHidden) frame=\(v.frame)\n".data(using: .utf8)!)
            if depth < 6 { for s in v.subviews { dump(s, depth + 1) } }
        }
        #endif
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        guard view.clear != clear else { return }
        // Never touch the window in the middle of a SwiftUI update: do it right after.
        DispatchQueue.main.async { [weak view] in
            if let view, view.clear != clear { view.clear = clear }
        }
    }
}

// MARK: - Building blocks

/// A Liquid Glass panel, like a Control Center module.
struct Module<Content: View>: View {
    var padding: CGFloat = 14
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel(.rect(cornerRadius: 22), tint: tint)
    }
}

/// Liquid Glass with a light wash of colour, so panels read as coloured glass rather than grey haze.
func glass(_ tint: Color?, strength: Double = 0.16) -> Glass {
    guard let tint else { return .regular }
    return .regular.tint(tint.opacity(strength))
}

/// Every panel goes through this so the Appearance setting restyles the whole app.
/// `inner` marks a panel that sits on top of another one: glass must not be stacked on glass
/// (it has nothing to refract), so on the glass themes it becomes a soft fill instead.
struct PanelStyle<S: Shape>: ViewModifier {
    @EnvironmentObject var m: Model
    let shape: S
    let tint: Color?
    let strength: Double
    let interactive: Bool
    let inner: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        switch m.theme {
        case .color:
            if inner {
                content.background((tint ?? Color.primary).opacity(tint == nil ? 0.08 : strength), in: shape)
            } else {
                let g = glass(tint, strength: strength)
                content.glassEffect(interactive ? g.interactive() : g, in: shape)
            }
        case .glass:
            // Apple's own Liquid Glass, untinted: colour comes only from what is behind it.
            if inner {
                content
                    .background(Color.primary.opacity(0.08), in: shape)
                    .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
            } else {
                content.glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
            }
        case .dark:
            // Solid black panels, white text. Not see-through.
            content
                .background(Color(white: inner ? 0.17 : 0.1), in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.1), lineWidth: 1))
        case .light:
            // Solid white panels, black text. Not see-through.
            content
                .background(inner ? Color(white: 0.94) : Color.white, in: shape)
                .overlay(shape.stroke(Color.black.opacity(0.08), lineWidth: 1))
                .shadow(color: Color.black.opacity(inner ? 0 : 0.06), radius: 4, y: 1)
        }
    }
}

extension View {
    func panel<S: Shape>(_ shape: S, tint: Color? = nil, strength: Double = 0.16,
                         interactive: Bool = false, inner: Bool = false) -> some View {
        modifier(PanelStyle(shape: shape, tint: tint, strength: strength, interactive: interactive, inner: inner))
    }

    /// Buttons inside a panel: glass buttons on the solid themes, bordered ones on glass panels.
    func panelButton(prominent: Bool = false) -> some View {
        modifier(PanelButtonStyle(prominent: prominent))
    }
}

struct PanelButtonStyle: ViewModifier {
    @EnvironmentObject var m: Model
    let prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        switch (m.theme == .glass || m.theme == .color, prominent) {
        case (true, true): content.buttonStyle(.borderedProminent)
        case (true, false): content.buttonStyle(.bordered)
        case (false, true): content.buttonStyle(.glassProminent)
        case (false, false): content.buttonStyle(.glass)
        }
    }
}

/// Coloured round icon used in module headers and tiles.
struct IconBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                Circle().fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.7)],
                                             startPoint: .top, endPoint: .bottom))
            )
    }
}

struct ModuleHeader<Trailing: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: symbol, tint: tint)
            Text(title).font(.system(.headline, design: .rounded))
            Spacer(minLength: 8)
            trailing
        }
    }
}

struct Pill: View {
    let symbol: String
    let text: String
    var tint: Color = .clear

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.medium))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .panel(.capsule, tint: tint == .clear ? nil : tint, strength: 0.25, inner: true)
    }
}

struct BannerView: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(color)
                .font(.system(size: 15, weight: .semibold))
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .panel(.rect(cornerRadius: 18), tint: color, strength: 0.25)
    }
}

/// Appears on its own when a newer release is on GitHub.
struct UpdateBanner: View {
    @EnvironmentObject var m: Model
    let version: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.blue)
                .font(.system(size: 17, weight: .semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text("BatteryKit \(version) is available").font(.callout.weight(.medium))
                Text("You have \(bkVersion). Updating opens Terminal and asks for your password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Update") { m.installUpdate() }
                .panelButton(prominent: true)
                .tint(.blue)
        }
        .padding(12)
        .panel(.rect(cornerRadius: 18), tint: .blue, strength: 0.2)
    }
}

// MARK: - Header

struct BatteryRing: View {
    let percent: Int
    let limit: Int?
    let color: Color
    let symbol: String

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: 11)
            Circle()
                .trim(from: 0, to: CGFloat(percent) / 100)
                .stroke(
                    AngularGradient(colors: [color.opacity(0.55), color],
                                    center: .center,
                                    startAngle: .degrees(0),
                                    endAngle: .degrees(max(1, 3.6 * Double(percent)))),
                    style: StrokeStyle(lineWidth: 11, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.45), radius: 6)
            if let limit, limit < 100 {
                Capsule()
                    .fill(Color.primary.opacity(0.85))
                    .frame(width: 3, height: 17)
                    .offset(y: -45.5)
                    .rotationEffect(.degrees(Double(limit) * 3.6))
            }
            VStack(spacing: 1) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(color)
                Text("\(percent)%")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .frame(width: 102, height: 102)
        .animation(.smooth(duration: 0.5), value: percent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(limit.map { "Battery \(percent) percent, limit \($0) percent" } ?? "Battery \(percent) percent")
    }
}

struct HeaderView: View {
    @EnvironmentObject var m: Model

    var body: some View {
        let b = m.battery
        HStack(spacing: 16) {
            BatteryRing(percent: b?.percent ?? 0,
                        limit: m.config.enabled ? m.config.limit : nil,
                        color: m.levelColor(b?.percent ?? 0),
                        symbol: m.stateSymbol)

            VStack(alignment: .leading, spacing: 6) {
                Text(m.mode.isEmpty ? "Waiting for service…" : m.mode)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(m.stateColor)
                if !m.detail.isEmpty {
                    Text(m.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    if let t = b?.timeRemainingMin {
                        Pill(symbol: "clock", text: (b?.isCharging ?? false) ? "\(formatMinutes(t)) to full" : "\(formatMinutes(t)) left")
                    }
                    if let b, b.externalConnected {
                        Pill(symbol: "powerplug.fill",
                             text: b.adapterWatts.map { "\($0) W" } ?? "Charger",
                             tint: .green)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .panel(.rect(cornerRadius: 26), tint: m.levelColor(b?.percent ?? 0), strength: 0.14)
    }
}

// MARK: - Charge limit

struct LimitModule: View {
    @EnvironmentObject var m: Model

    private var shownLimit: Int { Int(m.limitDraft ?? Double(m.config.limit)) }

    var body: some View {
        Module(tint: .green) {
            ModuleHeader(title: "Charge Limit", symbol: "battery.75percent", tint: .green) {
                Toggle("", isOn: Binding(get: { m.config.enabled },
                                         set: { v in m.update { $0.enabled = v } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(.green)
                    .accessibilityLabel("Charge limit")
            }

            HStack(alignment: .firstTextBaseline) {
                Text("\(shownLimit)%")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy, value: shownLimit)
                Text("max charge")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .opacity(m.config.enabled ? 1 : 0.4)

            Slider(value: Binding(get: { m.limitDraft ?? Double(m.config.limit) },
                                  set: { m.limitDraft = $0 }),
                   in: 50...100, step: 5,
                   onEditingChanged: { editing in
                       if !editing, let v = m.limitDraft {
                           m.update { $0.limit = Int(v) }
                           m.limitDraft = nil
                       }
                   })
                .tint(.green)
                .disabled(!m.config.enabled)
                .accessibilityLabel("Charge limit")
                .accessibilityValue("\(shownLimit) percent")

            if m.cutOnly && m.config.enabled && m.config.limit < 100 {
                CutOnlyNote()
            }

            HStack(spacing: 6) {
                ForEach([60, 70, 80, 90, 100], id: \.self) { v in
                    presetButton(v)
                }
            }
            .disabled(!m.config.enabled)

            Divider().opacity(0.5)

            HStack(spacing: 10) {
                Image(systemName: "bolt.badge.clock")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Charge to 100% once").font(.callout.weight(.medium))
                    Text("Then goes back to \(m.config.limit)%").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if m.config.topUp {
                    Button("Cancel") { m.update { $0.topUp = false } }
                        .panelButton(prominent: true)
                        .tint(.orange)
                } else {
                    Button("Start") { m.update { $0.topUp = true } }
                        .panelButton()
                }
            }
            .disabled(!m.config.enabled)

            HStack(spacing: 10) {
                Image(systemName: "arrow.down.to.line")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Drain to limit").font(.callout.weight(.medium))
                    Text("Runs on battery while plugged in until it's at the limit")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { m.config.dischargeToLimit },
                                         set: { v in m.update { $0.dischargeToLimit = v } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .tint(.purple)
                    .accessibilityLabel("Drain to limit")
            }
            .disabled(!(m.status?.canCutAdapter ?? false) || !m.config.enabled)
        }
    }

    @ViewBuilder
    private func presetButton(_ v: Int) -> some View {
        let button = Button {
            m.update { $0.limit = v }
        } label: {
            Text("\(v)")
                .font(.system(.callout, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
        }
        if m.config.limit == v {
            button.panelButton(prominent: true).tint(.green)
                .accessibilityLabel("Limit \(v) percent, selected")
        } else {
            button.panelButton()
                .accessibilityLabel("Limit \(v) percent")
        }
    }
}

// MARK: - Heat

struct HeatModule: View {
    @EnvironmentObject var m: Model

    var body: some View {
        Module(tint: .orange) {
            ModuleHeader(title: "Heat Protection", symbol: "thermometer.sun.fill", tint: .orange) {
                Toggle("", isOn: Binding(get: { m.config.heatProtection },
                                         set: { v in m.update { $0.heatProtection = v } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(.orange)
                    .accessibilityLabel("Heat protection")
            }

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pause charging above").font(.callout.weight(.medium))
                    Text(m.cutOnly
                         ? "Runs on battery while it cools, down to \(m.heatFloor)% at most"
                         : "Resumes \(TempUnit.difference(2)) below the limit")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Stepper(value: Binding(get: { m.config.maxTempC },
                                       set: { v in m.update { $0.maxTempC = v } }),
                        in: 30...45, step: 1) {
                    Text(TempUnit.text(m.config.maxTempC, decimals: 0))
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                }
                .accessibilityLabel("Pause charging above")
                .accessibilityValue(TempUnit.text(m.config.maxTempC, decimals: 0))
            }
            .disabled(!m.config.heatProtection)

            if let t = m.temperature {
                TemperatureBar(temp: t, limit: m.config.maxTempC)
            }
        }
    }
}

/// Shown where the limit can only be held by switching to battery power.
struct CutOnlyNote: View {
    var body: some View {
        Label("This macOS only lets BatteryKit hold a limit by switching to battery for a few percent at a time, so the screen may dim and the charging sound may play.",
              systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct TemperatureBar: View {
    let temp: Double
    let limit: Double

    var body: some View {
        let lo = 20.0, hi = 50.0
        let frac = min(1, max(0, (temp - lo) / (hi - lo)))
        let limitFrac = min(1, max(0, (limit - lo) / (hi - lo)))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(LinearGradient(colors: [.teal, .yellow, .orange, .red],
                                             startPoint: .leading, endPoint: .trailing))
                        .mask(alignment: .leading) {
                            Capsule().frame(width: max(8, geo.size.width * frac))
                        }
                    Capsule()
                        .fill(Color.primary.opacity(0.8))
                        .frame(width: 2.5, height: 14)
                        .offset(x: geo.size.width * limitFrac - 1.25)
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text("Battery is \(TempUnit.text(temp)) right now")
                .font(.caption)
                .foregroundStyle(temp >= limit ? Color.orange : Color.secondary)
        }
    }
}

// MARK: - Simple mode

/// The essentials: limiter on/off, a few limits to pick from, and one full charge.
struct SimpleLimitModule: View {
    @EnvironmentObject var m: Model

    var body: some View {
        Module(tint: .green) {
            ModuleHeader(title: "Charge Limit", symbol: "battery.75percent", tint: .green) {
                Toggle("", isOn: Binding(get: { m.config.enabled },
                                         set: { v in m.update { $0.enabled = v } }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(.green)
                    .accessibilityLabel("Charge limit")
            }

            HStack(spacing: 6) {
                ForEach([70, 80, 90, 100], id: \.self) { v in
                    let button = Button {
                        m.update { $0.limit = v }
                    } label: {
                        Text("\(v)%")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    if m.config.limit == v {
                        button.panelButton(prominent: true).tint(.green)
                            .accessibilityLabel("Limit \(v) percent, selected")
                    } else {
                        button.panelButton()
                            .accessibilityLabel("Limit \(v) percent")
                    }
                }
            }
            .disabled(!m.config.enabled)

            if ![70, 80, 90, 100].contains(m.config.limit) && m.config.enabled {
                Text("Limit is \(m.config.limit)% (set in Advanced)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Charge to 100% once").font(.callout.weight(.medium))
                    Text("Then goes back to \(m.config.limit)%").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if m.config.topUp {
                    Button("Cancel") { m.update { $0.topUp = false } }
                        .panelButton(prominent: true)
                        .tint(.orange)
                } else {
                    Button("Start") { m.update { $0.topUp = true } }
                        .panelButton()
                }
            }
            .disabled(!m.config.enabled)
        }
    }
}

/// Three numbers, no charts.
struct SimpleStats: View {
    @EnvironmentObject var m: Model

    var body: some View {
        HStack(spacing: 0) {
            stat(.health)
            Divider().frame(height: 28).opacity(0.5)
            stat(.cycles)
            Divider().frame(height: 28).opacity(0.5)
            stat(.temperature)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .panel(.rect(cornerRadius: 22))
    }

    private func stat(_ metric: Metric) -> some View {
        let t = m.tileText(for: metric)
        return VStack(spacing: 2) {
            Text(t.value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
            Text(t.caption).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Stats grid (4 x 2, tap a tile for its history)

struct StatTile: View {
    let metric: Metric
    let value: String
    let caption: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                IconBadge(symbol: metric.symbol, tint: tint, size: 24)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(value)
                        .font(.system(.title3, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .contentTransition(.numericText())
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .contentShape(.rect(cornerRadius: 18))
            .panel(.rect(cornerRadius: 18), tint: tint, strength: 0.2, interactive: true)
        }
        .buttonStyle(.plain)
        .help("Show \(metric.title.lowercased()) history")
        .accessibilityLabel("\(caption): \(value). Show history")
    }
}

struct StatsGrid: View {
    @EnvironmentObject var m: Model
    private let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        LazyVGrid(columns: cols, spacing: 8) {
            ForEach(Metric.allCases) { metric in
                let t = m.tileText(for: metric)
                StatTile(metric: metric, value: t.value, caption: t.caption,
                         tint: m.tint(for: metric)) {
                    m.selectedMetric = metric
                }
            }
        }
    }
}

// MARK: - Detail panel

struct ChartPoint: Identifiable {
    let id: Int
    let date: Date
    let value: Double
    var apps: [AppUse] = []
}

struct MetricDetail: View {
    @EnvironmentObject var m: Model
    let metric: Metric

    var body: some View {
        let samples = m.samples(in: m.historyRange)
        let live = m.tileText(for: metric)
        let tint = m.tint(for: metric)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconBadge(symbol: metric.symbol, tint: tint, size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text(metric.title).font(.system(.headline, design: .rounded))
                    Text("Now: \(live.value)\(metric == .apps ? " (\(live.caption))" : "")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Picker("", selection: $m.historyRange) {
                    ForEach(HistoryRange.allCases) { r in Text(r.rawValue).tag(r) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 118)
                Button {
                    m.selectedMetric = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                        .panel(.circle, interactive: true)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }

            if metric == .apps {
                LiveAppsList(apps: m.topApps)
                Divider().opacity(0.5)
                Text("Energy used over this period")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                AppsBreakdown(samples: samples)
            } else {
                MetricChart(metric: metric, samples: samples, tint: tint, range: m.historyRange)
            }
        }
        .padding(14)
        .panel(.rect(cornerRadius: 22), tint: tint, strength: 0.12)
    }
}

struct EmptyHistory: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text("Not enough data yet. A point is saved every 2 minutes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
    }
}

struct MetricChart: View {
    @EnvironmentObject var m: Model
    let metric: Metric
    let samples: [HistorySample]
    let tint: Color
    let range: HistoryRange

    private var points: [ChartPoint] {
        let raw = samples.filter { metric.value($0) != nil }
        let step = max(1, raw.count / 300)
        return stride(from: 0, to: raw.count, by: step).enumerated().map { i, idx in
            ChartPoint(id: i, date: raw[idx].date, value: metric.value(raw[idx]) ?? 0, apps: raw[idx].apps)
        }
    }

    private var showsApps: Bool { metric == .using || metric == .charging }

    var body: some View {
        let pts = points
        if pts.count < 2 {
            EmptyHistory()
        } else {
            let vals = pts.map(\.value)
            let lo = vals.min() ?? 0
            let hi = vals.max() ?? 0
            let avg = vals.reduce(0, +) / Double(vals.count)
            let pad = max((hi - lo) * 0.15, metric.minSpan / 2)
            let base = metric == .charging || metric == .using ? max(0, lo - pad) : lo - pad
            let selected = m.chartSelection.flatMap { sel in
                pts.min(by: { abs($0.date.timeIntervalSince(sel)) < abs($1.date.timeIntervalSince(sel)) })
            }

            SelectionReadout(metric: metric, point: selected, tint: tint, showsApps: showsApps)

            Chart {
                ForEach(pts) { p in
                    AreaMark(x: .value("Time", p.date),
                             yStart: .value("Base", base),
                             yEnd: .value(metric.title, p.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [tint.opacity(0.4), tint.opacity(0.0)],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Time", p.date), y: .value(metric.title, p.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(tint)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                }
                if let sp = selected {
                    RuleMark(x: .value("Selected", sp.date))
                        .foregroundStyle(Color.primary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Time", sp.date), y: .value(metric.title, sp.value))
                        .symbolSize(90)
                        .foregroundStyle(tint)
                }
            }
            .chartYScale(domain: base...(hi + pad))
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let d = v.as(Double.self) { Text(metric.format(d)).font(.caption) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: range == .day
                                   ? Date.FormatStyle.dateTime.hour()
                                   : Date.FormatStyle.dateTime.weekday(.abbreviated))
                        .font(.caption)
                }
            }
            // The whole chart area is the hit target: hover or click anywhere, no need to hit the line.
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                if !m.chartPinned { m.chartSelection = date(at: loc, proxy, geo) }
                            case .ended:
                                if !m.chartPinned { m.chartSelection = nil }
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { v in
                                    m.chartPinned = true
                                    m.chartSelection = date(at: v.location, proxy, geo)
                                }
                        )
                }
            }
            .frame(height: 150)

            HStack(spacing: 8) {
                SummaryChip(label: "Low", value: metric.format(lo))
                SummaryChip(label: "Average", value: metric.format(avg))
                SummaryChip(label: "High", value: metric.format(hi))
            }
        }
    }

    private func date(at loc: CGPoint, _ proxy: ChartProxy, _ geo: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame else { return nil }
        let x = loc.x - geo[frame].origin.x
        return proxy.value(atX: x, as: Date.self)
    }
}

/// Shows the value at the hovered/clicked time, plus the top 3 apps then.
struct SelectionReadout: View {
    @EnvironmentObject var m: Model
    let metric: Metric
    let point: ChartPoint?
    let tint: Color
    let showsApps: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let p = point {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(metric.format(p.value))
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                    Text(p.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if m.chartPinned {
                        Button("Clear") {
                            m.chartPinned = false
                            m.chartSelection = nil
                        }
                        .panelButton()
                        .controlSize(.small)
                    }
                }
                if showsApps {
                    if p.apps.isEmpty {
                        Text("No app data for this moment")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(p.apps.prefix(3).enumerated()), id: \.offset) { i, a in
                            HStack(spacing: 8) {
                                Text("\(i + 1)")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 18, height: 18)
                                    .background(tint.opacity(0.25), in: Circle())
                                Text(a.name).font(.callout).lineLimit(1)
                                Spacer()
                                Text(String(format: "≈ %.1f W", a.watts))
                                    .font(.system(.callout, design: .rounded).weight(.semibold))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            } else {
                Label(showsApps ? "Hover or click anywhere on the chart to see the top 3 apps at that time"
                                : "Hover or click anywhere on the chart to see the exact value",
                      systemImage: "hand.point.up.left")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: showsApps ? 104 : 34, alignment: .topLeading)
        .animation(.snappy(duration: 0.15), value: point?.id)
    }
}

struct SummaryChip: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 14))
    }
}

struct LiveAppsList: View {
    let apps: [AppUse]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Right now")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if apps.isEmpty {
                Text("Measuring…").font(.callout).foregroundStyle(.secondary)
            } else {
                let maxW = max(apps.map(\.watts).max() ?? 1, 0.1)
                ForEach(apps, id: \.self) { a in
                    HStack(spacing: 10) {
                        Text(a.name)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: 150, alignment: .leading)
                        GeometryReader { geo in
                            Capsule()
                                .fill(LinearGradient(colors: [Color.pink.opacity(0.6), Color.pink],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(4, geo.size.width * a.watts / maxW))
                        }
                        .frame(height: 6)
                        Text(String(format: "%.1f W", a.watts))
                            .font(.system(.caption, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
    }
}

struct AppsBreakdown: View {
    let samples: [HistorySample]

    struct Row: Identifiable {
        let name: String
        let wh: Double
        var id: String { name }
    }

    private var rows: [Row] {
        var totals: [String: Double] = [:]
        for s in samples {
            for a in s.apps { totals[a.name, default: 0] += a.watts * (2.0 / 60.0) }  // 2-minute samples → Wh
        }
        return totals.map { Row(name: $0.key, wh: $0.value) }
            .filter { $0.wh > 0 }
            .sorted { $0.wh > $1.wh }
            .prefix(7)
            .map { $0 }
    }

    var body: some View {
        let r = rows
        if r.isEmpty {
            EmptyHistory()
        } else {
            // Plain rows instead of a chart: the name, bar and value each get their own space,
            // so long app names can't run into the bars.
            let maxWh = max(r.map(\.wh).max() ?? 1, 0.01)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(r) { row in
                    HStack(spacing: 10) {
                        Text(row.name)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: 150, alignment: .leading)
                        GeometryReader { geo in
                            Capsule()
                                .fill(LinearGradient(colors: [Color.pink.opacity(0.6), Color.pink],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(4, geo.size.width * row.wh / maxWh))
                        }
                        .frame(height: 6)
                        Text(String(format: row.wh >= 10 ? "%.0f Wh" : "%.1f Wh", row.wh))
                            .font(.system(.caption, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .frame(width: 52, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            Text("Estimated energy each app used in this period, based on macOS energy impact.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Footer

struct FooterView: View {
    @EnvironmentObject var m: Model

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(m.daemonAlive ? Color.green : Color.red)
                    .frame(width: 7, height: 7)
                    .shadow(color: (m.daemonAlive ? Color.green : Color.red).opacity(0.6), radius: 3)
                Text(m.shortMethod)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .panel(.capsule)
            .help(m.daemonAlive ? (m.status?.method ?? "") : "The background service is not running")
            .accessibilityElement(children: .combine)

            Spacer(minLength: 4)

            ModePicker()
            ThemePicker()

            Button {
                m.selectedMetric = nil
                m.showSettings.toggle()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
                    .panel(.circle, interactive: true)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }
}

/// One round button of the footer switches.
struct SwitchDot: View {
    let symbol: String
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.75))
                .frame(width: 28, height: 28)
                .background(Circle().fill(selected ? Color.accentColor : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Simple / Advanced switch.
struct ModePicker: View {
    @EnvironmentObject var m: Model

    var body: some View {
        HStack(spacing: 2) {
            SwitchDot(symbol: "rectangle.grid.1x2.fill", title: "Simple", selected: m.simple) { m.simple = true }
            SwitchDot(symbol: "square.grid.3x3.fill", title: "Advanced", selected: !m.simple) { m.simple = false }
        }
        .padding(4)
        .panel(.capsule)
        .animation(.snappy(duration: 0.2), value: m.simple)
    }
}

/// Dark / Light / Color / Liquid Glass switch.
struct ThemePicker: View {
    @EnvironmentObject var m: Model

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTheme.allCases) { t in
                SwitchDot(symbol: t.symbol, title: t.title, selected: m.theme == t) { m.theme = t }
            }
        }
        .padding(4)
        .panel(.capsule)
    }
}

struct WelcomePanel: View {
    @EnvironmentObject var m: Model

    var body: some View {
        let method = m.status?.method ?? "Checking…"
        let canControl = (m.status?.canInhibit ?? false) || (m.status?.canCutAdapter ?? false)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconBadge(symbol: "leaf.fill", tint: .green, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Welcome to BatteryKit").font(.system(.title3, design: .rounded).weight(.bold))
                    Text("Keeps your battery at the limit you choose").font(.callout).foregroundStyle(.secondary)
                }
            }

            WelcomeStep(number: 1,
                        title: m.daemonAlive ? (canControl ? "Your Mac supports charge control" : "Your macOS blocks charge control")
                                             : "Starting the background service…",
                        detail: m.daemonAlive
                            ? (canControl ? "Method: \(method). Your limit stays on through restarts and sleep."
                                            + (m.cutOnly ? " This macOS only allows holding the limit by switching to battery for a few percent at a time." : "")
                                          : "You'll still get all the battery stats. For a limit, use Apple's Charge Limit in System Settings.")
                            : "This takes a few seconds after installing.",
                        ok: m.daemonAlive && canControl)

            WelcomeStep(number: 2,
                        title: "Turn off Apple's battery controls",
                        detail: "In Battery settings, click ⓘ next to Charging: turn Optimized Battery Charging off and set Charge Limit to 100%. Otherwise macOS fights your limit.",
                        ok: nil)
            Button {
                m.openBatterySettings()
            } label: {
                Label("Open Battery Settings", systemImage: "gear").frame(maxWidth: .infinity)
            }
            .panelButton()

            WelcomeStep(number: 3,
                        title: "Pick your limit",
                        detail: "80% is a good everyday choice. Use \"Charge to 100% once\" before a long day away from a charger.",
                        ok: nil)

            Button {
                m.finishWelcome()
            } label: {
                Text("Get Started").frame(maxWidth: .infinity)
            }
            .panelButton(prominent: true)
            .tint(.green)
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(.rect(cornerRadius: 22), tint: .green, strength: 0.1)
    }
}

struct WelcomeStep: View {
    let number: Int
    let title: String
    let detail: String
    let ok: Bool?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(ok == true ? Color.green : (ok == false ? Color.orange : Color.primary.opacity(0.12)))
                if let ok {
                    Image(systemName: ok ? "checkmark" : "exclamationmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.caption.weight(.bold))
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsPanel: View {
    @EnvironmentObject var m: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconBadge(symbol: "gearshape.fill", tint: .gray, size: 30)
                Text("Settings").font(.system(.headline, design: .rounded))
                Spacer()
                Button {
                    m.showSettings = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                        .panel(.circle, interactive: true)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Appearance").font(.subheadline.weight(.semibold))
                Picker("", selection: $m.theme) {
                    ForEach(AppTheme.allCases) { t in Text(t.title).tag(t) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Appearance")
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Panel").font(.subheadline.weight(.semibold))
                    Picker("", selection: $m.simple) {
                        Text("Simple").tag(true)
                        Text("Advanced").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Panel")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Temperature").font(.subheadline.weight(.semibold))
                    Picker("", selection: $m.fahrenheit) {
                        Text("°C").tag(false)
                        Text("°F").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 110)
                    .accessibilityLabel("Temperature unit")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Start charging again when it drops below the limit by").font(.subheadline.weight(.semibold))
                Picker("", selection: Binding(get: { m.config.sailingGap },
                                              set: { v in m.update { $0.sailingGap = v } })) {
                    ForEach([2, 3, 5, 10], id: \.self) { g in Text("\(g)%").tag(g) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Recharge gap")
                if m.status?.method.hasPrefix("Firmware") == true {
                    Text("Not used on this Mac: its firmware holds the limit and picks the recharge point itself.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Calibrate for better accuracy").font(.subheadline.weight(.semibold))
                Text("Charges to 100% once, then goes back to your \(m.config.limit)% limit. Doing this about once a month keeps the health and percentage readings accurate.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if m.config.topUp {
                        Label("Calibrating… charging to 100%", systemImage: "bolt.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                        Spacer()
                        Button("Cancel") { m.update { $0.topUp = false } }
                            .panelButton()
                    } else {
                        Text(m.lastCalibrated.map { "Last full charge: \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "No full charge recorded yet")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Calibrate") { m.calibrate() }
                            .panelButton(prominent: true)
                            .tint(.green)
                            .disabled(!m.config.enabled)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: BKPaths.log))
                } label: { Text("Open Log").frame(maxWidth: .infinity) }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(m.diagnostics(), forType: .string)
                } label: { Text("Copy Diagnostics").frame(maxWidth: .infinity) }
            }
            .panelButton()

            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit menu bar app (limit stays on)").frame(maxWidth: .infinity)
            }
            .panelButton()

            HStack(spacing: 8) {
                Image(systemName: m.updateAvailable ? "arrow.down.circle.fill" : "checkmark.seal.fill")
                    .foregroundStyle(m.updateAvailable ? Color.blue : Color.green)
                Group {
                    if m.updateAvailable, let v = m.latestVersion {
                        Text("Update available: \(v)")
                    } else if m.latestVersion != nil {
                        Text("You're up to date")
                    } else if m.updateCheckFailed {
                        Text("Couldn't check for updates")
                    } else {
                        Text("Checking for updates…")
                    }
                }
                .font(.callout)
                Spacer()
                Button(m.updateAvailable ? "Update" : "GitHub") {
                    if m.updateAvailable { m.installUpdate() } else { NSWorkspace.shared.open(bkRepoURL) }
                }
                .panelButton()
            }

            Button(role: .destructive) {
                m.uninstall()
            } label: {
                Text("Uninstall BatteryKit").frame(maxWidth: .infinity)
            }
            .panelButton()
            .tint(.red)

            VStack(spacing: 2) {
                if m.daemonAlive, let method = m.status?.method {
                    Text("Control method: \(method)")
                }
                Text("BatteryKit \(bkVersion) · free and open source · not affiliated with Apple")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(.rect(cornerRadius: 22), tint: .gray, strength: 0.1)
    }
}
