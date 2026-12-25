import AppKit
import SozvonCore
import SwiftUI

struct LibrarySettingsView: View {
    @ObservedObject var model: LibraryCallsModel
    let tab: SettingsTab
    let onPanelChange: () -> Void
    let onShowVoices: () -> Void
    @AppStorage(FloatingPanel.defaultsKey) private var panel = true
    @AppStorage(FloatingPanel.idleKey) private var panelWhileIdle = true
    @AppStorage(Sounds.key) private var sounds = true
    @AppStorage(SilenceAlerts.key) private var silenceAlerts = true
    @AppStorage(CallAutomation.remindConsentKey) private var remindConsent = false
    @State private var showVocabulary = false

    var body: some View {
        switch tab {
        case .general:
            Form {
                Section(L("Запись")) {
                    Toggle(isOn: $panel) {
                        Text(L("Плавающая панель"))
                        Text(L("Капсула под строкой меню, поверх всех окон"))
                    }
                    Toggle(isOn: $panelWhileIdle) {
                        Text(L("Показывать панель и без записи"))
                        Text(L("Капсула видна, даже когда запись не идёт"))
                    }.disabled(!panel)
                    Toggle(L("Напоминать сказать о записи"), isOn: $remindConsent)
                    Toggle(L("Предупреждать о тишине"), isOn: $silenceAlerts)
                    Toggle(L("Звук при старте и остановке записи"), isOn: $sounds)
                }
                PermissionsSection(appName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Sozvon")
                Section(L("Голоса")) {
                    LabeledContent(L("Голосовые эталоны")) {
                        Button(L("Голоса…"), action: onShowVoices)
                    }
                }
                LibraryAudioStorageView(model: model)
            }
            .formStyle(.grouped)
            .onChange(of: panel) { _, _ in onPanelChange() }
            .onChange(of: panelWhileIdle) { _, _ in onPanelChange() }
        case .recognition:
            Form {
                LibraryModelsView(model: model, onChange: onPanelChange)
                Section(L("Словарь")) {
                    LabeledContent(L("Термины и замены")) {
                        Button(L("Общий словарь")) { showVocabulary = true }
                    }
                }
            }
            .formStyle(.grouped)
            .sheet(isPresented: $showVocabulary) { LibraryVocabularySheet(model: model) }
        case .assistants:
            Form {
                LibraryCodexSettingsView(model: model)
                LibraryMCPView(mcp: model.mcp)
            }
            .formStyle(.grouped)
        case .about:
            AboutPane()
        }
    }
}
