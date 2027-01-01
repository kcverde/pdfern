import SwiftUI

struct AutofillGuide: View {
    let editor: Editor
    let editFields: (() -> Void)?

    var body: some View {
        let count = editor.detectedFieldCount
        VStack(alignment: .leading, spacing: 8) {
            Label(
                count == 0
                    ? (editor.scans?.running == true ? "Looking for fields" : "No eligible fields found")
                    : (count == 1 ? "1 text field found" : "\(count) text fields found"),
                systemImage: "list.bullet.rectangle"
            )
            .font(.headline)
            if let scans = editor.scans, !scans.ready {
                if scans.running {
                    ProgressView(value: Double(scans.count - scans.pending), total: Double(max(1, scans.count)))
                        .accessibilityLabel("Finding form fields")
                    Text("Checked \(scans.count-scans.pending) of \(scans.count) pages")
                        .monospacedDigit()
                    if count > 0 && editor.review == nil {
                        Text("You can start now. Run Autofill again later to include newly detected fields.")
                    }
                } else {
                    Text("Recognition is incomplete. Some fields may be missing.")
                    Button("Resume Recognition") { scans.start(language: scans.language) }
                }
            } else if count == 0 {
                Text("Add a box and choose its role, or use Fill to place text anywhere.")
            } else {
                Text("Suggestions cover supported empty fields. You choose which answers to keep.")
            }
            if count == 0 && editor.scans?.running != true {
                Button("Switch to Fill") {
                    editor.inspector = nil
                    if !editor.showing { editor.toggle() }
                }
            }
            if let editFields, let scans = editor.scans, scans.pages[scans.visible] != nil {
                Button("Add or Adjust Fields…", systemImage: "slider.horizontal.3", action: editFields)
                    .help("Edit detected boxes on the current page")
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}

extension Editor {
    var editingLabel: String { fieldLabel(includePage: true) }
    var shortEditingLabel: String { fieldLabel(includePage: false) }

    private func fieldLabel(includePage: Bool) -> String {
        let label: String
        switch target {
        case .field(let name):
            guard let field = editingField else { return name }
            let title = review?.items.first(where: { $0.id == name })?.label ?? field.hint ?? name
            label = title + (includePage ? ", page \(field.page + 1)" : "") + (field.required ? ", required" : "")
        case .text(let id):
            label = review?.items.first(where: { $0.overlay == id })?.label
                ?? "Text on page \(currentPageIndex+1)"
        case nil: return "Answer"
        }
        return editingSuggestion ? "Suggestion · " + label : label
    }

    var canStartMatching: Bool {
        detectedFieldCount > 0 && (scans?.running != true || review == nil)
    }

    func stepReview(_ direction: Int) {
        guard let review else { return }
        let items = review.exceptions + review.ready
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == selectedReviewID } ?? (direction > 0 ? -1 : 0)
        locate(items[(index + direction + items.count) % items.count])
    }

    func announce(_ message: String) {
        guard let window = view.window, window.isKeyWindow else { return }
        NSAccessibility.post(
            element: window, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
