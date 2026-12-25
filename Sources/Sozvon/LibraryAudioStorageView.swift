import AppKit
import SozvonCore
import SwiftUI

struct LibraryAudioStorageView: View {
    @ObservedObject var model: LibraryCallsModel
    @State private var location: AudioStorageLocation?
    @State private var days = 0
    var body: some View {
        Section(L("Хранение аудио")) {
            LabeledContent {
                Button(L("Выбрать папку…")) { selectFolder() }
            } label: {
                Text(L("Папка для аудио"))
                if let location {
                    Text(location.directory.path).textSelection(.enabled)
                } else {
                    Text(L("Хранить записи на Mac"))
                }
            }
            if location?.available == false {
                SettingsWarning(L("Диск недоступен. Новые записи остаются на Mac."))
            }
            if let problem = model.storageProblem {
                SettingsWarning(problem)
            }
            Picker(L("Хранить аудио после полной готовности"), selection: Binding(get: { days }, set: { value in
                model.perform {
                    try model.library.setRetentionDays(value)
                    days = value
                    model.removeExpiredAudio()
                }
            })) {
                ForEach(AudioRetention.choices, id: \.self) { count in
                    Text(count == 0 ? L("Бессрочно") : L("%@ дн.", count)).tag(count)
                }
            }
            if location != nil {
                HStack {
                    Button(L("Не переносить новые записи")) {
                        model.perform {
                            try model.library.setAudioStorage(nil)
                            location = nil
                        }
                    }
                    Button(L("Повторить перенос")) { model.transferAudio(retry: true) }
                }
            }
        }
            .task {
                model.perform {
                    location = try model.library.audioStorage()
                    days = try model.library.retentionDays()
                }
            }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            model.perform {
                let selected = try AudioStorageLocation(directory: url)
                try model.library.setAudioStorage(selected)
                location = selected
                model.transferAudio(retry: true)
            }
        }
    }
}
