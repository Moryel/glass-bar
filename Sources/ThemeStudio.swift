import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Theme Studio, a page in the Hub: edits glass themes and skins without writing JSON. The draft shows on the
// Touch Bar while you edit; leaving the Hub without saving puts the saved theme back.

final class StudioModel: ObservableObject {
    enum Part: String, CaseIterable {
        case general, look, text, effects, code

        var name: String {
            switch self {
            case .general: L("General")
            case .look: L("Appearance")
            case .text: L("Text and Icons")
            case .effects: L("Sound and Effects")
            case .code: L("Code")
            }
        }
    }

    let d: AppState
    private let original: Theme
    @Published var themes = ThemeStore.shared.all
    @Published var draft: Theme {
        didSet {
            guard draft != oldValue else { return }
            d.apply(draft)
            previewState.theme = draft
            // slider drags and typing make one undo step
            if !isUndoing && (Date().timeIntervalSince(lastChange) > 0.7 || undoStack.isEmpty) {
                undoStack.append(oldValue)
                if undoStack.count > 100 { undoStack.removeFirst() }
                redoStack = []
            }
            lastChange = Date()
        }
    }
    @Published var screen = StudioScreen.finder {
        didSet { previewState.previewBundleID = screen.bundleID; previewState.objectWillChange.send() }
    }
    @Published var selected: StudioTarget?
    /// 0 fits the window
    @Published var zoom = 0.0
    /// what a color chip changes when dropped
    @Published var paint = "fill"
    @Published var customColor = Color(hex: 0x0A84FF)
    @Published var undoStack: [Theme] = []
    @Published var redoStack: [Theme] = []
    var isUndoing = false
    private var lastChange = Date.distantPast

    /// the native bars are drawn on this, never on the real AppState
    lazy var previewState: AppState = {
        let a = AppState()
        a.isPreview = true
        a.previewBundleID = screen.bundleID
        a.theme = draft
        return a
    }()
    @Published var saved: Theme
    @Published var message = ""
    @Published var part = Part.general
    @Published var role = "active"
    @Published var previewValue: Float = 0.6
    /// the three-step New Theme sheet; holds the theme that was open before it
    @Published var quickStart: Theme?
    @Published var quickStarter = Starter.dark
    @Published var quickName = ""

    init(_ d: AppState) {
        self.d = d
        original = d.theme
        draft = d.theme
        saved = d.theme
        // screenshot testing: -studioScreen calculator -studioPick operator
        if let s = UserDefaults.standard.string(forKey: "studioScreen").flatMap(StudioScreen.init(rawValue:)) { screen = s }
        if let k = UserDefaults.standard.string(forKey: "studioPick") {
            pick(["bar": .bar, "button": .button, "group": .group, "slider": .slider][k] ?? .role(k))
        }
        if let s = UserDefaults.standard.string(forKey: "studioStarter").flatMap(Starter.init(rawValue:)) { newTheme(starter: s) }
        if UserDefaults.standard.bool(forKey: "studioQuick") { DispatchQueue.main.async { self.openQuickStart() } }
        // screenshot testing: -studioPart look
        if let p = UserDefaults.standard.string(forKey: "studioPart").flatMap(Part.init(rawValue:)), parts.contains(p) { part = p }
    }

    var isDirty: Bool { draft != saved }
    var parts: [Part] { draft.isSkin ? Part.allCases : [.general, .look, .text, .code] }

    /// Called when the Hub closes: unsaved changes don't stay on the bar.
    func close() {
        guard isDirty || ThemeStore.shared.theme(id: draft.id) == nil else { return }
        d.apply(ThemeStore.shared.theme(id: saved.id) ?? original)
    }

    func select(_ t: Theme) {
        isUndoing = true
        draft = t
        isUndoing = false
        saved = t
        undoStack = []
        redoStack = []
        selected = nil
        message = ""
        if !parts.contains(part) { part = .general }
    }

    /// The draft as theme.json, for the Code tab.
    var code: String { (try? ThemeStore.shared.encode(draft)).flatMap { String(data: $0, encoding: .utf8) } ?? "" }

    /// What the text would be as a theme, and the first thing wrong with it. The id and the package stay the draft's.
    func decoded(_ s: String) -> (theme: Theme?, problem: String) {
        do {
            var t = try JSONDecoder().decode(Theme.self, from: Data(s.utf8))
            t.id = draft.id
            t.baseURL = draft.baseURL
            var problems: [String] = []
            t.check { problems.append($0) }
            return (t, problems.first ?? "")
        } catch {
            return (nil, error.short)
        }
    }

    /// A skin's colors from four picks: the pressed, group and role colors follow.
    func applyPalette(bar: Color? = nil, button: Color? = nil, text: Color? = nil, accent: Color? = nil) {
        var t = draft
        var s = t.skin ?? Skin()
        let p = palette
        let button = button ?? p.button, text = text ?? p.text, accent = accent ?? p.accent
        if let bar { var b = s.bar ?? BarStyle(); b.fill = bar.hexString; s.bar = b }
        var b = s.button ?? LayerPatch()
        b.fill = button.hexString
        b.text = text.hexString
        if b.border != nil && b.border != "none" { b.borderColor = button.mixed(text, 0.25).hexString }
        s.button = b
        var pressed = s.pressed ?? LayerPatch()
        pressed.fill = button.mixed(text, 0.22).hexString
        s.pressed = pressed
        if s.group != nil { s.group?.fill = button.hexString }
        t.skin = s
        let onAccent = accent.isLight ? "#000000" : "#FFFFFF"
        t.roles["active", default: LayerPatch()].fill = button.mixed(text, 0.35).hexString
        for k in ["primary", "accent"] {
            t.roles[k, default: LayerPatch()].fill = accent.hexString
            t.roles[k, default: LayerPatch()].text = onAccent
        }
        t.sliderColor = accent.hexString
        draft = t
    }

    var palette: (bar: Color, button: Color, text: Color, accent: Color) {
        let s = draft.skin
        return (s?.bar?.fill.flatMap(Color.init(hexString:)) ?? .black,
                s?.button?.fill.flatMap(Color.init(hexString:)) ?? Color(hex: 0x26262C),
                s?.button?.text.flatMap(Color.init(hexString:)) ?? .white,
                draft.roles["primary"]?.fill.flatMap(Color.init(hexString:)) ?? Color(hex: 0x0A84FF))
    }

