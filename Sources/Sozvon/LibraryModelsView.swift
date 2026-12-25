import SozvonCore
import SwiftUI

struct LibraryModelsView: View {
    @ObservedObject var model: LibraryCallsModel
    @ObservedObject private var installer = EngineInstaller.shared
    @State private var selected = WhisperModel.large
    @State private var output: [String] = []
    @State private var failed = false
    @State private var completed = false
    let onChange: () -> Void

    var body: some View {
        Section(L("Модель распознавания")) {
            Picker(L("Модель распознавания"), selection: $selected) {
                ForEach([WhisperModel.large, .gigaamV4]) { item in
                    Text(item.title + (item.isDownloaded(in: Paths.libraryModelData(item, in: model.library.root))
                                      ? " · " + L("скачана") : " · " + item.size)).tag(item)
                }
            }.disabled(installer.isRunning)
            SettingsFooter(selected.subtitle)
            if failed { SettingsWarning(L("Не удалось установить модель.")) }
            if completed { SZSettingsStatus(text: L("Модель установлена.")) }
            if !output.isEmpty {
                ScrollView {
                    Text(output.suffix(100).joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
            }
            HStack {
                Spacer()
                if installer.isRunning {
                    ProgressView().controlSize(.small)
                    Button(L("Отмена")) { installer.cancel() }
                } else {
                    Button(L("Установить")) {
                        output = []
                        failed = false
                        completed = false
                        installer.run(selected, root: model.library.root, onLine: { output.append($0) }) { ok in
                            failed = !ok
                            completed = ok
                            onChange()
                            model.pipeline.pump()
                            if ok { model.mcp.start() }
                        }
                        onChange()
                    }
                    .disabled(model.pipeline.isBusy)
                }
            }
        }
    }
}
