import AppKit
import SwiftUI

// Typing suggestions (QuickType) and the emoji strip.

/// Text before the cursor in the focused text field (read through Accessibility).
struct TextContext: Equatable {
    var text: String
    var cursor: Int

    /// Called on the work queue. nil if no text field is focused.
    static func read() -> TextContext? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let o = focused as! AXUIElement
        var range: CFTypeRef?
        AXUIElementCopyAttributeValue(o, kAXSelectedTextRangeAttribute as CFString, &range)
        guard let range, CFGetTypeID(range) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(range as! AXValue, .cfRange, &r), r.length == 0, r.location >= 0 else { return nil }
        // only the text before the cursor: copying a long document's whole value was slow. Some web views don't
        // answer this, they fall back to the full value below.
        let start = max(0, r.location - 300)
        var want = CFRange(location: start, length: r.location - start)
        var part: CFTypeRef?
        if let p = AXValueCreate(.cfRange, &want),
           AXUIElementCopyParameterizedAttributeValue(o, kAXStringForRangeParameterizedAttribute as CFString, p, &part) == .success,
           let part = part as? String, (part as NSString).length == want.length {
            return TextContext(text: part, cursor: want.length)
        }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(o, kAXValueAttribute as CFString, &value)
        guard let text = value as? String else { return nil }
        let ns = text as NSString
        guard r.location >= 0, r.location <= ns.length else { return nil }
        // the last few hundred characters before the cursor are enough for prediction
        let press = max(0, r.location - 300)
        return TextContext(text: ns.substring(with: NSRange(location: press, length: r.location - press)), cursor: r.location - press)
    }
}

/// Three boxes like the original: with a partial word, the first is the typed text itself (in quotes), the others
/// completions; without one, all three predict the next word. If misspelled, the first completion is blue (correction).
struct Suggestions: Equatable {
    var isActive = false
    var partialWord = ""
    var charactersToDelete = 0
    var words: [String] = []
    var isCorrection = false

    /// The candidate system macOS uses for the Touch Bar (NSSpellChecker); called on the main thread.
    static func request(_ b: TextContext, _ completion: @escaping (Suggestions) -> Void) {
        let checker = NSSpellChecker.shared
        let ns = b.text as NSString
        checker.requestCandidates(forSelectedRange: NSRange(location: b.cursor, length: 0), in: b.text,
                                  types: NSTextCheckingAllSystemTypes, options: nil, inSpellDocumentWithTag: 0) { _, result in
            let range = result.first?.range ?? NSRange(location: b.cursor, length: 0)
            let partialWord = range.length > 0 && NSMaxRange(range) <= ns.length ? ns.substring(with: range) : ""
            var seen = Set<String>([partialWord.lowercased()])
            var words: [String] = []
            for r in result {
                guard let k = r.replacementString?.trimmingCharacters(in: .whitespaces), !k.isEmpty,
                      seen.insert(k.lowercased()).inserted else { continue }
                words.append(k)
            }
            let isMisspelled = partialWord.count > 2 && checker.checkSpelling(of: partialWord, startingAt: 0).location != NSNotFound
            let o = Suggestions(isActive: true, partialWord: partialWord, charactersToDelete: partialWord.count,
                             words: Array(words.prefix(partialWord.isEmpty ? 3 : 2)),
                             isCorrection: isMisspelled && !words.isEmpty)
            DispatchQueue.main.async { completion(o) }
        }
    }

    /// Deletes the partial word and types the chosen word plus a space.
    func select(_ word: String) {
        for _ in 0..<charactersToDelete { SystemControl.pressKey(51) }
        SystemControl.typeText(word + " ")
    }
}

