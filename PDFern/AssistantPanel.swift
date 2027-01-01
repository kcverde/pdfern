import SwiftUI
import UniformTypeIdentifiers

struct AssistantPanel: View {
    @Bindable var editor: Editor
    let saveAs: () -> Void
    var editFields: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: title, close: editor.closeInspector)
            switch editor.inspector {
            case .redact: RedactionPanel(editor: editor)
            case .markup: MarkupPanel(editor: editor)
            case .setup: ProfileChooser(editor: editor, editFields: editFields)
            case .review: ReviewPanel(saveAs: saveAs, editor: editor)
            case .learn: ProfileUpdates(editor: editor)
            case .sign: SigningPanel(editor: editor)
            case nil: EmptyView()
            }
        }
        .background(.background)
        .onExitCommand(perform: editor.escapeInspector)

    }

    private var title: String {
        switch editor.inspector {
        case .redact: "Redact · Evaluation"
        case .markup: "Markup"
        case .setup: "Autofill"
        case .review: "Review Answers"
        case .learn: "Profile Updates"
        case .sign: "Sign Document"
        case nil: ""
        }
    }
}

private struct ReferenceButton: View {
    let title: String
    @Binding var files: [ReferenceFile]
    @Binding var busy: Bool
    @State private var failure = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        Button {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.pdf, .png, .jpeg, .tiff, .heic]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            busy = true
            task = Task {
                defer { busy = false }
                do {
                    let file = try await ReferenceFile.read(url)
                    try Task.checkCancellation()
                    files.append(file)
                } catch { if !Task.isCancelled { failure = true } }
            }
        } label: {
            Label(busy ? "Reading…" : title, systemImage: "paperclip")
        }
        .disabled(busy)
        .onDisappear { task?.cancel() }
        .alert("Couldn’t read this reference", isPresented: $failure) {
            Button("OK") {}
        } message: {
            Text("Use an unprotected PDF up to 50 pages or a readable image, up to 30 MB.")
        }
    }
}

private struct ProfileChooser: View {
    @Bindable var editor: Editor
    let editFields: (() -> Void)?
    @State private var sessionExpanded = false
    @State private var editing: Profile?
    @State private var busy = false
    @State private var processing = false
    private var profile: Profile? { editor.vault.profile(editor.autofillSetup.selectedProfileID) }