    /// A new skin from a starting look, already complete: every part has a color.
    func newTheme(starter: Starter) {
        newTheme(skin: true)
        var t = draft
        t.name = starter.name
        t.id = ThemeStore.newID(t.name)
        t.skin = starter.skin
        saved = t
        isUndoing = true
        draft = t
        isUndoing = false
        let c = starter.colors
        applyPalette(bar: Color(hex: c.0), button: Color(hex: c.1), text: Color(hex: c.2), accent: Color(hex: c.3))
        saved = draft
        undoStack = []
        part = .look
    }

    enum Starter: String, CaseIterable {
        case dark, light, outline, pixel, terminal

        var name: String {
            switch self {
            case .dark: L("Dark")
            case .light: L("Light")
            case .outline: L("Outline")
            case .pixel: L("Pixel")
            case .terminal: L("Terminal")
            }
        }

        /// bar, button, text, accent
        var colors: (UInt32, UInt32, UInt32, UInt32) {
            switch self {
            case .dark: (0x101014, 0x26262C, 0xF2F2F2, 0x0A84FF)
            case .light: (0xECECEF, 0x2C2C2E, 0xFFFFFF, 0x007AFF)
            case .outline: (0x0B0B12, 0x0B0B12, 0x7DF9FF, 0xFF3EA5)
            case .pixel: (0x1B1B3A, 0xF4C430, 0x1B1B3A, 0xE84855)
            case .terminal: (0x000000, 0x000000, 0x33FF66, 0x33FF66)
            }
        }

        var skin: Skin {
            switch self {
            case .dark: Skin(bar: BarStyle(), button: LayerPatch(border: "none", radius: 7), pressed: LayerPatch(), text: TextStyle(font: "system"))
            case .light: Skin(bar: BarStyle(), button: LayerPatch(border: "none", radius: 9, shadow: 1), pressed: LayerPatch(),
                              text: TextStyle(font: "rounded"))
            case .outline: Skin(bar: BarStyle(), button: LayerPatch(border: "solid", borderWidth: 1.5, radius: 10, glow: 0.6), pressed: LayerPatch(),
                                text: TextStyle(font: "rounded"), press: "pop")
            case .pixel: Skin(bar: BarStyle(pattern: "grid"), button: LayerPatch(border: "pixel", borderWidth: 2, radius: 0, bevel: true),
                              pressed: LayerPatch(), text: TextStyle(font: "mono", weight: "bold"), press: "pop")
            case .terminal: Skin(bar: BarStyle(overlay: "scanlines"), button: LayerPatch(border: "ascii", chars: "[ ]"),
                                 pressed: LayerPatch(invert: true), text: TextStyle(font: "mono"), press: "none")
            }
        }
    }

    func newTheme(skin: Bool) {
        var t = skin ? Theme(id: "", name: L("New Skin"), skin: Skin(
            bar: BarStyle(fill: "#101014"),
            button: LayerPatch(fill: "#26262C", text: "#F2F2F2", border: "solid", borderWidth: 1, borderColor: "#3A3A44", radius: 6),
            pressed: LayerPatch(fill: "#3A3A44"),
            text: TextStyle(font: "system"))) : Theme(id: "", name: L("New Theme"))
        t.id = ThemeStore.newID(t.name)
        t.author = NSFullUserName()
        saved = t
        draft = t
        message = ""
        part = .general
    }

    func duplicate() {
        var t = draft
        t.name = draft.displayName + " " + L("Copy")
        t.id = ThemeStore.newID(t.name)
        t.version = 1
        if t.author.isEmpty { t.author = NSFullUserName() }
        do { select(try ThemeStore.shared.save(t)); themes = ThemeStore.shared.all; message = L("Saved") } catch { message = error.localizedDescription }
    }

    func save() {
        var t = draft
        if t.isBuiltIn {
            if t.name == saved.name { t.name = t.displayName + " " + L("Copy") }
            t.id = ThemeStore.newID(t.name)
            if t.author.isEmpty { t.author = NSFullUserName() }
        } else if isDirty {
            t.version += 1
        }
        do {
            t = try ThemeStore.shared.save(t)
            themes = ThemeStore.shared.all
            saved = t
            draft = t
            message = L("Saved")
        } catch { message = error.localizedDescription }
    }

    func delete() {
        guard !draft.isBuiltIn else { return }
        ThemeStore.shared.delete(draft.id)
        themes = ThemeStore.shared.all
        select(.classic)
    }

    func revert() { draft = saved }

    func export() {
        if let s = ThemeFile.save(draft) { message = s }
    }

    func importFile() {
        if let url = ThemeFile.pick() { install(url) }
    }

    func install(_ url: URL) {
        do { select(try ThemeFile.install(url)); themes = ThemeStore.shared.all } catch { message = L("Could not read the theme file.") }
    }

    // MARK: assets

    /// Files in the theme's package, theme.json and the preview left out.
    var assets: [String] {
        guard let base = draft.baseURL else { return [] }
        let l = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        return l.filter { !$0.hasPrefix(".") && $0 != "theme.json" && $0 != "preview.png" }.sorted()
    }

    func assets(_ extensions: Set<String>) -> [String] { assets.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) } }

    /// Fonts, images and sounds are copied into the package; a single-file theme becomes a package first.
    func addAssets() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.font, .image, .audio]
        p.allowsMultipleSelection = true
        p.message = L("Fonts, images and sounds are copied into the theme.")
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, !p.urls.isEmpty else { return }
        if draft.isBuiltIn || draft.baseURL == nil || isDirty { save() }
        do {
            if draft.baseURL == nil {
                let t = try ThemeStore.shared.makePackage(draft)
                saved = t
                draft = t
            }
            guard let base = draft.baseURL else { return }
            for u in p.urls {
                let to = base.appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.removeItem(at: to)
                try FileManager.default.copyItem(at: u, to: to)
            }
            Theme.images = [:]
            objectWillChange.send()
            message = String(format: L("%d files added"), p.urls.count)
        } catch { message = error.localizedDescription }
    }

    func removeAsset(_ name: String) {
        guard let base = draft.baseURL else { return }
        try? FileManager.default.trashItem(at: base.appendingPathComponent(name), resultingItemURL: nil)
        objectWillChange.send()
    }

    // MARK: bindings into the skin

    func skin<T>(_ k: WritableKeyPath<Skin, T?>, empty: T) -> Binding<T> where T: Equatable {
        Binding(get: { self.draft.skin?[keyPath: k] ?? empty }, set: { v in
            var s = self.draft.skin ?? Skin()
            s[keyPath: k] = v == empty ? nil : v
            self.draft.skin = s
        })
    }

    func roleLayer(_ key: String) -> Binding<LayerPatch> {
        Binding(get: { self.draft.roles[key] ?? LayerPatch() }, set: { self.draft.roles[key] = $0 == LayerPatch() ? nil : $0 })
    }
}