enum Emoji {
    /// Categories and order of the original emoji picker: Frequently Used, Smileys & People, Animals & Nature,
    /// Food & Drink, Activity, Travel & Places, Objects, Symbols, Flags.
    static let categories: [(symbol: String, emojis: [String])] = [
        ("clock", []),
        ("face.smiling", Array("😀😃😄😁😆🥹😅😂🤣🥲☺️😊😇🙂🙃😉😌😍🥰😘😗😋😛😜🤪🤨🧐🤓😎🥸🤩🥳😏😒😞😔😟😕🙁😣😖😫😩🥺😢😭😤😠😡🤯😳🥵🥶😱😨😰😥😓🤗🤔🫣🤭🫢🤫😶😐😑😬🙄😯😦😧😮😲🥱😴🤤😪😵🤐🥴🤢🤮🤧😷🤒🤕👋🤚🖐️✋🖖👌🤌🤏✌️🤞🫰🤟🤘🤙👈👉👆👇☝️👍👎✊👊🤛🤜👏🙌🫶👐🤲🤝🙏💅💪👶🧒👦👧🧑👱👨🧔👩🧓👴👵👮🕵️💂👷🤴👸👳🧕🤵👰🤰🤱👼🎅🤶🦸🦹🧙🧚🧛🧜🧝🧞🧟💆💇🚶🧍🧎🏃💃🕺👯🧖🧗👫👭👬💏💑👪").map(String.init)),
        ("pawprint", Array("🐶🐱🐭🐹🐰🦊🐻🐼🐻‍❄️🐨🐯🦁🐮🐷🐸🐵🙈🙉🙊🐔🐧🐦🐤🦆🦅🦉🦇🐺🐗🐴🦄🐝🪱🐛🦋🐌🐞🐜🪰🐢🐍🦎🦖🦕🐙🦑🦐🦞🦀🐡🐠🐟🐬🐳🐋🦈🐊🐅🐆🦓🦍🦧🐘🦛🦏🐪🐫🦒🦘🐃🐂🐄🐎🐖🐏🐑🦙🐐🦌🐕🐩🐈🐓🦃🦚🦜🦢🦩🕊️🐇🦝🦨🦡🦫🦦🦥🐁🐀🐿️🦔🌵🎄🌲🌳🌴🪵🌱🌿☘️🍀🎍🪴🎋🍃🍂🍁🍄🐚🪨🌾💐🌷🌹🥀🌺🌸🌼🌻🌞🌝🌛🌜🌚🌕🌖🌗🌘🌑🌒🌓🌔🌙🌎🌍🌏🪐💫⭐️🌟✨⚡️☄️💥🔥🌪️🌈☀️🌤️⛅️🌥️☁️🌦️🌧️⛈️🌩️🌨️❄️☃️⛄️🌬️💨💧💦🌊").map(String.init)),
        ("fork.knife", Array("🍏🍎🍐🍊🍋🍌🍉🍇🍓🫐🍈🍒🍑🥭🍍🥥🥝🍅🍆🥑🥦🥬🥒🌶️🫑🌽🥕🧄🧅🥔🍠🥐🥯🍞🥖🥨🧀🥚🍳🧈🥞🧇🥓🥩🍗🍖🌭🍔🍟🍕🫓🥪🥙🧆🌮🌯🥗🥘🫕🥫🍝🍜🍲🍛🍣🍱🥟🍤🍙🍚🍘🍥🥠🥮🍢🍡🍧🍨🍦🥧🧁🍰🎂🍮🍭🍬🍫🍿🍩🍪🌰🥜🍯🥛🍼☕️🫖🍵🧃🥤🧋🍶🍺🍻🥂🍷🥃🍸🍹🧉🍾🧊🥄🍴🍽️🥣🥡🥢🧂").map(String.init)),
        ("figure.run", Array("⚽️🏀🏈⚾️🥎🎾🏐🏉🥏🎱🪀🏓🏸🏒🏑🥍🏏🪃🥅⛳️🪁🏹🎣🤿🥊🥋🎽🛹🛼🛷⛸️🥌🎿⛷️🏂🪂🏋️🤼🤸⛹️🤺🤾🏌️🏇🧘🏄🏊🤽🚣🧗🚵🚴🏆🥇🥈🥉🏅🎖️🏵️🎗️🎫🎟️🎪🤹🎭🩰🎨🎬🎤🎧🎼🎹🥁🪘🎷🎺🪗🎸🪕🎻🎲♟️🎯🎳🎮🎰🧩").map(String.init)),
        ("car", Array("🚗🚕🚙🚌🚎🏎️🚓🚑🚒🚐🛻🚚🚛🚜🦯🦽🦼🛴🚲🛵🏍️🛺🚨🚔🚍🚘🚖🚡🚠🚟🚃🚋🚞🚝🚄🚅🚈🚂🚆🚇🚊🚉✈️🛫🛬🛩️💺🛰️🚀🛸🚁🛶⛵️🚤🛥️🛳️⛴️🚢⚓️🪝⛽️🚧🚦🚥🚏🗺️🗿🗽🗼🏰🏯🏟️🎡🎢🎠⛲️⛱️🏖️🏝️🏜️🌋⛰️🏔️🗻🏕️⛺️🛖🏠🏡🏘️🏚️🏗️🏭🏢🏬🏣🏤🏥🏦🏨🏪🏫🏩💒🏛️⛪️🕌🕍🛕🕋⛩️🛤️🛣️🗾🎑🏞️🌅🌄🌠🎇🎆🌇🌆🏙️🌃🌌🌉🌁").map(String.init)),
        ("lightbulb", Array("⌚️📱📲💻⌨️🖥️🖨️🖱️🖲️🕹️🗜️💽💾💿📀📼📷📸📹🎥📽️🎞️📞☎️📟📠📺📻🎙️🎚️🎛️🧭⏱️⏲️⏰🕰️⌛️⏳📡🔋🔌💡🔦🕯️🪔🧯🛢️💸💵💴💶💷🪙💰💳💎⚖️🪜🧰🪛🔧🔨⚒️🛠️⛏️🪚🔩⚙️🪤🧱⛓️🧲🔫💣🧨🪓🔪🗡️⚔️🛡️🚬⚰️🪦⚱️🏺🔮📿🧿💈⚗️🔭🔬🕳️🩹🩺💊💉🩸🧬🦠🧫🧪🌡️🧹🪠🧺🧻🚽🚰🚿🛁🛀🧼🪥🪒🧽🪣🧴🛎️🔑🗝️🚪🪑🛋️🛏️🛌🧸🪆🖼️🪞🪟🛍️🛒🎁🎈🎏🎀🪄🪅🎊🎉🎎🏮🎐🧧✉️📩📨📧💌📥📤📦🏷️🪧📪📫📬📭📮📯📜📃📄📑🧾📊📈📉🗒️🗓️📆📅🗑️📇🗃️🗳️🗄️📋📁📂🗂️🗞️📰📓📔📒📕📗📘📙📚📖🔖🧷🔗📎🖇️📐📏🧮📌📍✂️🖊️🖋️✒️🖌️🖍️📝✏️🔍🔎🔏🔐🔒🔓").map(String.init)),
        ("heart", Array("❤️🧡💛💚💙💜🖤🤍🤎💔❣️💕💞💓💗💖💘💝💟☮️✝️☪️🕉️☸️✡️🔯🕎☯️☦️🛐⛎♈️♉️♊️♋️♌️♍️♎️♏️♐️♑️♒️♓️🆔⚛️🉑☢️☣️📴📳🈶🈚️🈸🈺🈷️✴️🆚💮🉐㊙️㊗️🈴🈵🈹🈲🅰️🅱️🆎🆑🅾️🆘❌⭕️🛑⛔️📛🚫💯💢♨️🚷🚯🚳🚱🔞📵🚭❗️❕❓❔‼️⁉️🔅🔆〽️⚠️🚸🔱⚜️🔰♻️✅🈯️💹❇️✳️❎🌐💠Ⓜ️🌀💤🏧🚾♿️🅿️🛗🈳🈂️🛂🛃🛄🛅🚹🚺🚼⚧️🚻🚮🎦📶🈁🔣ℹ️🔤🔡🔠🆖🆗🆙🆒🆕🆓0️⃣1️⃣2️⃣3️⃣4️⃣5️⃣6️⃣7️⃣8️⃣9️⃣🔟🔢#️⃣*️⃣⏏️▶️⏸️⏯️⏹️⏺️⏭️⏮️⏩⏪⏫⏬◀️🔼🔽➡️⬅️⬆️⬇️↗️↘️↙️↖️↕️↔️↪️↩️⤴️⤵️🔀🔁🔂🔄🔃🎵🎶➕➖➗✖️🟰♾️💲💱™️©️®️〰️➰➿🔚🔙🔛🔝🔜✔️☑️🔘🔴🟠🟡🟢🔵🟣⚫️⚪️🟤🔺🔻🔸🔹🔶🔷🔳🔲▪️▫️◾️◽️◼️◻️🟥🟧🟨🟩🟦🟪⬛️⬜️🟫🔈🔇🔉🔊🔔🔕📣📢💬💭🗯️♠️♣️♥️♦️🃏🎴🀄️🕐🕑🕒🕓🕔🕕🕖🕗🕘🕙🕚🕛").map(String.init)),
        ("flag", Array("🏳️🏴🏁🚩🏳️‍🌈🏳️‍⚧️🇹🇷🇦🇿🇨🇾🇩🇪🇬🇧🇺🇸🇫🇷🇮🇹🇪🇸🇵🇹🇳🇱🇧🇪🇱🇺🇨🇭🇦🇹🇩🇰🇸🇪🇳🇴🇫🇮🇮🇸🇮🇪🇵🇱🇨🇿🇸🇰🇭🇺🇷🇴🇧🇬🇬🇷🇷🇸🇭🇷🇧🇦🇸🇮🇦🇱🇲🇰🇲🇪🇽🇰🇲🇩🇺🇦🇧🇾🇷🇺🇬🇪🇦🇲🇪🇪🇱🇻🇱🇹🇰🇿🇺🇿🇹🇲🇰🇬🇹🇯🇦🇫🇵🇰🇮🇳🇧🇩🇨🇳🇯🇵🇰🇷🇰🇵🇲🇳🇹🇼🇭🇰🇻🇳🇹🇭🇲🇾🇸🇬🇮🇩🇵🇭🇦🇺🇳🇿🇸🇦🇦🇪🇶🇦🇰🇼🇧🇭🇴🇲🇾🇪🇮🇶🇮🇷🇸🇾🇯🇴🇱🇧🇮🇱🇵🇸🇪🇬🇱🇾🇹🇳🇩🇿🇲🇦🇸🇩🇪🇹🇰🇪🇳🇬🇬🇭🇸🇳🇿🇦🇨🇦🇲🇽🇨🇺🇧🇷🇦🇷🇨🇱🇨🇴🇵🇪🇻🇪🇺🇾🇧🇴🇪🇨🇺🇳🇪🇺").map(String.init)),
    ]

