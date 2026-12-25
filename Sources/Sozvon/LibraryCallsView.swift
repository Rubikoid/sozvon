import AppKit
import SozvonCore
import SwiftUI

enum LibraryWindowSection: CaseIterable, Hashable {
    case calls, projects, commitments, voices

    var title: String {
        switch self {
        case .calls: L("Звонки")
        case .projects: L("Проекты")
        case .commitments: L("Обязательства")
        case .voices: L("Голоса")
        }
    }

    var icon: String {
        switch self {
        case .calls: "phone"
        case .projects: "folder"
        case .commitments: "checkmark.circle"
        case .voices: "person.wave.2"
        }
    }
}

@MainActor
final class LibraryCallsModel: ObservableObject {
    @Published private(set) var calls: [LibraryCall] = []
    @Published private(set) var projects: [LibraryProject] = []
    @Published var selection: UUID?
    @Published var form: LibraryCall?
    @Published var error: String?
    @Published private(set) var revision = 0
    @Published private(set) var storageProblem: String?
    @Published var jump: LibraryJump?
    @Published var openResult: LibrarySearchNavigation?
    @Published var externalSelection: UUID?
    @Published var recordingStartedAt: Date?
    @Published var transcriptFindRequest = 0
    @Published var transcriptVisible = false
    @Published var section: LibraryWindowSection = .calls {
        didSet {
            if section != .calls {
                jump = nil
                openResult = nil
                transcriptVisible = false
            }
        }
    }
    var openAudioCall: UUID?
    let library: CallLibrary
    let pipeline: LibraryPipelineController
    let mcp: LibraryMCPControl
    private var movingAudio = false
    private var failedTransfers: Set<UUID> = []
    private var retentionTimer: Timer?
    var onPipelineChange: () -> Void = {}
    var showCallWindow: ((UUID) -> Void)?

    func openCall(_ id: UUID) {
        if let showCallWindow { showCallWindow(id) } else { reload(select: id) }
    }

    init(_ library: CallLibrary) {
        self.library = library
        pipeline = LibraryPipelineController(library)
        mcp = LibraryMCPControl(library)
        pipeline.onChange = { [weak self] in
            self?.refreshDetail()
            self?.transferAudio()
            self?.startAutomaticSummaries()
            self?.onPipelineChange()
        }
        pipeline.onError = { [weak self] error in self?.error = error.localizedDescription }
        mcp.onChange = { [weak self] in self?.refreshDetail() }
        mcp.onError = { [weak self] error in self?.error = error.localizedDescription }
    }

    func reload(select id: UUID? = nil) {
        perform {
            calls = try library.calls()
            projects = try library.projects()
            if let id, calls.contains(where: { $0.id == id }) {
                selection = id
                section = .calls
                externalSelection = id
            } else if let selection, !calls.contains(where: { $0.id == selection }) {
                self.selection = nil
                externalSelection = nil
            }
        }
    }

    func describe(_ id: UUID) {
        perform {
            guard try library.pipeline(for: id)?.decision == .draft else { return }
            section = .calls
            form = calls.first { $0.id == id }
        }
    }

