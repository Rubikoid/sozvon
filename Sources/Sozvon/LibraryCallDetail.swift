import AppKit
import SozvonCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryCallDetail: View {
    let call: LibraryCall
    @ObservedObject var model: LibraryCallsModel
    @Binding var tab: Int
    @State private var player = CallPlayer(tracks: [])
    @State private var trackState: [String] = []
    @State private var tracks: [LibraryTrack] = []
    @State private var state: LibraryPipelineState?
    @State private var transcript: LibraryTranscript?
    @State private var document: LibraryTranscriptDocument?
    @State private var summary: LibrarySummary?
    @State private var summaryState: LibrarySummaryState?
    @State private var notes: [LibraryNote] = []
    @State private var voices = TranscriptVoices()
    @State private var naming: LibrarySpeakerSelection?
    @State private var showHistory = false
    @State private var focusedNote: UUID?
    @State private var scrollTarget: LibrarySearchHit.Target?
    @State private var jump: LibraryJump?
    @State private var citation: LibraryCitation?
    @State private var reviewID: String?
    @State private var retention: LibraryRetentionState?
    @State private var marks: [Double] = []
    @State private var voicesDismissed = false
    @State private var scroller = TranscriptScroller()
    @State private var findOpen = false
    @State private var findQuery = ""
    @State private var findIndex = 0
    @State private var findFocus = 0

    init(call: LibraryCall, model: LibraryCallsModel, tab: Binding<Int> = .constant(0)) {
        self.call = call
        self.model = model
        _tab = tab
    }

    private var project: LibraryProject? { model.projects.first { $0.id == state?.context.project } }
    private var title: String { LibraryCallList.title(for: state?.context ?? LibraryCallContext(), project: project?.title) }
    private var playable: Bool { tracks.contains(where: \.available) }
    private var showsTranscript: Bool { transcript != nil && (summary == nil || tab == 1) }
    private var canSummarize: Bool { transcript?.partial == false && summaryState?.running != true }

    var body: some View {
        let matches = findMatches()
        let current = matches.indices.contains(findIndex) ? matches[findIndex] : nil
        VStack(spacing: 0) {
            if findOpen && showsTranscript {
                TranscriptFindBar(query: $findQuery, index: findIndex, count: matches.count, focusRequest: findFocus,
                                  onStep: { direction in
                    findIndex = TranscriptFind.step(from: findIndex, by: direction, count: matches.count)
                    if matches.indices.contains(findIndex) { scroller.reveal(matches[findIndex]) }
                }, onClose: closeFind)
            }
            scrollContent(matches: matches, current: current)
                .safeAreaInset(edge: .bottom, spacing: 0) { playback }
        }
        .clipped()
        .toolbar { callToolbar }
        .task(id: model.revision) { reload() }
        .onAppear { model.openAudioCall = call.id }
        .onDisappear {
            player.stop()
            if model.openAudioCall == call.id {
                model.openAudioCall = nil
                model.transcriptVisible = false
            }
        }
        .onChange(of: showsTranscript, initial: true) { _, visible in
            model.transcriptVisible = visible
            if !visible { closeFind() }
        }
        .onChange(of: model.transcriptFindRequest) { _, _ in
            if showsTranscript {
                findOpen = true
                findFocus += 1
            }
        }
        .onChange(of: findQuery) { _, _ in
            findIndex = 0
            if let first = findMatches().first { DispatchQueue.main.async { scroller.reveal(first) } }
        }
        .onChange(of: document?.id) { _, _ in findIndex = 0 }
        .onChange(of: model.jump, initial: true) { _, value in
            if let value, value.call == call.id {
                jump = value
                model.jump = nil
                locate(value)
            }
        }
        .sheet(item: $naming) { selection in LibraryAssignVoiceSheet(model: model, call: call, speaker: selection.id) }
        .sheet(isPresented: $showHistory) {
            if let state { LibraryHistoryView(model: model, call: call, current: state.context) }
        }
        .sheet(item: $citation) { citation in
            LibraryCitationSheet(citation: citation) { openCitation(citation, current: true) }
        }
    }

    private func scrollContent(matches: [TranscriptFind.Match], current: TranscriptFind.Match?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    voiceSuggestion
                    LibraryNotesView(model: model, call: call, notes: notes, focused: focusedNote)
                    status
                    content(matches: matches, current: current)
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 16)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.openResult, initial: true) { _, result in
                guard let result, result.call == call.id else { return }
                switch result.target {
                case .note(let id):
                    focusedNote = id
                    scrollTarget = .note(id)
                case .summary:
                    tab = 0
                    scrollTarget = .summary
                case .speech, .catalogue:
                    break
                }
                model.openResult = nil
            }
            .task(id: readyScrollTarget) {
                guard let target = readyScrollTarget else { return }
                switch target {
                case .note(let id): proxy.scrollTo(id, anchor: .top)
                case .summary: proxy.scrollTo("summary", anchor: .top)
                case .speech, .catalogue: break
                }
                scrollTarget = nil
            }
        }
    }

    private var readyScrollTarget: LibrarySearchHit.Target? {
        switch scrollTarget {
        case .note(let id) where notes.contains(where: { $0.id == id }): .note(id)
        case .summary where summary != nil && !showsTranscript: .summary
        default: nil
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).szFont(.h1Bold).foregroundStyle(SZ.label).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 5) {
                if let project {
                    SZWDot.view(SZW.projectColor(project.title), size: 7)
                    Text(project.title)
                    Text(verbatim: "·")
                }
                Text(call.startedAt.formatted(.dateTime.day().month(.wide).hour().minute()))
                let duration = Call.minutes(call.duration)
                if !duration.isEmpty { Text(verbatim: "·"); Text(duration) }
            }
            .szFont(SZTextStyle(size: 12, lineHeight: 16, tabular: true))
            .foregroundStyle(SZ.label2).lineLimit(1)
            if let transcript { participants(transcript) }
        }
    }

    @ViewBuilder private var voiceSuggestion: some View {
        if playable, !voicesDismissed, let transcript {
            let unsaved = transcript.speakers.filter { speaker in
                !voices.saved.contains(speaker) && transcript.sampleSpans(for: speaker)
                    .reduce(0) { $0 + $1.end - $1.start } >= 2
            }
            if let first = unsaved.first {
                let names = unsaved.map { voices.names[$0] ?? transcript.label(forSpeaker: $0) }.joined(separator: ", ")
                SZBanner(L("Подписи верные?"), L("Запомни голоса (%@), и в следующих звонках имена подставятся сами.", names)) {
                    Button(L("Не сейчас")) { voicesDismissed = true }.buttonStyle(.borderless).controlSize(.small)
                    if unsaved.count == 1 {
                        Button(L("Запомнить голоса")) { naming = LibrarySpeakerSelection(id: first) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    } else {
                        Menu(L("Запомнить голоса")) {
                            ForEach(unsaved, id: \.self) { speaker in
                                Button(voices.names[speaker] ?? transcript.label(forSpeaker: speaker)) {
                                    naming = LibrarySpeakerSelection(id: speaker)
                                }
                            }
                        }.controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder private func participants(_ transcript: LibraryTranscript) -> some View {
        let heard = Set(transcript.utterances.compactMap(\.speaker))
        let spoken = (["me"] + transcript.speakers).filter { heard.contains($0) }
        if !spoken.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "person.2").font(.system(size: 11)).accessibilityLabel(L("Участники"))
                FlowLayout(spacing: 10) {
                    ForEach(spoken, id: \.self) { speaker in
                        if let person = document?.participants[speaker] {
                            HStack(spacing: 4) {
                                Text(person.name + person.marker)
                                    .fontWeight(.semibold)
                                    .underline(person.kind == .automatic, pattern: .dot)
                                if person.hasSample {
                                    Image(systemName: "waveform").font(.system(size: 11))
                                        .accessibilityLabel(L("Голос сохранён"))
                                }
                            }
                            .foregroundStyle(person.color)
                            .help(person.recognitionTip)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(person.recognitionTip)
                            .contextMenu {
                                if speaker != "me" { Button(L("Уточнить, кто это")) { naming = LibrarySpeakerSelection(id: speaker) } }
                            }
                        }
                    }
                }
            }
            .szFont(.caption).foregroundStyle(SZ.label2)
        }
    }

    @ViewBuilder private func content(matches: [TranscriptFind.Match], current: TranscriptFind.Match?) -> some View {
        if showsTranscript, let transcript, let document {
            LibraryReviewControls(transcript: transcript, player: player, selected: $reviewID) { change, words in
                revise(change, words: words, revision: transcript.revision)
            }
            LibraryTranscriptView(document: document, transcript: transcript, scroller: scroller,
                                  player: player, playing: player.line, canPlay: playable, jump: jump,
                                  reviewID: reviewID, matches: matches, currentMatch: current,
                                  nameVoice: { naming = LibrarySpeakerSelection(id: $0) }, correct: revise)
        } else if let summary {
            LibrarySummaryView(model: model, call: call, summary: summary, labels: voices.names) {
                openCitation($0, current: !summary.stale)
            }
            .id("summary")
        } else {
            VStack(spacing: 10) {
                Image(systemName: "waveform.slash").font(.system(size: 28)).foregroundStyle(SZ.label3)
                Text(L("Нет расшифровки")).szFont(.h2).foregroundStyle(SZ.label2)
            }
            .frame(maxWidth: .infinity).padding(.top, 48)
        }
    }

    @ViewBuilder private var status: some View {
        if state?.decision == .draft {
            SZBanner(L("Ждёт описания"), "") {
                Button(L("Описать…")) { model.describe(call.id) }.buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        ForEach(state?.steps ?? [], id: \.step) { stage in
            if stage.status == .running {
                ProgressView(stage.step.title).controlSize(.small).szFont(.caption)
            } else if state?.decision == .confirmed, let reason = stage.failure, stage.status == .failed {
                SZBanner(stage.step.title, reason) {
                    Button(stage.step == .diarize ? L("Повторить диаризацию") : L("Повторить")) {
                        model.perform {
                            try model.library.retry(stage.step, for: call.id)
                            model.refreshDetail()
                            model.pipeline.pump()
                        }
                    }.controlSize(.small)
                }
            }
        }
        if let failure = retention?.failure {
            Label(L("Не удалось удалить аудио: %@", failure), systemImage: "exclamationmark.circle").foregroundStyle(SZ.label2)
        }
        if retention?.removedAt != nil {
            Text(L("Полная запись удалена по сроку хранения.")).foregroundStyle(SZ.label2)
        } else {
            LibraryAudioWarnings(tracks: tracks, player: player)
        }
        if summaryState?.running == true {
            ProgressView(L("Обновляю саммари…")).controlSize(.small).szFont(.caption)
        } else if let failure = summaryState?.failure {
            SZBanner(L("Без саммари"), failure) {
                Button(L("Повторить")) { model.summarize(call.id) }.disabled(!canSummarize).controlSize(.small)
            }
        }
        if summary?.stale == true {
            SZBanner(L("Требует проверки"), L("Саммари устарело.")) {
                Button(L("Обновить саммари")) { model.summarize(call.id) }
                    .buttonStyle(.borderedProminent).controlSize(.small).disabled(!canSummarize)
            }
        }
        if let transcript, let next = transcript.pendingCorrections.first {
            SZBanner(L("Не перенесено правок: %@", transcript.pendingCorrections.count),
                     next.correction.anchors.first?.speech.text ?? "") {
                if let anchor = next.correction.anchors.first {
                    Button(L("Слушать фрагмент")) { model.jump = LibraryJump(call: call.id, position: anchor.speech.start) }
                        .disabled(!playable).controlSize(.small)
                }
                Button(L("Не переносить правку")) {
                    model.perform {
                        try model.library.discardPendingCorrection(next.id, at: transcript.revision, in: call.id)
                        model.refreshDetail()
                    }
                }.controlSize(.small)
            }
        }
    }

    @ViewBuilder private var detailTabs: some View {
        if summary != nil && transcript != nil {
            Picker(L("Вид"), selection: $tab) {
                Text(L("Саммари")).tag(0)
                Text(L("Расшифровка")).tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .help(L("Саммари или расшифровка"))
        }
    }

    @ToolbarContentBuilder private var callToolbar: some ToolbarContent {
        let tools = ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 3) {
                copyAction
                exportAction
                processingActions
            }
        }
        if #available(macOS 26.0, *) {
            if summary != nil && transcript != nil {
                ToolbarItem(placement: .primaryAction) { detailTabs }
                    .sharedBackgroundVisibility(.hidden)
            }
            ToolbarSpacer(.flexible, placement: .primaryAction)
            tools.sharedBackgroundVisibility(.hidden)
        } else {
            if summary != nil && transcript != nil {
                ToolbarItem(placement: .navigation) { detailTabs }
            }
            tools
        }
    }

    @ViewBuilder private var copyAction: some View {
        if showsTranscript, let document {
            LibraryToolbarAction(L("Копировать"), symbol: "doc.on.doc", help: L("Копировать расшифровку")) {
                copy(document.text.copyText(NSRange(location: 0, length: document.text.length)))
            }
        } else if let summary {
            LibraryToolbarAction(L("Копировать"), symbol: "doc.on.doc", help: L("Копировать саммари")) {
                model.perform { copy(try model.library.markdown(for: summary)) }
            }
        }
    }

    private var exportAction: some View {
        LibraryToolbarAction("Markdown", symbol: "square.and.arrow.up", help: L("Выгрузить Markdown"), action: export)
    }

    @ViewBuilder private var processingActions: some View {
        if state?.decision == .draft {
            LibraryToolbarAction(L("Описать…"), symbol: "text.bubble", help: L("Описать звонок")) {
                model.describe(call.id)
            }
        } else if state?.decision == .confirmed {
            LibraryToolbarAction(L("Версии"), symbol: "clock.arrow.circlepath", help: L("Версии и проект")) {
                showHistory = true
            }
        }
        if transcript != nil {
            LibraryToolbarAction(L("Саммари"), symbol: "arrow.clockwise", help: L("Обновить саммари")) {
                model.summarize(call.id)
            }
            .disabled(!canSummarize)
        }
    }

    @ViewBuilder private var playback: some View {
        if !tracks.isEmpty || !marks.isEmpty {
            VStack(spacing: 4) {
                HStack(spacing: 10) {
                    if !marks.isEmpty {
                        Text(L("Отметки")).szFont(.caption).foregroundStyle(SZ.label2)
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(marks, id: \.self) { offset in
                                    Button(Call.clock(Int(offset), empty: "0:00"), systemImage: "star") {
                                        model.jump = LibraryJump(call: call.id, position: offset, play: playable)
                                    }
                                    .monospacedDigit()
                                }
                            }.padding(.vertical, 2)
                        }
                        .controlSize(.small)
                        .scrollIndicators(.visible)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if !tracks.isEmpty {
                        LibraryAudioSources(player: player, tracks: tracks)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8)
                if playable { PlayerBar(player: player, hasTranscript: transcript != nil) }
            }
            .padding(.bottom, playable ? 0 : 8)
            .background(SZ.bar)
        }
    }

    private func reload() {
        model.perform {
            let updated = try model.library.tracks(for: call.id)
            let stamp = updated.map { $0.url.path + ":\($0.available)" }
            if stamp != trackState {
                let position = player.time
                player.stop()
                player = CallPlayer(tracks: updated)
                trackState = stamp
                tracks = updated
                if playable {
                    player.prepare()
                }
                if position > 0 { player.cue(position) }
                else if let jump { player.cue(jump.position) }
            }
            state = try model.library.pipeline(for: call.id)
            let text = try model.library.transcript(for: call.id)
            summary = try model.library.summary(for: call.id)
            summaryState = try model.library.summaryState(for: call.id)
            notes = try model.library.notes(in: call.id)
            retention = try model.library.retention(for: call.id)
            let updatedVoices = try model.library.transcriptVoices(in: call.id)
            let important = try model.library.marks(for: call.id)
            if text?.revision != document?.revision || updatedVoices != voices || important != marks {
                document = text.map { LibraryTranscriptDocument($0, voices: updatedVoices, marks: important) }
            }
            transcript = text
            voices = updatedVoices
            marks = important
        }
    }

    private func locate(_ jump: LibraryJump) {
        tab = 1
        if playable && jump.play { player.play(from: jump.position) }
        else { player.cue(jump.position) }
    }

    private func openCitation(_ source: LibraryCitation, current: Bool) {
        if current {
            citation = nil
            model.jump = LibraryJump(call: call.id, position: source.line.start, play: false, source: source.line.source)
        } else {
            citation = source
        }
    }

    private func revise(_ change: SpeechCorrection, words: Set<Int>, revision: UUID) {
        model.perform {
            try model.library.revise(change, words: words, at: revision, of: call.id)
            model.refreshDetail()
        }
    }

    private func findMatches() -> [TranscriptFind.Match] {
        guard findOpen, let document else { return [] }
        return TranscriptFind.matches(findQuery, in: document.lines.map(\.text))
    }

    private func closeFind() {
        findOpen = false
        findQuery = ""
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func export() {
        let save = NSSavePanel()
        save.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        save.nameFieldStringValue = "Sozvon-\(call.id.uuidString.prefix(8)).md"
        save.begin { result in
            guard result == .OK, let url = save.url else { return }
            model.perform { try model.library.markdown(for: call.id).write(to: url, atomically: true, encoding: .utf8) }
        }
    }
}

private struct LibraryToolbarAction: View {
    let title: String
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    init(_ title: String, symbol: String, help: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 18)).frame(height: 20)
                Text(title).font(.system(size: 11)).lineLimit(1)
            }
            .frame(width: 66, height: 39)
            .foregroundStyle(SZ.label)
            .opacity(enabled ? 1 : 0.42)
            .background {
                if enabled && hovering { RoundedRectangle(cornerRadius: 5).fill(.quaternary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct LibraryAudioWarnings: View {
    let tracks: [LibraryTrack]
    @ObservedObject var player: CallPlayer

    var body: some View {
        ForEach(tracks, id: \.source) { track in
            if let issue = track.captureIssue {
                Label("\(track.source.title): \(issue.description)", systemImage: "exclamationmark.circle")
                    .szFont(.caption).foregroundStyle(SZ.label2)
            } else if !track.available || player.unreadableTracks.contains(track.url) {
                Label(L("%@: дорожка недоступна.", track.source.title), systemImage: "exclamationmark.circle")
                    .szFont(.caption).foregroundStyle(SZ.label2)
            }
        }
    }
}

private struct LibraryAudioSources: View {
    @ObservedObject var player: CallPlayer
    let tracks: [LibraryTrack]

    var body: some View {
        Picker(L("Дорожка"), selection: Binding(get: { player.audioSelection }, set: { player.selectAudio($0) })) {
            ForEach([CallPlayer.AudioSelection.mic, .system, .mix]) { choice in
                Text(title(for: choice)).tag(choice).disabled(!available(choice))
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help(L("Дорожка"))
    }

    private func title(for choice: CallPlayer.AudioSelection) -> String {
        switch choice {
        case .mic: AudioSource.mic.title
        case .system: L("Динамик")
        case .mix: choice.title
        }
    }

    private func available(_ choice: CallPlayer.AudioSelection) -> Bool {
        tracks.contains {
            $0.available && !player.unreadableTracks.contains($0.url) &&
                (choice == .mix || $0.source.rawValue == choice.rawValue)
        }
    }
}
