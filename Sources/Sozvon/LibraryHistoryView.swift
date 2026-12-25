import SozvonCore
import SwiftUI

struct LibraryHistoryView: View {
    @ObservedObject var model: LibraryCallsModel
    let call: LibraryCall
    let current: LibraryCallContext
    @State private var history: [LibraryVersion] = []
    @State private var selected: UUID?
    @State private var left: LibraryTranscript?
    @State private var right: LibraryTranscript?
    @State private var newModel = WhisperModel.large.rawValue
    @State private var project: UUID?
    @State private var topic = ""
    @State private var terms = ""
    @State private var language = "ru"
    @State private var canReprocess = false
    @State private var canRediarize = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker(L("Проект"), selection: $project) {
                    Text(L("Без проекта")).tag(UUID?.none)
                    ForEach(model.projects) { Text($0.title).tag(Optional($0.id)) }
                }
                Button(L("Сменить проект")) {
                    model.perform {
                        try model.library.changeProject(project, for: call.id)
                        model.refreshDetail()
                    }
                }.disabled(project == current.project)
            }
            HStack {
                Picker(L("Модель распознавания"), selection: $newModel) {
                    ForEach([WhisperModel.large, .gigaamV4]) { Text($0.title).tag($0.rawValue) }
                }
                Button(L("Расшифровать заново…")) {
                    model.perform {
                        var context = current
                        context.model = newModel
                        context.project = project
                        context.topic = topic
                        context.terms = terms
                        context.language = language
                        if try model.library.reprocess(context, for: call.id) {
                            model.refreshDetail()
                            model.pipeline.pump()
                            dismiss()
                        }
                    }
                }.disabled(!canReprocess)
                Button(L("Пересчитать говорящих")) {
                    model.perform {
                        if try model.library.rediarize(call.id) {
                            model.refreshDetail()
                            model.pipeline.pump()
                            dismiss()
                        }
                    }
                }.disabled(!canRediarize)
            }
            HStack {
                TextField(L("Тема"), text: $topic)
                TextField(L("Термины"), text: $terms)
                Picker(L("Язык"), selection: $language) {
                    ForEach(SpeechLanguage.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }
            if newModel == WhisperModel.gigaamV4.rawValue {
                Text(L("GigaAM не использует подсказки Whisper; замены слов применяются.")).font(.caption)
            }
            Divider()
            if !history.isEmpty {
                HStack {
                    Picker(L("Версия"), selection: $selected) {
                        ForEach(history) { version in
                            let title = WhisperModel(rawValue: version.context.model)?.title ?? version.context.model
                            Text("\(title) · \(version.createdAt.formatted(date: .abbreviated, time: .standard))")
                                .tag(Optional(version.id))
                        }
                    }
                    if let selected, history.first(where: { $0.id == selected })?.active == false {
                        Button(L("Восстановить версию")) {
                            model.perform {
                                try model.library.useVersion(selected, of: call.id)
                                model.refreshDetail()
                                dismiss()
                            }
                        }
                    }
                }
            }
            HSplitView {
                column(L("Текущая версия"), version: history.first(where: \.active), text: left)
                column(L("Выбранная версия"), version: history.first { $0.id == selected }, text: right)
            }
            HStack {
                Spacer()
                Button(L("Закрыть"), action: dismiss.callAsFunction).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 780, height: 500)
        .task {
            project = current.project
            newModel = current.model
            topic = current.topic
            terms = current.terms
            language = current.language
        }
        .task(id: model.revision) {
            model.perform {
                history = try model.library.versions(of: call.id)
                left = try model.library.transcript(for: call.id)
                selected = selected ?? history.first(where: { !$0.active })?.id ?? history.first?.id
                let running = try model.library.pipeline(for: call.id)?.steps.contains(where: { $0.status == .running }) == true
                let tracks = try model.library.tracks(for: call.id)
                canReprocess = try !running && model.library.hasAudioForReprocess(call.id)
                canRediarize = canReprocess && history.contains(where: \.active)
                    && tracks.contains { $0.source == .system && $0.available }
            }
        }
        .task(id: selected) {
            model.perform {
                right = try selected.flatMap { try model.library.transcript(version: $0, of: call.id) }
            }
        }
    }

    private func column(_ title: String, version: LibraryVersion?, text: LibraryTranscript?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                if let version {
                    Text((version.projectTitle ?? L("Без проекта")) + " · " + version.context.language)
                    if !version.context.topic.isEmpty { Text(version.context.topic) }
                    if !version.context.terms.isEmpty { Text(version.context.terms) }
                    input(L("Слова"), version.words)
                    if let diarization = version.diarization { input(L("Диаризация"), diarization) }
                }
                if let text {
                    ForEach(text.utterances) { utterance in
                        Text(text.label(for: utterance) + ": " + utterance.words.map(\.text).joined(separator: " "))
                            .textSelection(.enabled)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 200)
    }

    private func input(_ label: String, _ value: LibraryVersion.Input) -> some View {
        Text(label + ": " + [value.model, value.revision, value.run.uuidString].compactMap { $0 }.joined(separator: " · "))
            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }
}
