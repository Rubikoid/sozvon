import SozvonCore
import SwiftUI

struct LibraryJump: Equatable {
    let id = UUID()
    let call: UUID
    let position: Double
    var play = true
    var source: AudioSource? = nil
}

struct LibraryCodexSettingsView: View {
    @ObservedObject var model: LibraryCallsModel
    @State private var settings = LibraryCodexSettings()
    @State private var status: String?
    @State private var checking = false
    @State private var models: [String] = []
    @State private var modelNotice: String?
    @State private var loadingModels = false
    @State private var reload: UUID? = UUID()

    var body: some View {
        Section("Codex") {
            Toggle(L("Саммари через Codex"), isOn: $settings.enabled)
            TextField("CODEX_HOME", text: $settings.home)
            TextField(L("Дополнительные переменные, по одной ИМЯ=значение на строку"), text: $settings.environment, axis: .vertical)
                .lineLimit(4...8)
            if settings.enabled {
                HStack {
                    Picker(L("Модель саммари"), selection: $settings.model) {
                        Text(L("По умолчанию в Codex")).tag(nil as String?)
                        if let selected = settings.model, !models.contains(selected) {
                            Text(selected).tag(selected)
                        }
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                    }
                    if loadingModels {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(L("Обновить список моделей"), systemImage: "arrow.clockwise") { reload = UUID() }
                            .labelStyle(.iconOnly)
                            .help(L("Обновить список моделей"))
                    }
                }
                .task(id: reload) { await loadModels() }
                if let modelNotice {
                    Text(modelNotice).foregroundStyle(.secondary)
                } else if let selected = settings.model, !loadingModels, !models.contains(selected) {
                    Text(L("Выбранной модели нет в списке Codex.")).foregroundStyle(.secondary)
                }
            }
            if let status { Text(status).foregroundStyle(.secondary) }
            HStack {
                Button(L("Проверить Codex")) {
                    let snapshot = settings
                    Task {
                        checking = true
                        defer { checking = false }
                        do {
                            try await LibraryCodex.check(snapshot, workingIn: model.library.root)
                            guard snapshot == settings else { return }
                            status = L("Codex ответил без инструментов.")
                        } catch {
                            if snapshot == settings { status = error.localizedDescription }
                        }
                    }
                }.disabled(!settings.enabled || checking)
                Spacer()
                Button(L("Сохранить")) {
                    model.perform {
                        try model.library.saveCodexSettings(settings)
                        model.refreshDetail()
                    }
                }.buttonStyle(.borderedProminent)
            }
        }
        .task { model.perform { settings = try model.library.codexSettings() } }
        .onChange(of: settings) { old, new in
            status = nil
            // Never launch Codex with a partially typed PATH or profile.
            if old.enabled && new.enabled && (old.home != new.home || old.environment != new.environment) {
                reload = nil
                loadingModels = false
                models = []
                modelNotice = L("Настройки изменились. Обновите список моделей.")
            }
        }
    }

    private func loadModels() async {
        guard reload != nil else { return }
        loadingModels = true
        modelNotice = nil
        models = []
        defer { if !Task.isCancelled { loadingModels = false } }
        do {
            let list = try await LibraryCodex.models(settings, workingIn: model.library.root)
            if !Task.isCancelled { models = list }
        } catch {
            if !Task.isCancelled { modelNotice = error.localizedDescription }
        }
    }
}

struct LibraryCitation: Identifiable {
    let line: LibraryTranscript.Utterance
    let speaker: String
    var id: Int { line.id }
}

struct LibraryCitationSheet: View {
    let citation: LibraryCitation
    let open: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SZWFormSheet(L("Историческая цитата")) {
            Text(citation.speaker + " · " + Call.clock(Int(citation.line.start), empty: "0:00"))
                .szFont(.caption).foregroundStyle(SZ.label2)
            Text(citation.line.words.map(\.text).filter { !$0.isEmpty }.joined(separator: " "))
                .szFont(.bodyRelaxed).textSelection(.enabled)
        } actions: {
            Button(L("Закрыть"), action: dismiss.callAsFunction).keyboardShortcut(.cancelAction)
            Button(L("К этому месту в текущей расшифровке"), action: open)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
    }
}

