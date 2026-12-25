import AppKit
import SozvonCore
import SwiftUI

struct LibraryTranscriptView: View {
    let document: LibraryTranscriptDocument
    let transcript: LibraryTranscript
    let scroller: TranscriptScroller
    @ObservedObject var player: CallPlayer
    @ObservedObject var playing: PlayingLine
    let canPlay: Bool
    let jump: LibraryJump?
    let reviewID: String?
    let matches: [TranscriptFind.Match]
    let currentMatch: TranscriptFind.Match?
    let nameVoice: (String) -> Void
    let correct: (SpeechCorrection, Set<Int>, UUID) -> Void
    @State private var editing: Edit?
    @State private var replacement = ""
    @State private var measurement: TranscriptMeasurement?

    private struct Edit: Identifiable {
        let id = UUID()
        let words: Set<Int>
        let revision: UUID
    }

    var body: some View {
        let source = AudioSource(rawValue: player.audioSelection.rawValue)
        let active = playing.time.map { document.active(at: $0, source: source) }
        let height = measurement?.document == document.id ? measurement?.height : nil
        LibraryTranscriptPane(document: document, scroller: scroller,
                              canPlay: canPlay, current: active?.line, active: active?.words ?? [],
                              matches: matches, currentMatch: currentMatch, play: player.play(from:),
                              nameVoice: nameVoice, correct: correct, edit: openEdit,
                              height: height, measured: { measurement = $0 })
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height, alignment: .top)
            .onChange(of: active?.line) { _, line in
                if let line, player.isPlaying { scroller.reveal(line: line) }
            }
            .onChange(of: jump, initial: true) { _, value in
                if let value { reveal(position: value.position, source: value.source) }
            }
            .onChange(of: reviewID) { _, id in
                if let issue = transcript.review.first(where: { $0.id == id }) {
                    reveal(position: issue.start, source: issue.source)
                }
            }
            .sheet(item: $editing) { edit in
                SZWFormSheet(L("Исправить слово…"), columns: true) {
                    TextField(L("Как пишется"), text: $replacement)
                } actions: {
                    Button(L("Отмена")) { editing = nil }.keyboardShortcut(.cancelAction)
                    Button(L("Сохранить")) {
                        correct(.text(replacement), edit.words, edit.revision)
                        editing = nil
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
    }

    private func openEdit(_ words: Set<Int>, revision: UUID) {
        replacement = transcript.words.filter { words.contains($0.id) && !$0.text.isEmpty }.map(\.text).joined(separator: " ")
        editing = Edit(words: words, revision: revision)
    }

    private func reveal(position: Double, source: AudioSource? = nil) {
        guard let line = document.target(at: position, source: source) else { return }
        DispatchQueue.main.async { scroller.reveal(line: line) }
    }
}

private struct TranscriptMeasurement: Equatable {
    let document: UUID
    let width: CGFloat
    let height: CGFloat
}

private struct LibraryTranscriptPane: NSViewRepresentable {
    let document: LibraryTranscriptDocument
    let scroller: TranscriptScroller
    let canPlay: Bool
    let current: Int?
    let active: [NSRange]
    let matches: [TranscriptFind.Match]
    let currentMatch: TranscriptFind.Match?
    let play: (Double) -> Void
    let nameVoice: (String) -> Void
    let correct: (SpeechCorrection, Set<Int>, UUID) -> Void
    let edit: (Set<Int>, UUID) -> Void
    let height: CGFloat?
    let measured: (TranscriptMeasurement) -> Void

    func makeNSView(context: Context) -> LibraryTranscriptTextView {
        let view = LibraryTranscriptTextView()
        view.setAccessibilityLabel(L("Расшифровка"))
        return view
    }

    func updateNSView(_ view: LibraryTranscriptTextView, context: Context) {
        scroller.view = view
        view.measured = measured
        if view.document?.id != document.id {
            view.install(document)
        }
        view.canPlay = canPlay
        view.playPosition = play
        view.nameVoice = nameVoice
        view.speakers = document.speakers
        view.correct = correct
        view.edit = edit
        view.setFind(matches, selected: currentMatch)
        view.current = current.flatMap { view.doc.paragraph(forLine: $0) }
        view.active = active
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LibraryTranscriptTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 600
        // A SwiftUI frame fixes the space in the scroll view, not the AppKit child's size.
        // Use the same height for both rather than remeasuring a speculative width proposal.
        return CGSize(width: width, height: height ?? nsView.fittingHeight(width: width))
    }
}

private final class LibraryTranscriptTextView: TranscriptTextView {
    private(set) var document: LibraryTranscriptDocument?
    var playPosition: (Double) -> Void = { _ in }
    var nameVoice: (String) -> Void = { _ in }
    var speakers: [(id: String, name: String)] = []
    var correct: (SpeechCorrection, Set<Int>, UUID) -> Void = { _, _, _ in }
    var edit: (Set<Int>, UUID) -> Void = { _, _ in }
    var measured: (TranscriptMeasurement) -> Void = { _ in }
    var active: [NSRange] = [] {
        didSet { if active != oldValue { needsDisplay = true } }
    }
    private var matches: [TranscriptFind.Match] = []
    private var selectedMatch: TranscriptFind.Match?
    private var lastMeasurement: TranscriptMeasurement?

    func install(_ document: LibraryTranscriptDocument) {
        self.document = document
        onPlay = { [weak self] line, point in self?.play(line: line, at: point) }
        lines = document.lines
        set(document.text, Self.attributed(document))
        matches = []
        selectedMatch = nil
        reportHeight()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { reportHeight() }
    }

    /// NSHostingView can resize the representable without asking for a new sizeThatFits height.
    /// Report TextKit's natural height at the actual installed width after each width or document change.
    private func reportHeight() {
        guard let document, let container = textContainer, let layout = layoutManager, frame.width > 0 else { return }
        layout.ensureLayout(for: container)
        let value = TranscriptMeasurement(document: document.id, width: frame.width,
                                          height: ceil(layout.usedRect(for: container).maxY + textContainerOrigin.y))
        guard lastMeasurement != value else { return }
        lastMeasurement = value
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastMeasurement == value else { return }
            self.measured(value)
        }
    }

    func setFind(_ found: [TranscriptFind.Match], selected: TranscriptFind.Match?) {
        guard found != matches || selected != selectedMatch else { return }
        matches = found
        selectedMatch = selected
        highlight(found, current: selected)
    }

    private func play(line: Int, at point: NSPoint) {
        guard let document, document.lines.indices.contains(line) else { return }
        let word = character(at: point).flatMap(document.word(at:))
        playPosition(word?.start ?? document.lines[line].start)
    }

    private func character(at point: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: p, in: tc)
        guard glyph < lm.numberOfGlyphs, lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(p)
        else { return nil }
        return lm.characterIndexForGlyph(at: glyph)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let tc = textContainer else { return }
        SZ.ns(SZ.accent).withAlphaComponent(0.12).setFill()
        for chars in active {
            let glyphs = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                       in: tc) { bounds, _ in
                let box = bounds.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)
                if rect.intersects(box) { NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill() }
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let document, let n = paragraph(at: point) else { return super.menu(for: event) }
        let utterance = document.utterances[n]
        let char = character(at: point)
        let word = char.flatMap(document.word(at:))
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        let inSelection = char.map { char in ranges.contains { NSLocationInRange(char, $0) } } ?? false
        let selection = inSelection ? document.ids(in: ranges) : []
        let ids = selection.isEmpty ? word?.coveredIDs ?? Set(utterance.words.map(\.id)) : selection
        let revision = document.revision
        let menu = NSMenu()
        menu.autoenablesItems = false
        if canPlay {
            menu.addItem(ActionMenuItem(L("Слушать отсюда")) { [weak self] in self?.play(line: n, at: point) })
        }
        let copy = inSelection ? selectionCopyText : doc.copyText(doc.paragraphs[n].range)
        menu.addItem(ActionMenuItem(L("Копировать")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copy, forType: .string)
        })
        guard !ids.isEmpty else { return menu }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(L("Исправить слово…")) { [weak self] in self?.edit(ids, revision) })
        let assignment = NSMenu(title: L("Назначить говорящего"))
        for speaker in speakers {
            assignment.addItem(ActionMenuItem(speaker.name) { [weak self] in self?.correct(.speaker(speaker.id), ids, revision) })
        }
        let chooser = NSMenuItem(title: assignment.title, action: nil, keyEquivalent: "")
        chooser.submenu = assignment
        menu.addItem(chooser)
        menu.addItem(ActionMenuItem(L("Разделить говорящего")) { [weak self] in self?.correct(.split, ids, revision) })
        if let speaker = utterance.speaker, speaker != "me" {
            menu.addItem(ActionMenuItem(L("Уточнить, кто это")) { [weak self] in self?.nameVoice(speaker) })
            let merge = NSMenu(title: L("Объединить говорящих"))
            for target in speakers where target.id != speaker {
                merge.addItem(ActionMenuItem(target.name) { [weak self] in self?.correct(.merge(from: speaker, into: target.id), [], revision) })
            }
            let merger = NSMenuItem(title: merge.title, action: nil, keyEquivalent: "")
            merger.submenu = merge
            menu.addItem(merger)
        }
        return menu
    }
}

