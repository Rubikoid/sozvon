// Small helpers for the Settings window's grouped forms: a status label and section footers.
// Everything else there is plain SwiftUI form controls.

import AppKit
import SwiftUI

// MARK: - Status

/// A row's state: a green check (or an orange warning) with secondary text, like System Settings.
struct SZSettingsStatus: View {
    let text: String
    var ok = true

    var body: some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Footers

/// A section footer paragraph, wrapping to the form's width.
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A section footer that reports a failure: orange, with a triangle.
struct SettingsWarning: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