    func perform(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refreshDetail() {
        revision += 1
    }

    func startRetention() {
        guard retentionTimer == nil else { return }
        removeExpiredAudio()
        retentionTimer = Timer.repeatingOnMain(every: 300) { [weak self] in self?.removeExpiredAudio() }
    }

    func stopRetention() {
        retentionTimer?.invalidate()
        retentionTimer = nil
    }

    func removeExpiredAudio() {
        guard !movingAudio, !pipeline.isBusy else { return }
        perform {
            try library.updateAudioReadiness()
            for call in calls where call.id != openAudioCall {
                try library.removeExpiredAudio(for: call.id)
            }
            revision += 1
        }
    }

    func summarize(_ id: UUID) {
        perform {
            let settings = try library.codexSettings()
            let disabled = settings.enabled ? nil : L("Codex выключен.")
            guard let input = try library.beginSummary(for: id, unavailableReason: disabled) else {
                throw LibraryCodexFailure(L("Для саммари нужна полная расшифровка."))
            }
            refreshDetail()
            guard settings.enabled else { return }
            Task {
                do {
                    let payload = try await LibrarySummaryPayload.generate(for: input) { prompt in
                        try await LibraryCodex.request(prompt, settings: settings, workingIn: library.root)
                    }
                    try library.saveSummary(payload, for: input)
                } catch {
                    perform { try library.failSummary(input, reason: error.localizedDescription) }
                }
                refreshDetail()
            }
        }
    }

    func startAutomaticSummaries() {
        perform {
            for call in try library.pendingAutomaticSummaries() { summarize(call) }
        }
    }

    func transferAudio(retry: Bool = false) {
        if retry {
            failedTransfers.removeAll()
            storageProblem = nil
        }
        guard !movingAudio, !pipeline.isBusy else { return }
        movingAudio = true
        Task {
            defer { movingAudio = false }
            do {
                if let destination = try library.audioStorage(), !destination.available {
                    storageProblem = L("Диск недоступен. Новые записи остаются на Mac.")
                    return
                }
            } catch {
                storageProblem = error.localizedDescription
                return
            }
            for call in calls where !failedTransfers.contains(call.id) {
                do {
                    guard !pipeline.isBusy else { break }
                    if let transfer = try library.makeTransfer(for: call.id) {
                        let copies = try await Task.detached(priority: .utility) { try transfer.copyTracks() }.value
                        guard !pipeline.isBusy else { break }
                        try library.commitTransfer(transfer, copies: copies)
                        refreshDetail()
                    }
                    for copy in try library.pendingOriginals(for: call.id) {
                        let removed = try await Task.detached(priority: .utility) {
                            try CallLibrary.removeTransferredOriginal(copy)
                        }.value
                        if removed { try library.markOriginalRemoved(copy, for: call.id) }
                    }
                } catch {
                    failedTransfers.insert(call.id)
                    storageProblem = error.localizedDescription
                }
            }
        }
    }
}

struct LibraryCallsView: View {
    @ObservedObject var model: LibraryCallsModel
    @State private var query = ""
    @State private var hits: [LibraryCallList.Row] = []
    @State private var index: LibraryCallList?
    @State private var indexedVersion = ""
    @State private var indexedText = false
    @AppStorage("libraryProjectFilter") private var projectFilter = ""
    @AppStorage("callsTab") private var tab = 0
    @FocusState private var searching: Bool
    @State private var selectedProject: UUID?
    @State private var commitmentPerson: UUID?
    @State private var commitmentProject: UUID?
    @State private var selectedVoice: UUID?

    private var libraryVersion: String { "\(model.revision):\(model.calls.count)" }

    private struct Search: Equatable {
        let version: String
        let query: String
        let project: String
        let external: UUID?
    }

    private var hasSearchText: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var searchText: Binding<String> {
        Binding(get: { query }, set: { value in
            guard value != query else { return }
            model.externalSelection = nil
            query = value
        })
    }

