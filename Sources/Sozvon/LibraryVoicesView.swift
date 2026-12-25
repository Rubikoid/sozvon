import AppKit
import AVFoundation
import SozvonCore
import SwiftUI

struct LibrarySpeakerSelection: Identifiable {
    let id: String
}

struct LibraryVoiceAssignmentDraft {
    enum Mode: Hashable { case existing, new, unknown }
    enum NameField: Hashable { case new, unnamed(UUID) }

    var mode: Mode = .unknown
    var selectedVoice: UUID?
    var names: [NameField: String] = [:]
    var includeSample = false
    private(set) var calendarNames: [String] = []

    mutating func prefill(_ identity: LibrarySpeakerIdentity) {
        if let voice = identity.voice {
            mode = .existing
            selectedVoice = voice
        }
    }

    var wantsSample: Bool { includeSample && mode != .unknown }

    func nameField(in voices: [LibraryVoice]) -> NameField? {
        if mode == .new { return .new }
        if mode == .existing, let voice = voices.first(where: { $0.id == selectedVoice }), voice.name == nil {
            return .unnamed(voice.id)
        }
        return nil
    }

    func choice(in voices: [LibraryVoice]) -> LibrarySpeakerChoice? {
        let name = nameField(in: voices).flatMap { Self.name(names[$0]) }
        switch mode {
        case .existing:
            guard let selectedVoice, voices.contains(where: { $0.id == selectedVoice }) else { return nil }
            return .existing(selectedVoice, name: name)
        case .new:
            return name.map(LibrarySpeakerChoice.new)
        case .unknown:
            return .unknown
        }
    }

    func hasDiscardedNames(in voices: [LibraryVoice]) -> Bool {
        let field = nameField(in: voices)
        return names.contains { $0.key != field && Self.name($0.value) != nil }
    }

    mutating func offerCalendarNames(_ attendees: [CalendarEvent.Attendee]) {
        var seen = Set<String>()
        calendarNames = attendees.filter { !$0.isMe }.compactMap { Self.name($0.name) }
            .filter { seen.insert($0).inserted }
    }

    private static func name(_ input: String?) -> String? {
        guard let name = input?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }
}

@MainActor
final class LibraryVoiceAssignmentSubmission: ObservableObject {
    enum Phase: Equatable { case editing, addingSample(UUID), sampleFailed(UUID), finished }
    typealias SampleCompletion = @MainActor (Result<Void, Error>) -> Void

    @Published private(set) var phase: Phase = .editing
    @Published private(set) var error: String?

    var isAddingSample: Bool {
        if case .addingSample = phase { return true }
        return false
    }

    func save(_ choice: LibrarySpeakerChoice?, includeSample: Bool,
              identify: (LibrarySpeakerChoice) throws -> UUID?,
              addSample: (UUID, @escaping SampleCompletion) throws -> Void,
              close: @escaping () -> Void) {
        let voice: UUID
        error = nil
        switch phase {
        case .editing:
            guard let choice else { return }
            do {
                let saved = try identify(choice)
                guard includeSample, let saved else {
                    phase = .finished
                    close()
                    return
                }
                voice = saved
            } catch {
                self.error = error.localizedDescription
                return
            }
        case .sampleFailed(let saved):
            voice = saved
        case .addingSample, .finished:
            return
        }
        phase = .addingSample(voice)
        do {
            try addSample(voice) { [weak self] result in
                guard let self, self.phase == .addingSample(voice) else { return }
                switch result {
                case .success:
                    self.phase = .finished
                    close()
                case .failure(let error):
                    self.sampleFailed(voice, error: error)
                }
            }
        } catch {
            sampleFailed(voice, error: error)
        }
    }

    private func sampleFailed(_ voice: UUID, error: Error) {
        phase = .sampleFailed(voice)
        self.error = error.localizedDescription
    }
}

