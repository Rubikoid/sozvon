import SozvonCore
import SwiftUI

struct LibraryProjectsView: View {
    @ObservedObject var model: LibraryCallsModel
    @Binding var selection: UUID?
    @State private var editing: LibraryProject?
    @State private var counts: [UUID: Int] = [:]
    @FocusState private var listFocused: Bool

    var body: some View {
        List(selection: $selection) {
            ForEach(model.projects) { project in
                row(project).tag(project.id)
            }
        }
        .listStyle(.inset).alternatingRowBackgrounds(.disabled).focused($listFocused)
        .frame(minHeight: 300)
        .navigationSubtitle(projectCount)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let project = model.projects.first(where: { ids.contains($0.id) }) {
                Button(L("Изменить…")) { editing = project }
            } else {
                Button(L("Новый проект…")) { editing = LibraryProject() }
            }
        } primaryAction: { ids in
            editing = model.projects.first { ids.contains($0.id) }
        }
        .overlay {
            if model.projects.isEmpty {
                ContentUnavailableView {
                    Label(L("Проектов пока нет"), systemImage: "folder")
                } description: {
                    Text(L("Проект хранит контекст, термины и замены для звонков."))
                } actions: {
                    Button(L("Новый проект…")) { editing = LibraryProject() }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = LibraryProject() } label: { Label(L("Новый проект"), systemImage: "plus") }
                    .help(L("Новый проект"))
            }
        }
        .accessibilityLabel(L("Проекты"))
        .onAppear { listFocused = true }
        .task(id: model.revision) { await countCalls() }
        .sheet(item: $editing) { project in
            LibraryProjectForm(project: project) { saved in
                model.perform {
                    try model.library.saveProject(saved)
                    model.reload()
                    model.refreshDetail()
                    selection = saved.id
                    editing = nil
                }
            }
        }
    }

    private var projectCount: String {
        guard !model.projects.isEmpty else { return "" }
        // l10n-ignore-start: the native Projects list shares these plural forms.
        return SZW.count(model.projects.count, ru: ("проект", "проекта", "проектов"), en: ("project", "projects"))
        // l10n-ignore-end
    }

    private func row(_ project: LibraryProject) -> some View {
        let terms = project.vocabulary.terms.split { $0.isWhitespace || $0 == "," }.count
        // l10n-ignore-start: the native Projects list shares these plural forms.
        let termCount = SZW.count(terms, ru: ("термин", "термина", "терминов"), en: ("term", "terms"))
        // l10n-ignore-end
        return HStack(spacing: 10) {
            SZWDot.view(SZW.projectColor(project.title), size: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.title).font(.body.weight(.medium))
                Text(termCount + " · " + Call.callsCount(counts[project.id] ?? 0, language: Engine.uiLanguage))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: L("Изменить…")) { editing = project }
    }

    private func countCalls() async {
        let root = model.library.root
        do {
            let fresh = try await Task.detached(priority: .utility) {
                let local = try CallLibrary(root: root)
                var counts: [UUID: Int] = [:]
                for call in try local.calls() {
                    if let project = try local.pipeline(for: call.id)?.context.project { counts[project, default: 0] += 1 }
                }
                return counts
            }.value
            if !Task.isCancelled { counts = fresh }
        } catch {
            if !Task.isCancelled { model.error = error.localizedDescription }
        }
    }
}