/// ⌘F on the Transcript tab: the field, "3 of 12", Previous, Next and Close. Return goes to the next match,
/// Shift-Return to the previous one, Esc closes.
struct TranscriptFindBar: View {
    @Binding var query: String
    let index: Int
    let count: Int
    /// Grows on every ⌘F: the field takes the focus again.
    let focusRequest: Int
    var onStep: (Int) -> Void
    var onClose: () -> Void
    @FocusState private var focused: Bool

    private var status: String {
        if query.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
        return count == 0 ? L("Ничего не найдено") : L("%@ из %@", String(index + 1), String(count))
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(SZ.label3).accessibilityHidden(true)
            TextField(L("Найти в расшифровке"), text: $query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { onStep(1) }
                .onExitCommand(perform: onClose)
            Text(status).szFont(SZTextStyle(size: 12, lineHeight: 16, tabular: true)).foregroundStyle(SZ.label2).lineLimit(1)
            Button { onStep(-1) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut(.return, modifiers: .shift)
                .disabled(count == 0)
                .help(L("Предыдущее совпадение"))
                .accessibilityLabel(L("Предыдущее совпадение"))
            Button { onStep(1) } label: { Image(systemName: "chevron.down") }
                .disabled(count == 0)
                .help(L("Следующее совпадение"))
                .accessibilityLabel(L("Следующее совпадение"))
            Button(action: onClose) { Image(systemName: "xmark") }
                .help(L("Закрыть поиск"))
                .accessibilityLabel(L("Закрыть поиск"))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(SZ.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(SZ.sep).frame(height: 1) }
        .onAppear { focused = true }
        .onChange(of: focusRequest) { _, _ in focused = true }
    }
}