    private var projectSelection: Binding<String> {
        Binding(get: { projectFilter }, set: { value in
            model.externalSelection = nil
            projectFilter = value
        })
    }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 320)
        } detail: {
            workspace.frame(maxWidth: .infinity, maxHeight: .infinity).background(SZ.windowBg)
        }
            .navigationTitle(model.section.title)
            .frame(minWidth: 820, minHeight: 520)
            .task(id: "\(libraryVersion):\(hasSearchText)") { await refreshIndex() }
            .task(id: Search(version: "\(indexedVersion):\(indexedText)", query: query, project: projectFilter,
                             external: model.externalSelection)) { await refreshSearch() }
            .onChange(of: model.projects, initial: true) { _, projects in
                if !projects.contains(where: { $0.id.uuidString == projectFilter }) { projectFilter = "" }
            }
            .sheet(item: $model.form) { call in
                LibraryCallFormHost(call: call, model: model)
            }
            .alert(L("Ошибка"), isPresented: Binding(
                get: { model.error != nil }, set: { if !$0 { model.error = nil } }
            )) {
                Button("OK") { model.error = nil }
            } message: {
                Text(model.error ?? "")
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
                model.refreshDetail()
                model.transferAudio(retry: true)
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
                model.refreshDetail()
                model.transferAudio(retry: true)
            }
    }

    @ViewBuilder private var workspace: some View {
        switch model.section {
        case .calls:
            detail.toolbar(removing: .title)
        case .projects:
            LibraryProjectsView(model: model, selection: $selectedProject)
        case .commitments:
            LibraryCommitmentsView(model: model, person: $commitmentPerson, project: $commitmentProject)
        case .voices:
            LibraryVoicesView(model: model, selection: $selectedVoice)
        }
    }

    private var sectionNavigation: some View {
        VStack(spacing: 2) {
            ForEach(LibraryWindowSection.allCases, id: \.self) { section in
                let selected = model.section == section
                Button {
                    model.section = section
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: section.icon)
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .frame(width: 17)
                        Text(section.title).fontWeight(selected ? .medium : .regular)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(height: 26)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Раздел библиотеки"))
        .padding(.horizontal, 10).padding(.top, 6)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField(L("Поиск по звонкам"), text: searchText)
                .textFieldStyle(.plain).foregroundStyle(.primary).focused($searching)
                .onExitCommand {
                    if query.isEmpty { searching = false }
                    else { searchText.wrappedValue = "" }
                }
            if !query.isEmpty {
                Button(L("Очистить поиск"), systemImage: "xmark.circle.fill") {
                    searchText.wrappedValue = ""
                    searching = true
                }.labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9).frame(height: 26)
        .background(.quaternary.opacity(0.42), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    @ViewBuilder private var detail: some View {
        if let call = model.calls.first(where: { $0.id == model.selection }) {
            LibraryCallDetail(call: call, model: model, tab: $tab).id(call.id)
        } else if model.calls.isEmpty {
            ContentUnavailableView {
                Label(L("Звонков пока нет"), systemImage: "waveform")
            } description: {
                Text(L("Нажми «Записать» на панели или в меню Sozvon."))
            } actions: {
                Button(L("Новый звонок из исходных дорожек…"), action: importAudio)
            }
        } else {
            ContentUnavailableView {
                Label(L("Выбери звонок"), systemImage: "list.bullet.rectangle")
            } description: {
                Text(L("Итоги, расшифровка и запись звонка откроются здесь."))
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            sectionNavigation
            searchField
            callsList
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker(L("Проект"), selection: projectSelection) {
                        Text(L("Все проекты")).tag("")
                        if !model.projects.isEmpty { Divider() }
                        ForEach(model.projects) { Text($0.title).tag($0.id.uuidString) }
                    }.pickerStyle(.inline)
                } label: {
                    Label(L("Проект"), systemImage: projectFilter.isEmpty
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .help(L("Показать звонки одного проекта"))
            }
            ToolbarItem {
                Button(action: importAudio) {
                    Label(L("Новый звонок из исходных дорожек…"), systemImage: "square.and.arrow.down")
                }
                .help(L("Новый звонок из исходных дорожек…"))
            }
        }
        .background {
            Button(L("Найти в расшифровке")) {
                if model.transcriptVisible { model.transcriptFindRequest += 1 }
                else { searching = true }
            }
            .keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
            Button(L("Поиск по звонкам")) { searching = true }
                .keyboardShortcut("f", modifiers: [.command, .option]).opacity(0).accessibilityHidden(true)
        }
    }

    private var callsList: some View {
        let dayLabels = CallDays.Labels(today: L("Сегодня"), yesterday: L("Вчера"), undated: L("Без даты")) {
            $0.formatted(date: .long, time: .omitted)
        }
        let groups = CallDays.group(hits, date: { $0.call.startedAt }, now: Date(), calendar: .current, labels: dayLabels)
        let visibleSelection = model.section == .calls && hits.contains(where: { $0.id == model.selection })
            ? model.selection : nil
        let selection = Binding(get: { visibleSelection }, set: { (id: UUID?) in
            guard let row = hits.first(where: { $0.id == id }) else { return }
            model.externalSelection = nil
            model.selection = row.id
            model.section = .calls
            reveal(row)
        })
        return ScrollViewReader { proxy in
            List(selection: selection) {
                if let started = model.recordingStartedAt {
                    Section(L("Сейчас")) {
                        CallSidebarRowLayout(title: L("Звонок"), date: started) {
                            Label(L("Идёт запись"), systemImage: "circle.fill")
                                .foregroundStyle(SZ.red)
                        }
                    }
                }
                ForEach(groups, id: \.0) { day in
                    Section(day.0) {
                        ForEach(day.1) { row in
                            sidebarRow(row, selected: row.id == visibleSelection)
                                .tag(row.id).id(row.id)
                                .contextMenu {
                                    if row.status == .draft {
                                        Button(L("Описать…")) { model.describe(row.id) }
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: visibleSelection, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
            .overlay {
                if model.calls.isEmpty && model.recordingStartedAt == nil {
                    Text(L("Нет звонков")).font(.title3).foregroundStyle(.tertiary)
                } else if hits.isEmpty && model.recordingStartedAt == nil {
                    if hasSearchText { ContentUnavailableView.search(text: query) }
                    else { ContentUnavailableView(L("В этом проекте звонков нет"), systemImage: "tray") }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let project = model.projects.first(where: { $0.id.uuidString == projectFilter }) {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(.tint)
                        Text(L("Только «%@»", project.title)).lineLimit(1)
                        Spacer(minLength: 0)
                        Button(L("Сбросить")) { projectSelection.wrappedValue = "" }.buttonStyle(.link)
                    }
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.bar)
                }
            }
        }
    }

    @ViewBuilder private func sidebarRow(_ row: LibraryCallList.Row, selected: Bool) -> some View {
        // A tap gesture can consume List selection on macOS. Only an already selected
        // search hit needs a gesture to jump back to the match on a second click.
        let label = LibrarySidebarRow(row: row)
        if selected && row.target != .catalogue {
            label.onTapGesture { reveal(row) }
        } else {
            label
        }
    }

    private func reveal(_ row: LibraryCallList.Row) {
        if case .speech(let seconds) = row.target {
            model.jump = LibraryJump(call: row.id, position: seconds, play: false)
        } else if row.target != .catalogue {
            model.openResult = LibrarySearchNavigation(call: row.id, target: row.target)
        }
    }

    private func refreshIndex() async {
        let root = model.library.root
        let version = libraryVersion
        let includeText = hasSearchText
        do {
            if index == nil || indexedVersion != version || (includeText && !indexedText) {
                let result = try await Task.detached(priority: .userInitiated) {
                    try LibraryCallList(library: CallLibrary(root: root), includeText: includeText)
                }.value
                guard !Task.isCancelled else { return }
                index = result
                indexedVersion = version
                indexedText = includeText
            }
        } catch {
            if !Task.isCancelled { model.error = error.localizedDescription }
        }
    }

    private func refreshSearch() async {
        guard let index, indexedVersion == libraryVersion, indexedText || !hasSearchText else { return }
        let version = indexedVersion
        let text = query
        let project = UUID(uuidString: projectFilter)
        let requested = model.externalSelection
        let result = await Task.detached(priority: .userInitiated) {
            if let requested { return resolveLibraryCall(requested, in: index, query: text, project: project) }
            return (rows: index.rows(query: text, project: project), clearQuery: false, clearProject: false)
        }.value
        guard !Task.isCancelled, version == libraryVersion, query == text,
              UUID(uuidString: projectFilter) == project, model.externalSelection == requested else { return }
        hits = result.rows
        if let requested {
            if hits.contains(where: { $0.id == requested }) {
                if result.clearQuery { query = "" }
                if result.clearProject { projectFilter = "" }
                model.externalSelection = nil
                model.selection = requested
            }
        } else if !hits.contains(where: { $0.id == model.selection }) {
            // A first recording appearing in an empty catalogue is not a navigation request.
            if model.selection == nil, !hasSearchText, project == nil, hits.first?.status == .draft { return }
            model.selection = hits.first?.id
            if let first = hits.first { reveal(first) }
        }
    }

    private func importAudio() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = L("Выберите папку с mic.m4a, system.m4a и исходными смещениями.")
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            model.perform {
                let id = try model.library.importCompatibleAudio(from: folder)
                model.reload(select: id)
            }
        }
    }
}

/// Explicit navigation reveals the requested row while keeping any filter that still matches it.
func resolveLibraryCall(_ id: UUID, in index: LibraryCallList, query: String, project: UUID?)
    -> (rows: [LibraryCallList.Row], clearQuery: Bool, clearProject: Bool) {
    var matches = index.rows(query: query, project: nil)
    var clearQuery = false
    if !matches.contains(where: { $0.id == id }) && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let catalogue = index.rows(query: "", project: nil)
        if catalogue.contains(where: { $0.id == id }) {
            matches = catalogue
            clearQuery = true
        }
    }
    let selected = matches.first { $0.id == id }
    let clearProject = project != nil && selected.map { $0.project != project } == true
    let visible = clearProject || project == nil ? matches : matches.filter { $0.project == project }
    return (visible, clearQuery, clearProject)
}

private struct LibrarySidebarRow: View {
    let row: LibraryCallList.Row
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        CallSidebarRowLayout(title: row.title, date: row.call.startedAt) {
            HStack(spacing: 5) {
                switch row.status {
                case .draft:
                    SZBadge(L("Ждёт описания"))
                case .waiting:
                    state(L("В очереди"), icon: "clock")
                case .running:
                    ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 12, height: 12)
                    Text(L("Расшифровывается…"))
                case .failed:
                    state(L("Не получилось расшифровать"), icon: "exclamationmark.triangle.fill", color: SZ.orange)
                case .skipped:
                    state(L("Без расшифровки"), icon: "waveform.slash")
                case .transcript:
                    if let project = row.projectTitle {
                        SZWDot.view(prominence == .increased ? .white : SZW.projectColor(project), size: 6)
                        Text(project)
                    }
                }
                let duration = Call.minutes(row.call.duration)
                if !duration.isEmpty {
                    if row.status != .transcript || row.projectTitle != nil { Text(verbatim: "·") }
                    Text(duration)
                }
                if row.staleSummary { SZBadge(L("Требует проверки")) }
            }
        }
    }

    private func state(_ title: String, icon: String, color: Color = SZ.label3) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 9))
                .foregroundStyle(prominence == .increased ? Color.white : color)
            Text(title)
        }
    }
}

struct LibrarySearchNavigation: Equatable {
    let id = UUID()
    let call: UUID
    let target: LibrarySearchHit.Target
}

extension LibraryStep {
    var title: String {
        switch self {
        case .prepare: return L("Подготовка аудио")
        case .diarize: return L("Диаризация")
        case .words: return L("Распознавание слов")
        case .echo: return L("Проверка эха")
        case .voices: return L("Сопоставление голосов")
        }
    }
}

struct CallSidebarRowLayout<Subtitle: View>: View {
    let title: String
    let date: Date?
    @ViewBuilder let subtitle: () -> Subtitle

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).szFont(.bodySemibold).lineLimit(1)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let date {
                    Text(date, format: .dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            subtitle().szFont(.small).lineLimit(1).foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
