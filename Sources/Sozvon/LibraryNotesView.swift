import AppKit
import SozvonCore
import SwiftUI

struct LibraryNotesView: View {
    @ObservedObject var model: LibraryCallsModel
    let call: LibraryCall
    let notes: [LibraryNote]
    let focused: UUID?
    @State private var draft = ""
    @State private var adding = false
    @State private var error: String?
    @FocusState private var fieldFocused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SZBlock(L("Заметки"), spacing: 12) {
            if !adding {
                Button { adding = true } label: {
                    Label(L("Добавить"), systemImage: "plus")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(SZ.accent)
                        .padding(.horizontal, 4).frame(height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(L("Добавить заметку")).accessibilityLabel(L("Добавить заметку"))
            }
        } content: {
            ForEach(notes) { note in
                row(note).id(note.id)
            }
            if notes.isEmpty && !adding {
                Text(L("Заметок пока нет: решения, договорённости, что проверить потом."))
                    .foregroundStyle(.secondary)
            }
            if adding { field }
            if let error { Text(error).szFont(.caption).foregroundStyle(SZ.orange) }
        }
    }

    private func row(_ note: LibraryNote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(note.text).szFont(.bodyRelaxed).foregroundStyle(SZ.label)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text(note.createdAt.formatted(.dateTime.day().month(.wide).hour().minute())
                     + (note.author == .mcp ? " · MCP" : ""))
                    .szFont(SZTextStyle(size: 11, lineHeight: 19, tabular: true)).foregroundStyle(SZ.label3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu { actions(note) } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SZ.label2).frame(width: 22, height: 20).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(L("Действия с заметкой")).accessibilityLabel(L("Действия с заметкой"))
        }
        .padding(.leading, 12)
        .overlay(alignment: .topLeading) {
            Circle().fill(SZ.yellow).frame(width: 5, height: 5).padding(.top, 7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(note.id == focused ? SZ.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .contextMenu { actions(note) }
    }

    @ViewBuilder private func actions(_ note: LibraryNote) -> some View {
        Button(L("Копировать")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(note.text, forType: .string)
        }
        Button(L("Удалить заметку"), role: .destructive) {
            model.perform {
                try model.library.deleteNote(note.id, from: call.id)
                model.refreshDetail()
            }
        }
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: SZ.radiusControl)
        return TextField(L("Заметка"), text: $draft, prompt: Text(L("Заметка")).foregroundStyle(SZ.label3), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...6)
            .focused($fieldFocused).onSubmit(add).onExitCommand(perform: cancel)
            .padding(.vertical, 5).padding(.horizontal, 8)
            .background {
                shape.fill(SZ.textBg.shadow(.inner(color: SZ.hex(scheme == .dark ? 0x00000059 : 0x0000001a), radius: 1, x: 0, y: 1)))
            }
            .overlay {
                shape.inset(by: -0.5).strokeBorder(SZ.hex(scheme == .dark ? 0xffffff1f : 0x00000026), lineWidth: 0.5)
            }
            .onAppear { Task { @MainActor in fieldFocused = true } }
    }

    private func add() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { cancel(); return }
        do {
            try model.library.addNote(draft, to: call.id)
            cancel()
            model.refreshDetail()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func cancel() {
        draft = ""
        error = nil
        adding = false
    }
}