    static var recents: [String] {
        get { Defaults.stringArray("frequentEmoji") ?? Array("😂❤️👍🙏😊😍🎉🔥✨😭").map(String.init) }
        set { Defaults.set("frequentEmoji", Array(newValue.prefix(24))) }
    }

    static func insert(_ e: String) {
        SystemControl.typeText(e)
        recents = [e] + recents.filter { $0 != e }
    }
}

/// A strip scrolled with the finger that glides with momentum on release and bounces at the edges (NSScrubber in the original).
final class ScrollState: ObservableObject {
    @Published var offset: CGFloat = 0
    /// when a strip last started scrolling; a press that began before it doesn't open anything
    static var scrolledAt = Date.distantPast
    var startOffset: CGFloat = 0
    var isDragging = false
    var contentWidth: CGFloat = 0
    var width: CGFloat = 0
    var selectedFrame: CGRect?
    private var goBack: DispatchWorkItem?

    /// After the user scrolled: back to the selected item once `delay` seconds pass without touching the strip.
    func returnLater(_ delay: TimeInterval) {
        goBack?.cancel()
        guard delay > 0, selectedFrame != nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.clampOffset(animated: true, reveal: true) }
        goBack = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    func cancelReturn() { goBack?.cancel(); goBack = nil }

    /// No empty space when the content shrinks. The selected item is scrolled into view only when it changes
    /// (another app comes to the front): a redraw (a badge, the clock) mustn't undo the user's own scrolling.
    func clampOffset(animated: Bool = false, reveal: Bool = false) {
        guard !isDragging, width > 0 else { return }
        let minOffset = min(0, width - contentWidth)
        var x = min(0, max(minOffset, offset))
        if reveal, let r = selectedFrame {
            if r.maxX + x > width { x = width - r.maxX - 8 }
            if r.minX + x < 0 { x = -r.minX + 8 }
            x = min(0, max(minOffset, x))
        }
        guard x != offset else { return }
        if animated { withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { offset = x } } else { offset = x }
    }
}