extension ThemeStore {
    /// Turns a saved single-file theme into a package folder so it can carry fonts, images and sounds.
    func makePackage(_ t: Theme) throws -> Theme {
        let fm = FileManager.default
        if let old = locations[t.id] { try? fm.removeItem(at: old) }
        let to = folder.appendingPathComponent(t.id + ".glasstheme")
        try? fm.removeItem(at: to)
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        var p = t
        p.baseURL = to
        try encode(p).write(to: to.appendingPathComponent("theme.json"), options: .atomic)
        reload()
        return p
    }
}

// MARK: quick start

extension StudioModel {
    func openQuickStart() {
        quickStart = saved
        quickName = ""
        pickStarter(.dark)
    }

    func pickStarter(_ s: Starter) {
        quickStarter = s
        newTheme(starter: s)
        if !quickName.isEmpty { draft.name = quickName }
    }

    func cancelQuickStart() {
        if let t = quickStart { select(ThemeStore.shared.theme(id: t.id) ?? t) }
        quickStart = nil
    }

    /// Saves the new theme; "More Options" keeps it open in the studio instead.
    func finishQuickStart(save: Bool) {
        let name = quickName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { draft.name = name; draft.id = ThemeStore.newID(name) }
        quickStart = nil
        if save { self.save() } else { part = .look }
    }

    /// Text that would be hard to read on the Touch Bar, in plain words.
    var contrastProblems: [String] {
        let t = draft
        guard t.isSkin else { return [] }
        let bar = t.skin?.bar?.fill.flatMap(Color.init(hexString:)) ?? .black
        var l: [String] = []
        let b = t.layer(nil)
        if Color.contrast(b.text, b.fill ?? bar) < 3 { l.append(L("Button text is hard to read on the buttons.")) }
        if b.fill != nil, Color.contrast(t.barText, bar) < 2 { l.append(L("Song titles and times are hard to read on the background.")) }
        let p = t.layer(.primary)
        if Color.contrast(p.text, p.fill ?? bar) < 3 { l.append(L("Text on accent buttons is hard to read.")) }
        let a = t.layer(.active)
        if Color.contrast(a.text, a.fill ?? bar) < 3 { l.append(L("Text on switched-on buttons is hard to read.")) }
        return l
    }
}