    var body: some View {
        let setup = editor.autofillSetup
        let references = setup.selectedReferenceIDs
        let session = setup.sessionFiles
        let note = setup.oneOffNote
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if editor.review != nil {
                    Button("Back to Review", systemImage: "chevron.backward") { editor.openInspector(.review) }
                        .disabled(processing || busy)
                }
                AutofillGuide(editor: editor, editFields: editFields).disabled(processing || busy)
                if editor.vault.profiles.isEmpty {
                    Text("Create a profile with your details to get started. Profiles stay on this Mac.")
                        .font(.callout)
                } else {
                    Picker("Profile", selection: Binding(
                        get: { editor.autofillSetup.selectedProfileID },
                        set: { editor.selectAutofillProfile(editor.vault.profile($0)) }
                    )) {
                        Text("Choose a profile…").tag(nil as UUID?)
                        ForEach(editor.vault.profiles) { person in Text(person.name).tag(Optional(person.id)) }
                    }.disabled(busy || processing)
                }
                HStack {
                    Button("New Profile…") { editing = Profile() }
                    if let profile { Button("Edit Profile…") { editing = profile } }
                }.disabled(busy || processing)
                if let profile {
                    Divider()
                    if !profile.references.isEmpty {
                        Text("Profile references").font(.headline)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(profile.references) { ref in
                                Toggle(ref.name, isOn: Binding(
                                    get: { editor.autofillSetup.selectedReferenceIDs.contains(ref.id) },
                                    set: { include in
                                        if include {
                                            editor.autofillSetup.selectedReferenceIDs.insert(ref.id)
                                        } else {
                                            editor.autofillSetup.selectedReferenceIDs.remove(ref.id)
                                        }
                                    }
                                ))
                            }
                        }.toggleStyle(.checkbox).disabled(processing || busy)
                    }
                    DisclosureGroup("Session files & one-off notes", isExpanded: $sessionExpanded) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(session) { file in
                                HStack {
                                    Text(file.name).lineLimit(1)
                                    Spacer()
                                    Button("Remove", systemImage: "xmark") {
                                        editor.autofillSetup.sessionFiles.removeAll { $0.id == file.id }
                                    }
                                    .labelStyle(.iconOnly)
                                }
                            }
                            ReferenceButton(
                                title: "Add for This Session…", files: $editor.autofillSetup.sessionFiles,
                                busy: $busy)
                            Text("Only accepted values from session files are saved in this draft.").font(
                                .caption
                            )
                            .foregroundStyle(.secondary)
                            TextField(
                                "One-off facts, e.g. My plate is ABC 123.",
                                text: $editor.autofillSetup.oneOffNote, axis: .vertical
                            ).lineLimit(2...5)
                        }.padding(.top, 8)
                    }.disabled(processing || busy)
                    let count = references.count + session.count
                    if count > 0 {
                        let files = count == 1 ? "1 supporting file" : "\(count) supporting files"
                        Text(note.isEmpty ? files : files + " · one-off note included")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if !note.isEmpty {
                        Text("One-off note included").font(.callout).foregroundStyle(.secondary)
                    }
                    if editor.review != nil {
                        Text("Running Autofill again replaces previous automatic answers. Manual entries stay.")
                            .foregroundStyle(.secondary)
                    }
                    if editor.draft?.signatures?.isEmpty == false {
                        Text("Autofill will remove the signature for fresh approval.").foregroundStyle(.orange)
                    }
                    AutofillControls(
                        editor: editor, profile: profile, references: references, session: session, note: note,
                        processing: $processing
                    )
                    .disabled(busy)
                }
                TodayActions(editor: editor).disabled(processing || busy)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .onAppear { sessionExpanded = !session.isEmpty || !note.isEmpty }
        .onChange(of: profile?.revision) { editor.selectAutofillProfile(profile) }
        .sheet(item: $editing) { item in
            ProfileSheet(vault: editor.vault, profile: item, creating: editor.vault.profile(item.id) == nil) {
                id in
                editor.selectAutofillProfile(editor.vault.profile(id))
            }
        }
    }
}

private struct ProfileSheet: View {
    let vault: ProfileVault
    @State var profile: Profile
    let creating: Bool
    let saved: (UUID?) -> Void
    @State private var busy = false
    @State private var noteAttributes = Set<Attribute>()
    @State private var referenceAttributes = Set<Attribute>()
    @State private var deleting = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    private var recognition: String {
        let recognized = noteAttributes.union(referenceAttributes)
        let matches = Attribute.allCases.filter { recognized.contains($0) }
        return matches.isEmpty
            ? "No structured facts recognized yet. Use “Label: value” lines or AI matching."
            : "Recognized locally: " + matches.map(\.rawValue).joined(separator: ", ")
    }