/// Frame of the selected item within the strip's content (reported with `.selectedInStrip()`).
struct SelectedFrameKey: PreferenceKey {
    static var defaultValue: CGRect?
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = value ?? nextValue() }
}

extension View {
    func selectedInStrip(_ isSelected: Bool) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: SelectedFrameKey.self, value: isSelected ? g.frame(in: .named("stripContent")) : nil)
        })
    }
}

struct ScrollingStrip<Content: View>: View {
    /// true while an item is being dragged to a new place
    var isLocked: () -> Bool = { false }
    /// content running past an edge fades out there
    var fadesEdges = false
    /// seconds after a scroll before the selected item comes back into view; 0 never
    var returnDelay: () -> TimeInterval = { 0 }
    @ViewBuilder var content: () -> Content
    @StateObject private var k = ScrollState()

    init(isLocked: @escaping () -> Bool = { false }, fadesEdges: Bool = false, returnDelay: @escaping () -> TimeInterval = { 0 },
         @ViewBuilder content: @escaping () -> Content) {
        self.isLocked = isLocked
        self.fadesEdges = fadesEdges
        self.returnDelay = returnDelay
        self.content = content
    }

    var body: some View {
        GeometryReader { g in
            let minOffset = min(0, g.size.width - k.contentWidth)
            HStack(spacing: Metrics.spacing) { content() }
                .fixedSize()
                .coordinateSpace(.named("stripContent"))
                .background(GeometryReader { ig in
                    Color.clear
                        .onAppear { k.contentWidth = ig.size.width; k.width = g.size.width; k.clampOffset(reveal: true) }
                        .onChange(of: ig.size.width) { _, w in k.contentWidth = w; k.clampOffset(animated: true) }
                        .onChange(of: g.size.width) { _, w in k.width = w; k.clampOffset(animated: true) }
                })
                .onPreferenceChange(SelectedFrameKey.self) { r in
                    let moved = r.map { n in k.selectedFrame.map { abs($0.minX - n.minX) > 1 } ?? true } ?? false
                    k.selectedFrame = r
                    k.clampOffset(animated: true, reveal: moved)
                }
                .offset(x: k.offset)
                .frame(maxHeight: .infinity)
                .simultaneousGesture(DragGesture(minimumDistance: 6)
                    .onChanged { e in
                        guard k.isDragging || !isLocked() else { return }
                        if !k.isDragging { k.isDragging = true; k.startOffset = k.offset; k.cancelReturn(); ScrollState.scrolledAt = Date() }
                        var x = k.startOffset + e.translation.width
                        // rubber-band resistance at the edges
                        if x > 0 { x = x / 3 } else if x < minOffset { x = minOffset + (x - minOffset) / 3 }
                        k.offset = x
                    }
                    .onEnded { e in
                        guard k.isDragging else { return }
                        k.isDragging = false
                        let target = min(0, max(minOffset, k.startOffset + e.predictedEndTranslation.width))
                        withAnimation(.spring(response: 0.7, dampingFraction: 0.86)) { k.offset = target }
                        k.returnLater(returnDelay())
                    })
        }
        .mask {
            if fadesEdges {
                let more = k.width - k.contentWidth
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(k.offset < -1 ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(k.offset > more + 1 ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                }
            } else {
                Color.black
            }
        }
        .clipShape(Capsule())
        // clipping hides the scrolled-out items but they still take touches; limit touches to the visible strip
        .contentShape(Capsule())
    }
}