extension Color {
    /// WCAG contrast ratio, 1 (none) to 21 (black on white).
    static func contrast(_ a: Color, _ b: Color) -> Double {
        func lum(_ c: Color) -> Double {
            guard let n = NSColor(c).usingColorSpace(.sRGB) else { return 0 }
            func ch(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * ch(n.redComponent) + 0.7152 * ch(n.greenComponent) + 0.0722 * ch(n.blueComponent)
        }
        let x = lum(a), y = lum(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

struct QuickStartSheet: View {
    @ObservedObject var m: StudioModel

    var body: some View {
        let p = m.palette
        VStack(alignment: .leading, spacing: 18) {
            Text(L("New Theme")).font(.title2.bold())

            step(1, L("Pick a look")) {
                HStack(spacing: 10) {
                    ForEach(StudioModel.Starter.allCases, id: \.self) { s in
                        Button { m.pickStarter(s) } label: {
                            VStack(spacing: 6) {
                                ThemeSwatch(t: sample(s)).frame(width: 54, height: 34)
                                Text(s.name).font(.caption)
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(m.quickStarter == s ? Color.accentColor.opacity(0.25) : .clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            step(2, L("Pick four colors")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 18) {
                        ColorPicker(L("Background"), selection: Binding(get: { p.bar }, set: { m.applyPalette(bar: $0) }), supportsOpacity: false)
                        ColorPicker(L("Buttons"), selection: Binding(get: { p.button }, set: { m.applyPalette(button: $0) }), supportsOpacity: false)
                        ColorPicker(L("Text"), selection: Binding(get: { p.text }, set: { m.applyPalette(text: $0) }), supportsOpacity: false)
                        ColorPicker(L("Accent"), selection: Binding(get: { p.accent }, set: { m.applyPalette(accent: $0) }), supportsOpacity: false)
                    }
                    SampleBar(t: m.draft)
                    ForEach(m.contrastProblems, id: \.self) { s in
                        Label(s, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    }
                    Text(L("Your Touch Bar shows it while you pick.")).font(.caption).foregroundStyle(.secondary)
                }
            }

            step(3, L("Name it")) {
                TextField(m.quickStarter.name, text: $m.quickName).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    .onChange(of: m.quickName) { _, v in if !v.isEmpty { m.draft.name = v } }
            }

            HStack {
                Button(L("Cancel")) { m.cancelQuickStart() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("More Options")) { m.finishQuickStart(save: false) }
                    .help(L("Keeps editing in Theme Studio: borders, fonts, patterns, icons and sounds."))
                Button(L("Save")) { m.finishQuickStart(save: true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 600)
    }

    private func step<C: View>(_ n: Int, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).frame(width: 24, height: 24).background(Circle().fill(Color.accentColor.opacity(0.2)))
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content()
            }
        }
    }

    private func sample(_ s: StudioModel.Starter) -> Theme {
        var t = Theme(id: "starter-" + s.rawValue, name: s.name, skin: s.skin)
        let c = s.colors
        t.skin?.bar?.fill = Color(hex: c.0).hexString
        t.skin?.button?.fill = Color(hex: c.1).hexString
        t.skin?.button?.text = Color(hex: c.2).hexString
        t.roles["operator"] = LayerPatch(fill: Color(hex: c.3).hexString)
        return t
    }
}

/// A few buttons in the draft's look: normal, switched on and the main action.
private struct SampleBar: View {
    let t: Theme

    var body: some View {
        HStack(spacing: 6) {
            button("Aa", nil); button("Mute", .active); button("Done", .primary)
            Text("2:14").font(t.font(12)).foregroundStyle(t.barText).padding(.horizontal, 6)
        }
        .padding(6)
        .background {
            Group { if let b = t.skin?.bar { SkinBarBackground(style: b, theme: t) } else { Color.black } }
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .environment(\.theme, t)
    }

    private func button(_ s: String, _ role: Role?) -> some View {
        let l = t.layer(role)
        return Text(l.border == "ascii" ? "\(l.opening)\(t.cased(s))\(l.closing)" : t.cased(s))
            .font(t.font(13)).foregroundStyle(l.text)
            .padding(.horizontal, 10).frame(height: Metrics.buttonHeight)
            .background(SkinBackground(role: role, isPressed: false))
    }
}

// MARK: views

struct ThemeStudioView: View {
    @ObservedObject var m: StudioModel

    var body: some View {
        HStack(spacing: 0) {
            StudioThemeList(m: m).frame(width: 200)
            Divider()
            VStack(spacing: 0) {
                StudioPreview(m: m)
                Divider()
                // no tab is lit while a part picked on the canvas is being edited; a tab goes back to all settings
                Picker("", selection: Binding<StudioModel.Part?>(get: { m.selected == nil ? m.part : nil },
                                                                 set: { m.selected = nil; if let p = $0 { m.part = p } })) {
                    ForEach(m.parts, id: \.self) { Text($0.name).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 14).padding(.vertical, 8)
                if m.selected == nil && m.part == .code { StudioCode(m: m) } else { StudioPartForm(m: m) }
                Divider()
                actions
            }
        }
        .sheet(isPresented: Binding(get: { m.quickStart != nil }, set: { if !$0 && m.quickStart != nil { m.cancelQuickStart() } })) {
            QuickStartSheet(m: m)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, ["glasstheme", "json", "zip"].contains(url.pathExtension.lowercased()) else { return }
                    DispatchQueue.main.async { m.install(url) }
                }
            }
            return true
        }
    }

    private var actions: some View {
        HStack {
            Button(L("Delete"), role: .destructive, action: m.delete).disabled(m.draft.isBuiltIn)
            Text(m.message).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button { m.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z").disabled(m.undoStack.isEmpty).help(L("Undo"))
            Button { m.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(m.redoStack.isEmpty).help(L("Redo"))
            Button(L("Revert"), action: m.revert).disabled(!m.isDirty)
            Button(L("Duplicate"), action: m.duplicate)
            Button(L("Share as File…"), action: m.export)
                .help(L("Saves the theme as one zip file you can send anywhere."))
            Button(L("Publish…")) { if let s = try? Submission.theme(m.saved) { PublishWindow.open(s) } }
                .disabled(m.isDirty || m.draft.isBuiltIn || ThemeStore.shared.theme(id: m.draft.id) == nil)
                .help(L("Save the theme first. Built-in themes can’t be published."))
            Button(L("Save"), action: m.save).keyboardShortcut("s").disabled(!m.isDirty && !m.draft.isBuiltIn)
        }
        .padding(12)
    }
}

private struct StudioThemeList: View {
    @ObservedObject var m: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(m.themes) { t in
                        Button { m.select(t) } label: {
                            HStack(spacing: 8) {
                                ThemeSwatch(t: t).frame(width: 30, height: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(t.displayName).lineLimit(1)
                                    Text(t.isSkin ? L("Skin") : L("Glass")).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .contentShape(Rectangle())
                            .background(RoundedRectangle(cornerRadius: 6).fill(m.draft.id == t.id ? Color.accentColor.opacity(0.22) : .clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Button(L("New Theme…"), action: m.openQuickStart).buttonStyle(.borderedProminent)
                Menu(L("Start Blank")) {
                    Button(L("Glass Theme")) { m.newTheme(skin: false) }
                    Button(L("Skin")) { m.newTheme(skin: true) }
                }
                Button(L("Import…"), action: m.importFile)
            }
            .padding(10)
        }
    }
}

struct ThemeSwatch: View {
    let t: Theme

    var body: some View {
        if t.isSkin {
            let l = t.layer(nil), shape = RoundedRectangle(cornerRadius: min(l.radius, 7))
            let dot = t.layer(.operatorKey)
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(t.skin?.bar?.fill.flatMap { Color(hexString: $0) } ?? .black)
                if let f = l.fill { shape.fill(f).frame(width: 22, height: 14) }
                shape.strokeBorder(l.border == "none" ? .clear : l.borderColor, lineWidth: 1).frame(width: 22, height: 14)
                Circle().fill(dot.fill ?? dot.text).frame(width: 5, height: 5).offset(x: 9, y: -6)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Color.black)
                t.shape(14).fill(t.glassTint.opacity(min(1, 0.35 * t.glass))).frame(width: 22, height: 14)
                t.shape(14).strokeBorder(t.glassTint.opacity(min(1, 0.6 * t.edge)), lineWidth: 1).frame(width: 22, height: 14)
                if let a = t.accentColor { Circle().fill(a).frame(width: 5, height: 5).offset(x: 9, y: -6) }
            }
        }
    }
}

/// A piece of a bar drawn with the draft, plus every button state side by side.
private struct StudioPreview: View {
    @ObservedObject var m: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker(L("Screen"), selection: $m.screen) {
                    Section(L("Apps")) { ForEach(StudioScreen.apps) { Text($0.name).tag($0) } }
                    Section(L("System")) { ForEach(StudioScreen.system) { Text($0.name).tag($0) } }
                }
                .fixedSize()
                Picker("", selection: $m.zoom) {
                    Text(L("Fit")).tag(0.0)
                    Text("1×").tag(1.0)
                    Text("2×").tag(2.0)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if let sel = m.selected {
                    Text(String(format: L("Selected: %@"), sel.title)).font(.caption).foregroundStyle(.secondary)
                    Button(L("Clear")) { m.selected = nil }.buttonStyle(.link).font(.caption)
                }
            }
            StudioCanvas(m: m)
            StudioPalette(m: m)
            HStack(spacing: 14) {
                state(L("Normal"), nil, pressed: false)
                state(L("Pressed"), nil, pressed: true)
                state(L("Active"), .active, pressed: false)
                state(L("Primary"), .primary, pressed: false)
                state(L("Disabled"), nil, pressed: false).opacity(0.4)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func bar(_ t: Theme) -> some View {
        if let b = t.skin?.bar { SkinBarBackground(style: b, theme: t) } else { Color.black }
    }

    private func state(_ title: String, _ role: Role?, pressed: Bool) -> some View {
        let t = m.draft
        return VStack(spacing: 4) {
            Group {
                if t.isSkin {
                    let l = t.layer(role, pressed: pressed)
                    Text(l.border == "ascii" ? "\(l.opening)Aa\(l.closing)" : "Aa")
                        .font(t.font(13)).foregroundStyle(l.text)
                        .frame(width: 64, height: Metrics.buttonHeight)
                        .background(SkinBackground(role: role, isPressed: pressed))
                } else {
                    GlassButton(width: 64, highlight: role, action: {}) { Text("Aa") }
                        .scaleEffect(pressed ? 0.94 : 1)
                }
            }
            .frame(height: Metrics.barHeight)
            .padding(4)
            .background { bar(t).clipShape(RoundedRectangle(cornerRadius: 6)) }
            .environment(\.theme, t)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct StudioPartForm: View {
    @ObservedObject var m: StudioModel

    var body: some View {
        Form {
            if m.selected != nil {
                StudioSelectionForm(m: m)
                Section { Button(L("All Settings")) { m.selected = nil } }
            } else {
                switch m.part {
                case .general:
                    info
                    if m.draft.isSkin { assets } else { glassShape }
                case .look:
                    if m.draft.isSkin { palette; bar; buttons } else { glassColors }
                    roles
                case .text:
                    text
                    if m.draft.isSkin { StudioIcons(m: m) }
                case .effects: effects
                case .code: EmptyView()
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var info: some View {
        Section {
            TextField(L("Name"), text: $m.draft.name)
            TextField(L("Author"), text: $m.draft.author)
            LabeledContent(L("Version"), value: "\(m.draft.version)")
            Toggle(L("Draw a skin instead of glass"), isOn: Binding(get: { m.draft.isSkin }, set: { on in
                m.draft.skin = on ? Skin(bar: BarStyle(fill: "#101014"),
                                         button: LayerPatch(fill: "#26262C", text: m.draft.textColor, border: "solid", borderColor: "#3A3A44", radius: 6))
                                  : nil
            }))
            if m.draft.isBuiltIn {
                Text(L("This is a built-in theme; saving makes a copy.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        Section {
            Picker(L("Background"), selection: $m.draft.backdrop) {
                Text(L("Keep current")).tag("")
                ForEach(Backdrop.allCases.filter { $0 != .customImage }, id: \.self) { b in Text(b.name).tag(b.rawValue) }
            }
        }
    }

    @ViewBuilder private var glassColors: some View {
        Section(L("Colors")) {
            ColorPicker(L("Glass color"), selection: hex(\.glassColor), supportsOpacity: false)
            ColorPicker(L("Text color"), selection: hex(\.textColor), supportsOpacity: false)
            OptionalColorRow(title: L("Accent color"), value: optionalHex(\.accent))
            OptionalColorRow(title: L("Slider color"), value: optionalHex(\.sliderColor))
        }
    }

    @ViewBuilder private var glassShape: some View {
        Section {
            Picker(L("Style"), selection: $m.draft.style) {
                Text(L("Classic")).tag(Theme.Style.classic)
                Text(L("Minimal Liquid Glass")).tag(Theme.Style.minimal)
                Text(L("Keycaps")).tag(Theme.Style.keys)
            }
            .pickerStyle(.segmented)
        }
        Section(L("Glass")) {
            NumberRow(title: L("Glass fill"), value: $m.draft.glass, range: 0...2.5)
            NumberRow(title: L("Edge light"), value: $m.draft.edge, range: 0...2.5)
            NumberRow(title: L("Touch glow"), value: $m.draft.glow, range: 0...2.5)
            NumberRow(title: L("Shadow"), value: $m.draft.shadow, range: 0...2)
            NumberRow(title: L("Bounce"), value: $m.draft.bounce, range: 0...2)
            NumberRow(title: L("Corner radius"), value: $m.draft.cornerRadius, range: 0...13, format: "%.0f")
        }
    }

    @ViewBuilder private var bar: some View {
        let b = m.skin(\.bar, empty: BarStyle())
        Section(L("Bar")) {
            OptionalColorRow(title: L("Color"), value: b.fill)
            OptionalColorRow(title: L("Gradient to"), value: b.fill2)
            if b.wrappedValue.fill2 != nil {
                OptionalColorRow(title: L("Third color"), value: b.fill3)
                Picker(L("Gradient"), selection: b.gradient) {
                    Text(L("Linear")).tag(String?.none)
                    Text(L("Radial")).tag(String?.some("radial"))
                }
                if b.wrappedValue.gradient != "radial" {
                    NumberRow(title: L("Angle"), value: number(b.angle, 0), range: 0...360, format: "%.0f°")
                }
            }
        }
        Section(L("Bar image")) {
            HStack {
                Picker(L("Image"), selection: b.image) {
                    Text(L("None")).tag(String?.none)
                    ForEach(m.assets(["png", "jpg", "jpeg", "gif", "tiff", "heic", "pdf"]), id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Button(L("Add…")) { m.addAssets() }
            }
            if b.wrappedValue.image != nil {
                Picker(L("Placement"), selection: b.imageMode) {
                    Text(L("Fill")).tag(String?.none)
                    Text(L("Stretch")).tag(String?.some("stretch"))
                    Text(L("Tile")).tag(String?.some("tile"))
                }
                NumberRow(title: L("Opacity"), value: number(b.imageOpacity, 1), range: 0...1)
            }
        }
        Section(L("Pattern")) {
            Picker(L("Pattern"), selection: b.pattern) {
                Text(L("None")).tag(String?.none)
                Text(L("Stars")).tag(String?.some("stars"))
                Text(L("Grid")).tag(String?.some("grid"))
                Text(L("Dots")).tag(String?.some("dots"))
                Text(L("Stripes")).tag(String?.some("stripes"))
            }
            if b.wrappedValue.pattern != nil {
                OptionalColorRow(title: L("Pattern color"), value: b.patternColor)
                NumberRow(title: L("Opacity"), value: number(b.patternOpacity, 1), range: 0...1)
                NumberRow(title: L("Spacing"), value: number(b.patternSize, 8), range: 3...40, format: "%.0f")
            }
            Picker(L("Overlay"), selection: b.overlay) {
                Text(L("None")).tag(String?.none)
                Text(L("Scanlines")).tag(String?.some("scanlines"))
                Text(L("Vignette")).tag(String?.some("vignette"))
            }
            if b.wrappedValue.overlay != nil { NumberRow(title: L("Strength"), value: number(b.overlayOpacity, 0.4), range: 0...1) }
        }
    }

    /// four colors that fill in the rest; the sections below fine-tune
    @ViewBuilder private var palette: some View {
        let p = m.palette
        Section {
            ColorPicker(L("Background"), selection: Binding(get: { p.bar }, set: { m.applyPalette(bar: $0) }), supportsOpacity: false)
            ColorPicker(L("Buttons"), selection: Binding(get: { p.button }, set: { m.applyPalette(button: $0) }), supportsOpacity: false)
            ColorPicker(L("Text"), selection: Binding(get: { p.text }, set: { m.applyPalette(text: $0) }), supportsOpacity: false)
            ColorPicker(L("Accent"), selection: Binding(get: { p.accent }, set: { m.applyPalette(accent: $0) }), supportsOpacity: false)
        } header: {
            Text(L("Quick Colors"))
        } footer: {
            Text(L("Pick four colors; pressed, active and accent buttons follow. Fine-tune below.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var buttons: some View {
        Section(L("Button")) { LayerEditor(p: m.skin(\.button, empty: LayerPatch())) }
        Section(L("Pressed")) { LayerEditor(p: m.skin(\.pressed, empty: LayerPatch())) }
        Section(L("Button group")) { LayerEditor(p: m.skin(\.group, empty: LayerPatch())) }
    }

    @ViewBuilder private var roles: some View {
        Section(L("Roles")) {
            Picker(L("Role"), selection: $m.role) {
                ForEach(Role.allKeys, id: \.self) { Text(Role.title($0)).tag($0) }
            }
            Text(Role.help(m.role)).font(.caption).foregroundStyle(.secondary)
        }
        Section {
            if m.draft.isSkin {
                LayerEditor(p: m.roleLayer(m.role))
            } else {
                OptionalColorRow(title: L("Color"), value: Binding(get: { m.draft.roles[m.role]?.fill }, set: { v in
                    var p = m.draft.roles[m.role] ?? LayerPatch()
                    p.fill = v
                    m.draft.roles[m.role] = p == LayerPatch() ? nil : p
                }))
            }
        }
    }

    @ViewBuilder private var text: some View {
        if m.draft.isSkin {
            let t = m.skin(\.text, empty: TextStyle())
            Section(L("Text")) {
                Picker(L("Font"), selection: t.font) {
                    Text(L("Standard")).tag(String?.none)
                    Text(L("System")).tag(String?.some("system"))
                    Text(L("Monospaced")).tag(String?.some("mono"))
                    Text(L("Rounded")).tag(String?.some("rounded"))
                    Text(L("Serif")).tag(String?.some("serif"))
                    ForEach(m.assets(["ttf", "otf"]), id: \.self) { Text($0).tag(String?.some($0)) }
                }
                OptionalNumberRow(title: L("Size"), value: t.scale, range: 0.5...2, initial: 1)
                Picker(L("Font weight"), selection: t.weight) {
                    Text(L("Theme default")).tag(String?.none)
                    ForEach(["regular", "medium", "semibold", "bold", "heavy"], id: \.self) { Text(L($0.capitalized)).tag(String?.some($0)) }
                }
                Picker(L("Letters"), selection: t.letterCase) {
                    Text(L("As written")).tag(String?.none)
                    Text(L("UPPERCASE")).tag(String?.some("upper"))
                    Text(L("lowercase")).tag(String?.some("lower"))
                }
                OptionalNumberRow(title: L("Letter spacing"), value: t.tracking, range: -2...6, initial: 1)
            }
        } else {
            Section(L("Text")) {
                Picker(L("Font"), selection: $m.draft.fontDesign) {
                    Text(L("Standard")).tag(Theme.FontDesign.standard)
                    Text(L("Rounded")).tag(Theme.FontDesign.rounded)
                    Text(L("Monospaced")).tag(Theme.FontDesign.monospaced)
                    Text(L("Serif")).tag(Theme.FontDesign.serif)
                }
                Picker(L("Font weight"), selection: $m.draft.fontWeight) {
                    Text(L("Regular")).tag(Theme.FontWeight.regular)
                    Text(L("Medium")).tag(Theme.FontWeight.medium)
                    Text(L("Semibold")).tag(Theme.FontWeight.semibold)
                    Text(L("Bold")).tag(Theme.FontWeight.bold)
                }
            }
        }
    }

    @ViewBuilder private var effects: some View {
        Section(L("Press effect")) {
            Picker(L("Press effect"), selection: m.skin(\.press, empty: "")) {
                Text(L("Theme default")).tag("")
                Text(L("Liquid")).tag("liquid")
                Text(L("Pop")).tag("pop")
                Text(L("Shake")).tag("shake")
                Text(L("Wobble")).tag("wobble")
                Text(L("None")).tag("none")
            }
        }
        Section(L("Sounds")) {
            let sounds = m.skin(\.sounds, empty: [:])
            Picker(L("Tap"), selection: Binding(get: { sounds.wrappedValue["tap"] ?? "" }, set: { v in
                var s = sounds.wrappedValue
                s["tap"] = v.isEmpty ? nil : v
                sounds.wrappedValue = s
            })) {
                Text(L("None")).tag("")
                Text(L("Click")).tag("click")
                Text(L("Blip")).tag("blip")
                Text(L("Tick")).tag("tick")
                ForEach(m.assets(["wav", "aif", "aiff", "mp3", "m4a", "caf"]), id: \.self) { Text($0).tag($0) }
            }
            Text(L("Sounds play only when Play Theme Sounds is on.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var assets: some View {
        Section(L("Files")) {
            if m.assets.isEmpty {
                Text(L("No files yet. Add a font, images for the icon map or a tap sound.")).foregroundStyle(.secondary)
            }
            ForEach(m.assets, id: \.self) { a in
                HStack {
                    Image(systemName: icon(a)).frame(width: 20)
                    Text(a)
                    Spacer()
                    Button(L("Remove")) { m.removeAsset(a) }.buttonStyle(.borderless)
                }
            }
            Button(L("Add Files…"), action: m.addAssets)
        }
    }

    private func icon(_ file: String) -> String {
        switch (file as NSString).pathExtension.lowercased() {
        case "ttf", "otf": "textformat"
        case "png", "jpg", "jpeg", "gif", "pdf", "tiff": "photo"
        default: "speaker.wave.2"
        }
    }

    private func number(_ b: Binding<Double?>, _ initial: Double) -> Binding<Double> {
        Binding(get: { b.wrappedValue ?? initial }, set: { b.wrappedValue = ($0 * 100).rounded() / 100 })
    }

    private func hex(_ k: WritableKeyPath<Theme, String>) -> Binding<Color> {
        Binding(get: { Color(hexString: m.draft[keyPath: k]) ?? .white }, set: { m.draft[keyPath: k] = $0.hexString })
    }

    private func optionalHex(_ k: WritableKeyPath<Theme, String>) -> Binding<String?> {
        Binding(get: { m.draft[keyPath: k].isEmpty ? nil : m.draft[keyPath: k] }, set: { m.draft[keyPath: k] = $0 ?? "" })
    }
}

/// Apple symbol → text or an image from the package.
private struct StudioIcons: View {
    @ObservedObject var m: StudioModel
    @StateObject private var field = NewIconField()

    var body: some View {
        let icons = m.skin(\.icons, empty: [:])
        Section {
            ForEach(icons.wrappedValue.keys.sorted(), id: \.self) { k in
                HStack {
                    Image(systemName: k).frame(width: 24)
                    Text(k).foregroundStyle(.secondary).frame(width: 170, alignment: .leading).lineLimit(1)
                    TextField("", text: Binding(get: { icons.wrappedValue[k] ?? "" }, set: { v in icons.wrappedValue[k] = v }))
                    Menu(L("Image")) {
                        ForEach(m.assets(["png", "jpg", "jpeg", "gif", "pdf", "tiff"]), id: \.self) { a in
                            Button(a) { icons.wrappedValue[k] = "image:" + a }
                        }
                        if m.assets(["png", "jpg", "jpeg", "gif", "pdf", "tiff"]).isEmpty { Text(L("Add images under Assets")) }
                    }
                    .fixedSize()
                    Button { icons.wrappedValue[k] = nil } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
        }
        Section(L("Add")) {
            HStack {
                TextField(L("Symbol"), text: $field.symbol, prompt: Text("chevron.left"))
                Image(systemName: field.symbol.isEmpty ? "questionmark.square.dashed" : field.symbol).frame(width: 24)
                TextField(L("Shows"), text: $field.value, prompt: Text("<"))
                Button(L("Add")) {
                    icons.wrappedValue[field.symbol] = field.value
                    field.symbol = ""
                    field.value = ""
                }
                .disabled(field.symbol.isEmpty || field.value.isEmpty)
            }
            Menu(L("Common symbols")) {
                ForEach(CommonSymbols.list, id: \.self) { s in Button { field.symbol = s } label: { Label(s, systemImage: s) } }
            }
        }
    }

}

enum CommonSymbols {
    static let list = ["chevron.left", "chevron.right", "magnifyingglass", "plus", "xmark", "sun.max.fill", "speaker.wave.2.fill",
                         "speaker.slash.fill", "playpause.fill", "play.fill", "pause.fill", "forward.fill", "backward.fill",
                         "safari", "square.and.arrow.up", "star", "trash", "arrow.clockwise", "circle", "mic.fill"]
}

private final class NewIconField: ObservableObject {
    @Published var symbol = ""
    @Published var value = ""
}

/// Every field of a layer; a field left off is taken from the layer below (the button, or the theme).
struct LayerEditor: View {
    @Binding var p: LayerPatch

    var body: some View {
        Group {
            OptionalColorRow(title: L("Fill"), value: $p.fill)
            OptionalColorRow(title: L("Gradient to"), value: $p.fill2)
            OptionalColorRow(title: L("Text"), value: $p.text)
            Picker(L("Border"), selection: $p.border) {
                Text(L("Inherit")).tag(String?.none)
                Text(L("None")).tag(String?.some("none"))
                Text(L("Solid")).tag(String?.some("solid"))
                Text(L("Dashed")).tag(String?.some("dashed"))
                Text(L("Pixel")).tag(String?.some("pixel"))
                Text(L("ASCII brackets")).tag(String?.some("ascii"))
                Text(L("Hand-drawn")).tag(String?.some("sketch"))
            }
            if p.border == "ascii" {
                TextField(L("Brackets"), text: Binding(get: { p.chars ?? "" }, set: { p.chars = $0.isEmpty ? nil : $0 }), prompt: Text("[ ]"))
            }
            if p.border == "pixel" { TriStateRow(title: L("Bevel"), value: $p.bevel) }
            OptionalColorRow(title: L("Border color"), value: $p.borderColor)
            OptionalNumberRow(title: L("Border width"), value: $p.borderWidth, range: 0.5...4, initial: 1)
            OptionalNumberRow(title: L("Corner radius"), value: $p.radius, range: 0...20, initial: 6)
            OptionalNumberRow(title: L("Glow"), value: $p.glow, range: 0...10, initial: 3)
            if p.glow != nil { OptionalColorRow(title: L("Glow color"), value: $p.glowColor) }
            OptionalNumberRow(title: L("Shadow"), value: $p.shadow, range: 0...3, initial: 1)
            TriStateRow(title: L("Swap fill and text"), value: $p.invert)
        }
    }
}

struct OptionalColorRow: View {
    let title: String
    @Binding var value: String?

    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? (value ?? "#FFFFFF") : nil }))
            Spacer()
            if let v = value {
                ColorPicker("", selection: Binding(get: { Color(hexString: v) ?? .clear }, set: { value = $0.hexString }), supportsOpacity: false)
                    .labelsHidden()
            }
        }
    }
}

struct NumberRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format = "%.2f"

    var body: some View {
        HStack {
            Text(title).frame(width: 120, alignment: .leading)
            Slider(value: $value, in: range)
            Text(String(format: format, value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
    }
}

struct OptionalNumberRow: View {
    let title: String
    @Binding var value: Double?
    let range: ClosedRange<Double>
    let initial: Double

    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? initial : nil })).frame(width: 150, alignment: .leading)
            if let v = value {
                Slider(value: Binding(get: { v }, set: { value = ($0 * 100).rounded() / 100 }), in: range)
                Text(String(format: "%.1f", v)).monospacedDigit().foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
            } else {
                Spacer()
                Text(L("Inherit")).foregroundStyle(.secondary)
            }
        }
    }
}

struct TriStateRow: View {
    let title: String
    @Binding var value: Bool?

    var body: some View {
        Picker(title, selection: $value) {
            Text(L("Inherit")).tag(Bool?.none)
            Text(L("On")).tag(Bool?.some(true))
            Text(L("Off")).tag(Bool?.some(false))
        }
    }
}

extension Role {
    static let allKeys = ["active", "primary", "accent", "operator", "suggestions", "danger", "warning", "success"]

    static func title(_ k: String) -> String {
        switch k {
        case "active": L("Active")
        case "primary": L("Primary")
        case "accent": L("Accent")
        case "operator": L("Operator")
        case "suggestions": L("Suggestions")
        case "danger": L("Danger")
        case "warning": L("Warning")
        default: L("Success")
        }
    }

    static func help(_ k: String) -> String {
        switch k {
        case "active": L("A switched-on button, the current space, the app in front in the Dock.")
        case "primary": L("Done, Send and other main actions.")
        case "accent": L("Highlights such as running dots in the Dock.")
        case "operator": L("Calculator’s ÷ × − + = keys.")
        case "suggestions": L("Typing suggestions.")
        case "danger": L("Badges and destructive actions. Falls back to Operator.")
        case "warning": L("Low battery and other warnings in widgets. Falls back to Operator.")
        default: L("Finished timers and other good news in widgets. Falls back to Active.")
        }
    }
}


// MARK: code

/// theme.json, live: what parses goes straight to the bar and the canvas, what doesn't is explained below.
private struct StudioCode: View {
    @ObservedObject var m: StudioModel
    @StateObject private var c = CodeState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CodeEditor(text: $c.text)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
            HStack(spacing: 6) {
                Image(systemName: c.isValid && c.problem.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(c.isValid ? (c.problem.isEmpty ? Color.green : .orange) : .red)
                Text(c.isValid && c.problem.isEmpty ? L("The bar shows what you write.") : c.problem)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                Spacer()
                Button(L("Theme Guide")) { NSWorkspace.shared.open(URL(string: "https://github.com/Moryel/glass-bar/blob/main/docs/THEMES.md")!) }
            }
        }
        .padding(12)
        .onAppear { c.text = m.code }
        .onChange(of: c.text) { _, s in
            let r = m.decoded(s)
            c.isValid = r.theme != nil
            c.problem = r.problem
            if let t = r.theme, t != m.draft { m.draft = t }
        }
        // undo, a color chip or another theme changed the draft: show it
        .onChange(of: m.draft) { _, t in
            if m.decoded(c.text).theme != t { c.text = m.code }
        }
    }
}

private final class CodeState: ObservableObject {
    @Published var text = ""
    @Published var problem = ""
    @Published var isValid = true
}

/// A plain text view for JSON: fixed-width, no smart quotes or dashes.
private struct CodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let v = scroll.documentView as? NSTextView else { return scroll }
        v.delegate = context.coordinator
        v.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isContinuousSpellCheckingEnabled = false
        v.isGrammarCheckingEnabled = false
        v.allowsUndo = true
        v.textContainerInset = NSSize(width: 6, height: 8)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let v = scroll.documentView as? NSTextView, v.string != text else { return }
        let at = v.selectedRange()
        v.string = text
        v.setSelectedRange(NSRange(location: min(at.location, (text as NSString).length), length: 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let parent: CodeEditor
        init(_ p: CodeEditor) { parent = p }
        func textDidChange(_ n: Notification) {
            if let v = n.object as? NSTextView { parent.text = v.string }
        }
    }
}

extension Color {
    func mixed(_ other: Color, _ fraction: CGFloat) -> Color {
        guard let a = NSColor(self).usingColorSpace(.sRGB), let b = NSColor(other).usingColorSpace(.sRGB) else { return self }
        return Color(a.blended(withFraction: fraction, of: b) ?? a)
    }

    var isLight: Bool {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return false }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.6
    }
}

/// A theme as one file to send to someone, and opening one that came that way.
enum ThemeFile {
    /// Asks where to save the zip and shows it in Finder. Returns the message to show, nil when cancelled.
    static func save(_ t: Theme) -> String? {
        let p = NSSavePanel()
        p.allowedContentTypes = [.zip]
        p.nameFieldStringValue = t.displayName + ".glasstheme.zip"
        p.message = L("Send this file as it is. Opening it on a Mac with GlassBar installs the theme.")
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let url = p.url else { return nil }
        do {
            let zip = try ThemeStore.shared.zip(t)
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: zip, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return L("Saved")
        } catch {
            return error.localizedDescription
        }
    }

    static func pick() -> URL? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.glassTheme, .json, .zip]
        p.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        return p.runModal() == .OK ? p.url : nil
    }

    static func install(_ url: URL) throws -> Theme {
        url.pathExtension.lowercased() == "zip" ? try ThemeStore.shared.installZip(url) : try ThemeStore.shared.install(url)
    }
}
