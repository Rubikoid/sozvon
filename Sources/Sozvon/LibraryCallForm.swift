import SozvonCore
import SwiftUI

struct LibraryCallFormHost: View {
    let call: LibraryCall
    @ObservedObject var model: LibraryCallsModel
    @State private var draft: LibraryCallContext?

    var body: some View {
        Group {
            if let draft {
                LibraryCallForm(call: call, model: model, draft: draft)
            } else {
                ProgressView()
            }
        }
        .task { model.perform { draft = try model.library.pipeline(for: call.id)?.context } }
    }
}

struct LibraryCallForm: View {
    let call: LibraryCall
    @ObservedObject var model: LibraryCallsModel
    @State var draft: LibraryCallContext
    @State private var editingProject: LibraryProject?
    @State private var calendarMessage: String?
    @Environment(\.dismiss) private var dismiss
    private static let newProject = "\u{0}new"

    var body: some View {
        SZWFormSheet(L("О чём был звонок?"), subtitle: L("Тема и ключевые слова помогут расшифровке."),
                     width: 580, columns: true) {
            projectPicker
            TextField(L("Тема") + ":", text: $draft.topic, prompt: Text(L("О чём говорили, двумя словами")))
            LabeledContent("") {
                Button(L("Предложить тему из календаря"), action: suggestCalendar).buttonStyle(.link)
            }
            if let calendarMessage { Text(calendarMessage).foregroundStyle(.secondary) }
            TextField(L("Ключевые слова") + ":", text: $draft.terms, prompt: Text(L("HMAC, invoice.paid, песочница")))
                .help(L("Названия, термины, имена"))
            Picker(L("Язык") + ":", selection: $draft.language) {
                ForEach(SpeechLanguage.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker(L("Модель распознавания") + ":", selection: $draft.model) {
                ForEach([WhisperModel.large, .gigaamV4]) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent(L("Саммари") + ":") {
                Toggle(L("Через Codex"), isOn: $draft.summarize).toggleStyle(.checkbox)
            }
        } actions: {
            Button(L("Позже"), action: dismiss.callAsFunction).keyboardShortcut(.cancelAction)
                .help(L("Закрыть и вернуться к звонку потом: меню Sozvon → «Ждут описания»"))
            Button(L("Расшифровать")) {
                model.perform {
                    try model.library.confirm(draft, for: call.id)
                    model.refreshDetail()
                    model.pipeline.pump()
                    dismiss()
                }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        } leading: {
            Button(L("Не расшифровывать")) {
                model.perform {
                    try model.pipeline.skip(call.id)
                    dismiss()
                }
            }
            .help(L("Оставить запись без расшифровки"))
        }
        .onChange(of: draft) { _, value in
            model.perform {
                try model.library.saveDraft(value, for: call.id)
                model.refreshDetail()
            }
        }
        .sheet(item: $editingProject) { project in
            LibraryProjectForm(project: project) { saved in
                model.perform {
                    try model.library.saveProject(saved)
                    model.reload()
                    model.refreshDetail()
                    draft.project = saved.id
                    editingProject = nil
                }
            }
        }
    }

    private var projectPicker: some View {
        let selected = model.projects.first { $0.id == draft.project }
        return Picker(L("Проект") + ":", selection: Binding(get: { draft.project?.uuidString ?? "" }, set: { value in
            if value == Self.newProject { editingProject = LibraryProject() }
            else { draft.project = UUID(uuidString: value) }
        })) {
            Text(L("Без проекта")).tag("")
            if !model.projects.isEmpty { Divider() }
            ForEach(model.projects) { project in
                Label { Text(project.title) } icon: { SZWDot.image(SZW.projectColor(project.title)) }
                    .tag(project.id.uuidString)
            }
            Divider()
            Text(L("Новый проект…")).tag(Self.newProject)
        }
        .accessibilityValue(selected?.title ?? L("Без проекта"))
        .contextMenu {
            if let selected { Button(L("Изменить…")) { editingProject = selected } }
        }
    }

    private func suggestCalendar() {
        Task {
            guard let event = await CalendarPrefill.meeting(at: call.startedAt) else {
                calendarMessage = L("Нет подходящей встречи в календаре.")
                return
            }
            calendarMessage = nil
            if draft.topic.isEmpty { draft.topic = event.title }
            if draft.project == nil {
                let project = model.projects.first { event.title.localizedCaseInsensitiveContains($0.title) }
                draft.project = project?.id
            }
        }
    }
}

struct LibraryProjectForm: View {
    @State var project: LibraryProject
    let save: (LibraryProject) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SZWFormSheet(project.title.isEmpty ? L("Новый проект") : L("Изменить проект"), width: 560) {
            Section {
                TextField(L("Название"), text: $project.title)
                TextField(L("Контекст проекта"), text: $project.context, axis: .vertical).lineLimit(2...6)
            }
            Section(L("Словарь проекта")) {
                LibraryVocabularyFields(value: $project.vocabulary)
            }
        } actions: {
            Button(L("Отмена"), action: dismiss.callAsFunction).keyboardShortcut(.cancelAction)
            Button(L("Сохранить")) {
                project.title = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
                save(project)
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(project.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

struct LibraryVocabularySheet: View {
    @ObservedObject var model: LibraryCallsModel
    @State private var value = LibraryVocabulary()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SZWFormSheet(L("Общий словарь"), width: 560) {
            Section { LibraryVocabularyFields(value: $value) }
        } actions: {
            Button(L("Отмена"), action: dismiss.callAsFunction).keyboardShortcut(.cancelAction)
            Button(L("Сохранить")) {
                model.perform {
                    try model.library.saveVocabulary(value)
                    dismiss()
                }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .task { model.perform { value = try model.library.vocabulary() } }
    }
}

private struct LibraryVocabularyFields: View {
    @Binding var value: LibraryVocabulary

    var body: some View {
        TextField(L("Термины"), text: $value.terms)
        TextField(L("Замены (исходное=новое, по одной на строку)"), text: $value.substitutions, axis: .vertical)
            .lineLimit(4...8)
    }
}