struct LibraryAssignVoiceSheet: View {
    @ObservedObject var model: LibraryCallsModel
    let call: LibraryCall
    let speaker: String
    @StateObject private var submission = LibraryVoiceAssignmentSubmission()
    @State private var draft = LibraryVoiceAssignmentDraft()
    @State private var identity: LibrarySpeakerIdentity?
    @State private var voices: [LibraryVoice] = []
    @State private var loadError: String?
    @State private var calendarRequest = 0
    @State private var calendarLoading = false
    @State private var calendarMessage: String?
    @State private var confirmDiscard = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Кто это?")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            form.fixedSize(horizontal: false, vertical: true)
            status
            HStack(spacing: 8) {
                Spacer()
                Button(L("Отмена"), action: dismiss.callAsFunction)
                    .keyboardShortcut(.cancelAction).disabled(submission.isAddingSample)
                Button(L("Сохранить")) {
                    if submission.phase == .editing && draft.hasDiscardedNames(in: voices) { confirmDiscard = true }
                    else { save() }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(identity == nil || submission.isAddingSample || draft.choice(in: voices) == nil)
            }
        }
        .padding(20)
        .frame(width: 540)
        .interactiveDismissDisabled(submission.isAddingSample)
        .task { load() }
        .task(id: calendarRequest) { await loadCalendarNames() }
        .alert(L("Неиспользованные имена"), isPresented: $confirmDiscard) {
            Button(L("Отмена"), role: .cancel) {}
            Button(L("Сохранить"), action: save)
        } message: {
            Text(L("Сохранится только выбранный вариант. Введённые имена в других вариантах будут потеряны."))
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                option(L("Существующий человек"), .existing)
                option(L("Новый человек"), .new)
                option(L("Оставить неопознанным"), .unknown)
            }
            .disabled(identity == nil || submission.phase != .editing)
            Divider()
            Toggle(isOn: Binding(get: { draft.wantsSample }, set: { draft.includeSample = $0 })) {
                Text(L("Использовать фрагменты этого звонка для распознавания в будущем"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .disabled(draft.mode == .unknown || identity == nil || submission.phase != .editing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func option(_ title: String, _ mode: LibraryVoiceAssignmentDraft.Mode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LibraryIdentityRadio(title: title, selected: draft.mode == mode) { draft.mode = mode }
                .fixedSize()
            if mode == .existing, showSuggestionNames, !suggestedPeople.isEmpty {
                let hint = L("★ Возможные совпадения: %@", suggestedPeople.map(\.title).joined(separator: ", "))
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(hint).padding(.leading, 23)
            }
            if draft.mode == mode, mode != .unknown {
                fields.padding(.leading, 23)
            }
        }
    }

    @ViewBuilder private var fields: some View {
        VStack(alignment: .leading, spacing: 8) {
            if draft.mode == .existing {
                Picker(L("Голос"), selection: $draft.selectedVoice) {
                    Text(L("Выберите человека")).tag(UUID?.none)
                    ForEach(rankedVoices) { voice in
                        Text(voice.title + (identity?.suggestions.contains(voice.id) == true ? " ★" : "")).tag(Optional(voice.id))
                    }
                }.pickerStyle(.menu).labelsHidden()
                if let identity, let current = identity.voice, current == draft.selectedVoice, !identity.confirmed {
                    Text(L("Связь предложена распознаванием. Проверьте её перед сохранением."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !showSuggestionNames, !suggestedPeople.isEmpty {
                    Text(L("★ — подсказка распознавания")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let field = draft.nameField(in: voices) {
                let label = field == .new ? L("Имя") : L("Имя (необязательно)")
                TextField(label, text: Binding(get: { draft.names[field, default: ""] },
                                               set: { draft.names[field] = $0 }), prompt: Text(label))
                    .textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(label)
                if field != .new {
                    Text(L("Это имя будет использоваться для этого человека во всех звонках."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                calendar(field)
            }
        }
    }

    private var showSuggestionNames: Bool { draft.mode != .existing || draft.selectedVoice == nil }

    private var suggestedPeople: [LibraryVoice] {
        (identity?.suggestions ?? []).compactMap { id in voices.first { $0.id == id } }
    }

    private var rankedVoices: [LibraryVoice] {
        suggestedPeople + voices.filter { identity?.suggestions.contains($0.id) != true }
    }

    @ViewBuilder private func calendar(_ field: LibraryVoiceAssignmentDraft.NameField) -> some View {
        if calendarLoading {
            ProgressView().controlSize(.small)
                .accessibilityLabel(L("Показать имена из календаря"))
        } else if !draft.calendarNames.isEmpty {
            Menu(L("Приглашённые")) {
                ForEach(draft.calendarNames, id: \.self) { name in
                    Button(name) { draft.names[field] = name }
                }
            }.fixedSize()
        } else {
            Button(L("Показать имена из календаря")) { calendarRequest += 1 }
            if let calendarMessage {
                Text(calendarMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var diagnostic: String? { loadError ?? submission.error }

    @ViewBuilder private var status: some View {
        if submission.isAddingSample {
            ProgressView(L("Добавляю эталон…")).controlSize(.small)
        } else if let error = diagnostic {
            let details = Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                if case .sampleFailed = submission.phase {
                    Text(L("Связь сохранена, но эталон не добавлен. «Сохранить» повторит попытку, «Отмена» закроет панель без эталона."))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .vertical) {
                    details
                    ScrollView { details.frame(maxWidth: .infinity, alignment: .leading) }
                }.frame(maxHeight: 45, alignment: .topLeading)
            }
            .font(.callout)
        }
    }

    private func load() {
        do {
            let identity = try model.library.speakerIdentity(for: speaker, in: call.id)
            voices = try model.library.voices().filter { $0.mergedInto == nil }
            draft.prefill(identity)
            self.identity = identity
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadCalendarNames() async {
        guard calendarRequest > 0 else { return }
        calendarLoading = true
        calendarMessage = nil
        let meeting = await CalendarPrefill.meeting(at: call.startedAt)
        guard !Task.isCancelled else { return }
        draft.offerCalendarNames(meeting?.attendees ?? [])
        calendarLoading = false
        if draft.calendarNames.isEmpty { calendarMessage = L("Не удалось найти имена участников в календаре.") }
    }

    private func save() {
        guard let identity else { return }
        submission.save(draft.choice(in: voices), includeSample: draft.wantsSample) { choice in
            let voice = try model.library.identifySpeaker(choice, from: identity)
            model.refreshDetail()
            return voice
        } addSample: { voice, completion in
            try model.pipeline.addSample(for: speaker, voice: voice, call: call.id, revision: identity.revision,
                                         completion: completion)
        } close: {
            dismiss()
        }
    }
}

private struct LibraryIdentityRadio: NSViewRepresentable {
    let title: String
    let selected: Bool
    let select: () -> Void
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        NSButton(radioButtonWithTitle: title, target: context.coordinator, action: #selector(Coordinator.activate))
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        button.state = selected ? .on : .off
        button.isEnabled = enabled
        context.coordinator.select = select
    }

    final class Coordinator: NSObject {
        var select: () -> Void = {}
        @objc func activate() { select() }
    }
}

struct LibraryVoicesView: View {
    @ObservedObject var model: LibraryCallsModel
    @Binding var selection: UUID?
    @State private var voices: [LibraryVoice] = []
    @State private var samples: [LibraryVoiceSample] = []
    @State private var linkedCalls: [LibraryCall] = []
    @State private var suggestions: [UUID] = []
    @State private var mergeTarget: UUID?
    @State private var deletion: LibraryVoiceDeletion?
    @State private var name = ""
    @State private var player: AVPlayer?
    @State private var confirming = false

    var body: some View {
        Group {
            if voices.isEmpty {
                ContentUnavailableView {
                    Label(L("Голосов пока нет"), systemImage: "person.wave.2")
                } description: {
                    Text(L("Чтобы создать голос, открой звонок и выбери «Уточнить, кто это» в меню имени собеседника."))
                }
            } else {
                HStack(spacing: 0) {
                    List(voices, selection: $selection) { voice in
                        Label(voice.title, systemImage: voice.mergedInto == nil ? "person.wave.2" : "person.2")
                            .foregroundStyle(voice.mergedInto == nil ? .primary : .secondary)
                            .lineLimit(1)
                            .tag(voice.id)
                    }
                    .listStyle(.inset)
                    .frame(width: 176)
                    Divider()
                    Group {
                        if let voice = voices.first(where: { $0.id == selection }) {
                            detail(voice)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: model.revision) { reload() }
        .sheet(item: $deletion) { deletionSheet($0) }
        .onChange(of: selection) { _, _ in
            stopPlayback()
            confirming = false
            mergeTarget = nil
            deletion = nil
            reload()
        }
        .onDisappear { stopPlayback() }
    }

    private func detail(_ voice: LibraryVoice) -> some View {
        let partner = voices.first { voice.mergedInto == nil ? $0.mergedInto == voice.id : $0.id == voice.mergedInto }
        return Form {
            Section {
                if voice.mergedInto == nil {
                    renameControls(voice)
                    if !suggestions.isEmpty {
                        Menu(L("Похожие голоса")) {
                            ForEach(voices.filter { suggestions.contains($0.id) }) { target in
                                Button(target.title) { selection = target.id }
                            }
                        }
                    }
                    Menu(L("Объединить с голосом")) {
                        ForEach(voices.filter { $0.id != voice.id && $0.mergedInto == nil }) { target in
                            Button(target.title) {
                                mergeTarget = target.id
                                confirming = true
                            }
                        }
                    }
                }
                if let partner {
                    Text(L("Чтобы удалить голос, сначала отмените слияние с «%@».", partner.title))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(L("Отменить слияние")) {
                        model.perform {
                            try model.library.undoVoiceMerge(voice.mergedInto == nil ? partner.id : voice.id)
                            model.refreshDetail()
                        }
                    }
                }
            } header: {
                HStack {
                    Text(voice.title).lineLimit(1).help(voice.title)
                    Spacer()
                    if partner == nil {
                        Button(L("Удалить голос…")) {
                            model.perform { deletion = try model.library.voiceDeletion(for: voice) }
                        }
                        .buttonStyle(.bordered).fixedSize()
                        .foregroundStyle(SZ.voiceDelete)
                    }
                }
            }
            ForEach(samples) { sample in
                Section(L("Эталон %@ с", Int(sample.fingerprint.seconds))) {
                    ForEach(sample.clips, id: \.file) { clip in
                        Button(L("Слушать: %@ · %@", clip.source.title, Call.clock(Int(clip.start), empty: "0:00"))) {
                            stopPlayback()
                            player = AVPlayer(url: clip.file)
                            player?.play()
                        }.disabled(!FileManager.default.isReadableFile(atPath: clip.file.path))
                    }
                    Button(L("Пересчитать отпечаток")) { model.perform { try model.pipeline.reembed(sample) } }
                }
            }
            if !linkedCalls.isEmpty {
                Section(L("Связанные звонки")) {
                    ForEach(linkedCalls) { call in
                        Button(DateFormatter.localizedString(from: call.startedAt, dateStyle: .medium, timeStyle: .short)) {
                            model.openCall(call.id)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(L("Объединить голоса?"), isPresented: $confirming, titleVisibility: .visible) {
            if let target = mergeTarget, let item = voices.first(where: { $0.id == target }) {
                Button(L("Объединить с %@", item.title)) {
                    model.perform {
                        try model.library.mergeVoice(voice.id, into: target)
                        model.refreshDetail()
                    }
                }
            }
        } message: {
            Text(L("Связи звонков и все эталоны сохранятся. Слияние можно отменить."))
        }
    }

    private func deletionSheet(_ item: LibraryVoiceDeletion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Удалить голос «%@»?", item.voice.title))
                .font(.title3.weight(.semibold)).lineLimit(3).accessibilityAddTraits(.isHeader)
            Text(L("Эталоны: %@  ·  Связанные звонки: %@", item.sampleCount, item.callCount))
            Text(L("Карточка и эталоны будут удалены. В расшифровках вместо имени появится номер собеседника."))
                .foregroundStyle(SZ.label.opacity(0.75))
            Text(L("Задачи потеряют связь с голосом. Статусы задач, записи и текст звонков сохранятся."))
                .foregroundStyle(SZ.label.opacity(0.75))
            HStack(spacing: 10) {
                Button(role: .cancel) { deletion = nil } label: {
                    Text(L("Отмена")).frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)
                Button(role: .destructive) { deleteVoice(item) } label: {
                    Text(L("Удалить голос")).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(SZ.voiceDeleteFill, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
            .controlSize(.large).buttonBorderShape(.roundedRectangle(radius: 8))
        }
        .padding(20).frame(width: 344).fixedSize(horizontal: false, vertical: true)
    }

    private func deleteVoice(_ item: LibraryVoiceDeletion) {
        deletion = nil
        guard selection == item.id else { return }
        guard model.pipeline.reembeddingVoice != item.id else {
            model.error = L("Дождитесь окончания обработки.")
            return
        }
        stopPlayback()
        model.perform {
            defer { model.refreshDetail() } // File cleanup can fail after the database committed.
            try model.library.deleteVoice(item)
            if let index = voices.firstIndex(where: { $0.id == item.id }) {
                selection = voices.dropFirst(index + 1).first?.id ?? voices.prefix(index).last?.id
            }
        }
    }

    private func renameControls(_ voice: LibraryVoice) -> some View {
        let field = TextField(L("Имя"), text: $name).textFieldStyle(.roundedBorder)
        let rename = Button(L("Переименовать")) {
            model.perform {
                try model.library.renameVoice(voice.id, name: name)
                model.refreshDetail()
                model.pipeline.reconsiderHistory()
            }
        }.fixedSize()

        return ViewThatFits(in: .horizontal) {
            HStack {
                field.frame(minWidth: 156)
                rename
            }
            VStack(alignment: .leading, spacing: 8) {
                field
                rename
            }
        }
    }

    private func reload() {
        model.perform {
            voices = try model.library.voices()
            if !voices.contains(where: { $0.id == selection }) { selection = voices.first?.id }
            guard let selected = selection else { return }
            let library = model.library
            name = voices.first { $0.id == selected }?.name ?? ""
            samples = try library.voiceSamples(for: selected)
            suggestions = try library.likelyDuplicateVoices().compactMap {
                $0 == selected ? $1 : $1 == selected ? $0 : nil
            }
            let canonical = try library.canonicalVoice(selected)
            let callIDs = try library.voiceLinks().filter { try library.canonicalVoice($0.voice) == canonical }.map(\.call)
            linkedCalls = model.calls.filter { callIDs.contains($0.id) }
        }
    }

    private func stopPlayback() {
        player?.pause()
        player = nil
    }
}

private extension LibraryVoice {
    var title: String { name ?? L("Голос %@", String(id.uuidString.prefix(6))) }
}
