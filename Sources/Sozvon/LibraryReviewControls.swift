import SozvonCore
import SwiftUI

struct LibraryReviewControls: View {
    let transcript: LibraryTranscript
    @ObservedObject var player: CallPlayer
    @Binding var selected: String?
    let correct: (SpeechCorrection, Set<Int>) -> Void

    var body: some View {
        let issues = transcript.review
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("Спорных мест: %@", issues.count)).font(.headline)
                    Spacer()
                    Button(selected == nil ? L("К спорному месту") : L("Пропустить")) { advance(issues) }
                }
                if let issue = issues.first(where: { $0.id == selected }) {
                    controls(issue)
                }
            }
            .onChange(of: issues) { old, new in
                guard let selected, let gone = old.first(where: { $0.id == selected }),
                      !new.contains(where: { $0.id == selected }) else { return }
                self.selected = new.first(where: { $0.start >= gone.start })?.id ?? new.first?.id
            }
        }
    }

    @ViewBuilder
    private func controls(_ issue: SpeechReview) -> some View {
        HStack {
            Text(issue.reason.title)
            Button(L("Слушать фрагмент")) {
                let start = max(0, issue.start - 2)
                player.play(range: start...max(start, min(player.duration, issue.end + 2)))
            }
            Spacer()
            if let word = issue.word, issue.reason == .echo {
                Button(L("Это эхо")) { correct(.echo(.confirmed), [word]) }
                Button(L("Это самостоятельный ответ")) { correct(.echo(.independent), [word]) }
            } else if let word = issue.word {
                Menu(L("Назначить говорящего")) {
                    ForEach(issue.candidates + transcript.speakers.filter { !issue.candidates.contains($0) }, id: \.self) { id in
                        Button(transcript.label(forSpeaker: id)) { correct(.speaker(id), [word]) }
                    }
                    Button(L("Я")) { correct(.speaker("me"), [word]) }
                }
            }
        }
        if !issue.candidates.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(issue.candidates, id: \.self) { speaker in
                    if let span = transcript.excerpt(for: speaker, outside: issue) {
                        Button(L("Слушать пример: %@", transcript.label(forSpeaker: speaker))) { player.play(range: span) }
                    } else {
                        Text(L("%@: подходящего примера нет.", transcript.label(forSpeaker: speaker)))
                            .foregroundStyle(.secondary)
                    }
                }
            }.controlSize(.small)
        }
    }

    private func advance(_ issues: [SpeechReview]) {
        if let selected, let index = issues.firstIndex(where: { $0.id == selected }), index + 1 < issues.count {
            self.selected = issues[index + 1].id
        } else {
            selected = issues.first?.id
        }
    }
}

private extension SpeechReview.Reason {
    var title: String {
        switch self {
        case .speaker: return L("Спорный говорящий")
        case .overlap: return L("Наложение голосов")
        case .unintelligible: return L("Неразборчиво")
        case .echo: return L("Возможное эхо")
        }
    }
}