    private nonisolated static func attributes(notes: String = "", references: [ReferenceFile] = []) async
        -> Set<Attribute>
    {
        let facts = LocalFacts.collect(
            Profile(name: "", notes: notes), references: references, session: [], note: "")
        return Set(facts.keys)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(creating ? "New profile" : "Edit profile").font(.title2.bold())
            TextField("Profile name", text: $profile.name)
            Text("Notes").font(.headline)
            Text(
                "For example, “I’m Maya Chen, born 03/18/1991.” Paste notes or use one fact per line, such as “City: Portland”."
            )
            .foregroundStyle(.secondary).font(.callout)
            TextEditor(text: $profile.notes).accessibilityLabel("Profile notes").font(.body).frame(height: 150)
                .border(.quaternary)
            Text(recognition).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .task(id: profile.notes) {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    let attributes = await Self.attributes(notes: profile.notes)
                    if !Task.isCancelled { noteAttributes = attributes }
                }
                .task(id: profile.references.map(\.id)) {
                    let attributes = await Self.attributes(references: profile.references)
                    if !Task.isCancelled { referenceAttributes = attributes }
                }
            Text("References").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Reference text is extracted on this Mac and encrypted with your notes.").font(.caption)
            ReferenceButton(title: "Attach PDF or Image…", files: $profile.references, busy: $busy)
            if !profile.references.isEmpty || !profile.signatures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(profile.references) { ref in
                            DisclosureGroup(ref.name) {
                                ForEach(ref.pages.indices, id: \.self) { i in
                                    Text("Page \(i+1)").bold()
                                    Text(ref.pages[i].text).textSelection(.enabled).frame(
                                        maxWidth: .infinity, alignment: .leading)
                                }
                                Button("Remove Reference") { profile.references.removeAll { $0.id == ref.id } }
                            }
                        }
                        if !profile.signatures.isEmpty {
                            Text("Saved signatures").font(.headline).accessibilityAddTraits(.isHeader)
                        }
                        ForEach(profile.signatures) { art in
                            HStack {
                                SignatureThumbnail(art: art).frame(width: 128, height: 32)
                                Text(art.signer)
                                Spacer()
                                Button("Remove") { profile.signatures.removeAll { $0.id == art.id } }
                            }
                        }
                    }
                }.frame(maxHeight: 120)
            }
            if let issue { Text(issue).foregroundStyle(.red) }
            HStack {
                if !creating {
                    Button("Delete Profile…", role: .destructive) { deleting = true }
                        .confirmationDialog(
                            "Delete this profile, references and saved signatures?", isPresented: $deleting
                        ) {
                            Button("Delete Profile", role: .destructive) {
                                do {
                                    try vault.delete(profile)
                                    saved(nil)
                                    dismiss()
                                } catch { issue = error.localizedDescription }
                            }
                        } message: {
                            Text("Existing document drafts keep their own review history.")
                        }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Profile") {
                    do {
                        let item = try vault.save(profile, creating: creating)
                        saved(item.id)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(
                    profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
        }.padding(22).frame(width: 490)
    }
}

extension ColorScheme {
    fileprivate var reviewWarning: Color {
        self == .dark
            ? Color(red: 1, green: 202 / 255, blue: 121 / 255)
            : Color(red: 153 / 255, green: 87 / 255, blue: 8 / 255)
    }

    fileprivate var suggestedAnswer: Color {
        self == .dark
            ? Color(red: 166 / 255, green: 190 / 255, blue: 1)
            : Color(red: 50 / 255, green: 91 / 255, blue: 203 / 255)
    }
}

private struct ReviewPanel: View {
    let saveAs: () -> Void
    @Bindable var editor: Editor
    @Environment(\.colorScheme) private var scheme
    @State private var showResolved = false

    private func rows(_ items: [ReviewItem], answers: Answers) -> some View {
        ForEach(items) { item in
            AnswerRow(
                editor: editor, item: item,
                answer: editor.proposal(item.id) ?? item.value(in: answers)
            ).id(item.id)
            Divider()
        }
    }

    var body: some View {
        GeometryReader { proxy in
            content(compact: proxy.size.height < 420)
        }
    }

    @ViewBuilder private func content(compact: Bool) -> some View {
        if let review = editor.review, let answers = editor.draft?.answers {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(review.name, systemImage: "person.circle").fontWeight(.semibold)
                        .lineLimit(2).truncationMode(.middle).help(review.name)
                    Spacer()
                    Button("Run Autofill Again…") { editor.openInspector(.setup) }
                }
                let ready = review.ready
                let exceptions = review.exceptions
                let resolved = review.items.count - ready.count - exceptions.count
                let complete = resolved == review.items.count
                let overview = VStack(alignment: .leading, spacing: 10) {
                    summary(review, exceptionCount: exceptions.count, readyCount: ready.count)
                }
                HStack {
                    Text(review.engine ?? "Basic matching").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if !complete {
                        Button("Previous unanswered field", systemImage: "chevron.up") { editor.stepReview(-1) }
                            .keyboardShortcut(.upArrow, modifiers: [.command, .control])
                            .labelStyle(.iconOnly).help("Previous unanswered field (⌃⌘↑)")
                        Button("Next unanswered field", systemImage: "chevron.down") { editor.stepReview(1) }
                            .keyboardShortcut(.downArrow, modifiers: [.command, .control])
                            .labelStyle(.iconOnly).help("Next unanswered field (⌃⌘↓)")
                    }
                }
                if !compact { overview }
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if compact { overview.id(review.profileID) }
                            TodayActions(editor: editor)
                            rows(exceptions, answers: answers)
                            if !ready.isEmpty {
                                Text(editor.reviewIsCurrent ? "Ready" : "Previous suggestions")
                                    .font(.headline).accessibilityAddTraits(.isHeader)
                                rows(ready, answers: answers)
                            }
                            if resolved > 0 {
                                DisclosureGroup(isExpanded: $showResolved) {
                                    let confirmed = review.items.filter(\.confirmed).count
                                    Text("\(confirmed) confirmed · \(resolved-confirmed) left blank")
                                        .font(.callout).foregroundStyle(.secondary)
                                    rows(review.items.filter { $0.confirmed || $0.skipped }, answers: answers)
                                } label: {
                                    Text("Resolved (\(resolved))").fontWeight(.medium)
                                }
                            }
                        }.padding(.horizontal, 14)
                    }.padding(.horizontal, -14)
                    .onChange(of: complete, initial: true) {
                        showResolved = complete
                        if compact && complete { proxy.scrollTo(review.profileID, anchor: .top) }
                    }.onChange(of: editor.reviewIsCurrent) {
                        if compact && !editor.reviewIsCurrent { proxy.scrollTo(review.profileID, anchor: .top) }
                    }.onChange(of: editor.selectedReviewID, initial: true) {
                        if let id = editor.selectedReviewID {
                            if !showResolved && !review.pending.contains(where: { $0.id == id }) {
                                showResolved = true
                                Task {
                                    await Task.yield()
                                    guard editor.selectedReviewID == id, showResolved else { return }
                                    proxy.scrollTo(id, anchor: .top)
                                }
                            } else {
                                proxy.scrollTo(id, anchor: .top)
                            }
                        }
                    }
                }
                if !ready.isEmpty && editor.reviewIsCurrent {
                    Button(
                        ready.count == 1
                            ? "Accept 1 Ready Answer" : "Accept \(ready.count) Ready Answers"
                    ) {
                        do { try editor.acceptReady() } catch { editor.message = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                }
                if complete {
                    HStack {
                        Button("Sign…") { editor.openInspector(.sign) }
                        Button("Save PDF Copy…", action: saveAs)
                            .disabled(editor.hasRedactions || editor.exporting || editor.overflow)
                    }
                }
            }.padding(14)
        } else {
            Button("Choose Profile…") { editor.openInspector(.setup) }.padding()
        }
    }

    @ViewBuilder private func summary(_ review: Review, exceptionCount: Int, readyCount: Int) -> some View {
        let complete = exceptionCount + readyCount == 0
        if let message = editor.learningConfirmation {
            Label(message, systemImage: "checkmark.circle")
        }
        if !editor.reviewIsCurrent && !complete {
            if editor.vault.profile(review.profileID) != nil {
                VStack(alignment: .leading) {
                    Label("Profile changed. Refresh to match locally without session files or instructions.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(scheme.reviewWarning)
                    Button("Refresh Autofill") {
                        do { try editor.refreshAutofill() } catch { editor.message = error.localizedDescription }
                    }.disabled(!editor.canStartMatching)
                }
            } else {
                Text("Profile unavailable. Choose another profile to run Autofill.").foregroundStyle(
                    scheme.reviewWarning)
            }
        }
        VStack(alignment: .leading, spacing: 3) {
            if complete {
                Text(review.items.count == 1 ? "1 answer reviewed" : "All \(review.items.count) answers reviewed")
            } else {
                let attention = exceptionCount + (editor.reviewIsCurrent ? 0 : readyCount)
                if attention > 0 {
                    Text(attention == 1 ? "1 answer needs your attention" : "\(attention) answers need your attention")
                }
                if editor.reviewIsCurrent && readyCount > 0 {
                    Text(readyCount == 1 ? "1 suggestion ready to accept" : "\(readyCount) suggestions ready to accept")
                        .font(attention == 0 ? .headline : .callout)
                }
            }
        }.font(.headline).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        if editor.hasProvisionalPreviews {
            Text("Suggestions with a dashed underline stay out of your PDF until you accept them.")
                .font(.callout).foregroundStyle(scheme.suggestedAnswer)
                .fixedSize(horizontal: false, vertical: true)
        }
        if complete {
            if !editor.learningItems.isEmpty {
                Button("Review Profile Updates…") { editor.inspector = .learn }
            }
            if editor.requiredBlanks > 0 {
                Label("Required fields left blank: \(editor.requiredBlanks). Complete them before signing or export a draft.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(scheme.reviewWarning)
            }
        }
    }
}

private struct AnswerRow: View {
    @Bindable var editor: Editor
    let item: ReviewItem
    let answer: String
    @State private var input = ""
    @Environment(\.colorScheme) private var scheme

    @FocusState private var focused: Bool
    @State private var editingSource: UUID?

    private var status: (symbol: String, color: Color) {
        switch item.state {
        case .conflict: return ("exclamationmark.triangle", scheme.reviewWarning)
        case .missing: return ("circle.dashed", .secondary)
        case .skipped: return ("minus.circle", .secondary)
        case .ready: return ("circle", scheme.suggestedAnswer)
        case .confirmed:
            let green = scheme == .dark
                ? Color(red: 113 / 255, green: 212 / 255, blue: 184 / 255)
                : Color(red: 25 / 255, green: 121 / 255, blue: 92 / 255)
            return ("checkmark.circle.fill", green)
        }
    }

    private var value: String { item.formatted(input) }
    private var matchingSource: Evidence? {
        guard editor.reviewIsCurrent, let editingSource else { return nil }
        return item.candidates.first { $0.id == editingSource && item.matches(input, answer: $0.value) }
    }

    private var canConfirm: Bool {
        if item.confirmed && item.matches(input, answer: answer) {
            guard let source = matchingSource, source.id != item.chosen else { return false }
        }
        return !value.isEmpty && editor.fits(value, item)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                if editor.selectedReviewID == item.id {
                    editor.selectedReviewID = nil
                } else {
                    editor.locate(item)
                }
            } label: {
                HStack {
                    Image(systemName: editor.selectedReviewID == item.id ? "chevron.down" : "chevron.right")
                        .font(.caption).accessibilityHidden(true)
                    Text(item.label).fontWeight(.medium)
                    Spacer()
                    Label(item.state.rawValue, systemImage: status.symbol).font(.caption)
                        .foregroundStyle(status.color)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("\(item.label), page \(item.page+1)" + (item.required ? ", required" : ""))
                .accessibilityValue(item.state.rawValue)
                .accessibilityAddTraits(editor.selectedReviewID == item.id ? .isSelected : [])
                .accessibilityHint("Show or hide the answer and its sources")
            if !answer.isEmpty {
                Text(verbatim: answer)
                    .foregroundStyle(item.previewValue != nil ? scheme.suggestedAnswer : .primary)
                    .textSelection(.enabled)
            }
            if editor.selectedReviewID == item.id {
                Text("Page \(item.page+1)" + (item.required ? " · Required" : "")).font(.caption)
                if let format = item.dateFormat { Text("Requested format · \(format)").font(.caption) }
                if item.state == .conflict {
                    Text(item.conflictReason).font(.callout)
                }
                ForEach(item.candidates) { fact in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: fact.source).font(.caption).foregroundStyle(.secondary)
                        if let model = fact.model {
                            Label(model, systemImage: "sparkles").font(.caption)
                        }
                        let fits = editor.fits(fact.value, item)
                        let showActions = !fits || item.candidates.count > 1 || item.previewValue == nil || input != fact.value
                        if !showActions || fact.excerpt != fact.value {
                            Text(verbatim: fact.excerpt).textSelection(.enabled).font(.callout)
                        }
                        if showActions {
                            Text(verbatim: fact.value).fontWeight(.medium)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            if !fits {
                                Label("Too long for this field — edit below to shorten", systemImage: "exclamationmark.triangle")
                                    .font(.callout).foregroundStyle(scheme.reviewWarning)
                            }
                            HStack {
                                if fits {
                                    let selected = item.chosen == fact.id
                                    Button(selected ? "Selected" : "Use This Answer") {
                                        resolve(.source(fact.id))
                                    }.accessibilityLabel(selected ? "Selected · \(fact.value)" : "Use \(fact.value)")
                                }
                                Button("Edit") {
                                    editingSource = fact.id
                                    input = fact.value
                                    focused = true
                                }.accessibilityLabel("Edit \(fact.value)")
                            }.disabled(!editor.reviewIsCurrent)
                        }
                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(
                        .quaternary, in: RoundedRectangle(cornerRadius: 7))
                }
                TextField("Enter answer", text: $input)
                    .accessibilityLabel("Answer for \(item.label)")
                    .focused($focused)
                    .task {
                        await Task.yield()
                        if !Task.isCancelled && item.state == .missing && editor.selectedReviewID == item.id {
                            focused = true
                        }
                    }
                    .onChange(of: editor.reviewIsCurrent) { editingSource = nil }
                    .onExitCommand { editor.escapeInspector() }
                    .onSubmit { if canConfirm { confirmInput() } }
                    .onChange(of: answer, initial: true) {
                        editingSource = nil
                        input = answer
                    }
                if !value.isEmpty && !editor.fits(value, item) {
                    Label("Shorten your answer to fit this field.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(scheme.reviewWarning)
                }
                HStack {
                    Button("Confirm") { confirmInput() }.buttonStyle(.borderedProminent).disabled(!canConfirm)
                    Button(item.required ? "Skip for Draft" : "Leave Blank") { resolve(.skip) }
                }
            }
        }
    }
    private func confirmInput() {
        if let fact = matchingSource {
            resolve(.source(fact.id))
        } else {
            resolve(.manual(input))
        }
    }

    private func resolve(_ choice: Editor.Resolution) {
        do { try editor.resolve(item.id, choice) } catch { editor.message = error.localizedDescription }
    }
}

private struct ProfileUpdates: View {
    @Bindable var editor: Editor
    @State private var approved = Set<Editor.LearningApproval>()
    var body: some View {
        let items = editor.learningItems
        let available = Set(items.map(\.approval))
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Append only the checked facts to \(editor.review?.name ?? "this profile"). Existing notes stay unchanged. Unchecked updates will be skipped."
            )
            if available.isEmpty {
                Text(CopyError.staleLearning.localizedDescription)
            } else if available.count > 1 {
                let all = available == approved
                Button(all ? "Deselect All" : "Select All") { approved = all ? [] : available }
            }
            ScrollView {
                ForEach(items) { update in
                    let item = update.field
                    VStack(alignment: .leading) {
                        Toggle(
                            item.label,
                            isOn: Binding(
                                get: { approved.contains(update.approval) },
                                set: { yes in
                                    if yes { approved.insert(update.approval) } else { approved.remove(update.approval) }
                                }))
                        let old = item.candidates.filter { !$0.temporary && $0.id != item.chosen }
                            .map { "\($0.value) (\($0.source))" }
                        Text("Previous · " + (old.isEmpty ? "No entry" : old.joined(separator: ", ")))
                            .foregroundStyle(.secondary)
                        Text("New · " + update.approval.value).fontWeight(.medium)
                        Text(
                            "From page \(item.page+1) · "
                                + (item.candidates.first { $0.id == item.chosen }?.source ?? "Manual entry")
                        ).font(.caption)
                        Divider()
                    }
                }
            }
            Button("Append Selected Facts") {
                do { try editor.learn(approved) } catch {
                    if error as? CopyError == .staleLearning { approved.removeAll() }
                    editor.message = error.localizedDescription
                }
            }.buttonStyle(.borderedProminent).disabled(approved.isEmpty || !approved.isSubset(of: available))
            Button("Skip") { editor.inspector = .review }
        }.padding(16)
        .onChange(of: available) { approved.removeAll() }
    }
}

struct TodayActions: View {
    let editor: Editor
    var body: some View {
        ForEach(editor.todayTargets) { target in
            VStack(alignment: .leading, spacing: 4) {
                Text("Date · Page \(target.page+1)").font(.caption).foregroundStyle(.secondary)
                Button(
                    "Use today’s date · \(FormDate.today(Date(),mask:target.format))", systemImage: "calendar"
                ) {
                    do { try editor.useToday(target) } catch { editor.message = error.localizedDescription }
                }
                if editor.draft?.signatures?.isEmpty == false {
                    Text("Changing the document removes prior signature approval.").font(.caption)
                }
                Divider()
            }
        }
    }
}