struct LibrarySummaryView: View {
    @ObservedObject var model: LibraryCallsModel
    let call: LibraryCall
    let summary: LibrarySummary
    let labels: [String: String]
    let open: (LibraryCitation) -> Void
    @State private var original: LibraryTranscript?
    @State private var voices: [LibraryVoice] = []
    @State private var commitments: [LibraryCommitment] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SZBlock(L("Коротко")) { bodyText(summary.payload.overview) }
            if !summary.payload.decisions.isEmpty {
                SZBlock(L("Решения"), spacing: 6) {
                    ForEach(summary.payload.decisions.indices, id: \.self) { i in
                        let decision = summary.payload.decisions[i]
                        bullet(decision.text, citations: decision.citations)
                    }
                }
            }
            if !summary.payload.tasks.isEmpty {
                SZBlock(L("Задачи"), spacing: 12) {
                    ForEach(summary.payload.tasks.indices, id: \.self) { i in
                        action(summary.payload.tasks[i], index: i)
                    }
                }
            }
            if !summary.payload.questions.isEmpty {
                SZBlock(L("Открытые вопросы"), spacing: 6) {
                    ForEach(summary.payload.questions.indices, id: \.self) { i in
                        bullet(summary.payload.questions[i], citations: [])
                    }
                }
            }
        }
        .task(id: summary.input.id) { reload() }
        .onChange(of: model.revision) { _, _ in reload() }
    }

    private func bodyText(_ text: String) -> some View {
        Text(text).szFont(.bodyRelaxed).foregroundStyle(SZ.label)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private func bullet(_ text: String, citations ids: [Int]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "•").szFont(.small).foregroundStyle(SZ.label3)
            VStack(alignment: .leading, spacing: 2) {
                bodyText(text)
                citations(ids)
            }
        }
    }

    @ViewBuilder private func citations(_ ids: [Int]) -> some View {
        if !ids.isEmpty, let original {
            FlowLayout(spacing: 6) {
                ForEach(Array(ids.enumerated()), id: \.offset) { _, id in
                    if let line = original.utterances.first(where: { $0.id == id }) {
                        let speaker = line.speaker.flatMap { labels[$0] } ?? original.label(for: line)
                        Button(Call.clock(Int(line.start), empty: "0:00")) {
                            open(LibraryCitation(line: line, speaker: speaker))
                        }
                        .buttonStyle(.link).szFont(SZTextStyle(size: 11, lineHeight: 15, tabular: true))
                    }
                }
            }
        }
    }

    private func action(_ action: LibrarySummaryPayload.Action, index: Int) -> some View {
        let tracked = commitments.first { $0.index == index }
        let status = tracked?.status ?? action.status
        let owner = tracked?.voice.map(voiceName)
            ?? action.owner.speaker.flatMap { labels[$0] ?? original?.label(forSpeaker: $0) }
            ?? action.owner.name
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                model.perform {
                    try model.library.changeTaskStatus(status == .done ? .open : .done, task: index, in: summary)
                    model.refreshDetail()
                }
            } label: { SZTaskRing(done: status == .done) }
            .buttonStyle(.plain)
            .accessibilityLabel(status == .done ? L("Отметить невыполненной") : L("Отметить выполненной"))
            VStack(alignment: .leading, spacing: 3) {
                bodyText(action.text)
                FlowLayout(spacing: 8) {
                    Text(owner ?? L("Исполнитель не определён"))
                    if let due = action.due { Text(due).monospacedDigit() }
                    if action.owner.kind == .mentioned {
                        Menu(L("Уточнить исполнителя")) {
                            ForEach(voices) { voice in
                                Button(voiceName(voice.id)) {
                                    model.perform {
                                        try model.library.identifyMention(task: index, in: summary, as: voice.id)
                                        model.refreshDetail()
                                    }
                                }
                            }
                        }.controlSize(.small)
                    }
                }
                .szFont(.caption).foregroundStyle(SZ.label2)
                citations(action.citations)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func voiceName(_ id: UUID) -> String {
        voices.first(where: { $0.id == id })?.name ?? L("Голос %@", String(id.uuidString.prefix(6)))
    }

    private func reload() {
        model.perform {
            original = try model.library.historicalTranscript(for: summary.input)
            voices = try model.library.voices().filter { $0.mergedInto == nil }
            commitments = try model.library.commitments(in: summary)
        }
    }
}

struct LibraryCommitmentsView: View {
    @ObservedObject var model: LibraryCallsModel
    @Binding var person: UUID?
    @Binding var project: UUID?
    @State private var voices: [LibraryVoice] = []
    @State private var commitments: [LibraryCommitment] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Picker(L("Голос"), selection: $person) {
                    Text(L("Все")).tag(UUID?.none)
                    ForEach(voices) { voice in
                        Text(voice.name ?? L("Голос %@", String(voice.id.uuidString.prefix(6)))).tag(Optional(voice.id))
                    }
                }
                Picker(L("Проект"), selection: $project) {
                    Text(L("Все")).tag(UUID?.none)
                    ForEach(model.projects) { Text($0.title).tag(Optional($0.id)) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            List {
                Section(L("Текущие обязательства")) { rows(commitments.filter { !$0.stale }) }
                if commitments.contains(where: \.stale) {
                    Section(L("Требует проверки")) { rows(commitments.filter(\.stale)) }
                }
            }
            .listStyle(.inset)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: model.revision) { reload() }
            .onChange(of: person) { _, _ in reload() }
            .onChange(of: project) { _, _ in reload() }
    }

    private func rows(_ values: [LibraryCommitment]) -> some View {
        ForEach(Array(values.enumerated()), id: \.offset) { _, item in
            HStack {
                Image(systemName: item.status == .done ? "checkmark.circle.fill" : "circle")
                Button(item.action.text) {
                    model.openCall(item.call)
                }.buttonStyle(.link)
                Spacer()
                if let due = item.action.due { Text(due).foregroundStyle(.secondary) }
            }
        }
    }

    private func reload() {
        model.perform {
            voices = try model.library.voices().filter { $0.mergedInto == nil }
            if let person, !voices.contains(where: { $0.id == person }) { self.person = nil }
            commitments = try model.library.commitments(voice: person, project: project, includeStale: true)
        }
    }
}
