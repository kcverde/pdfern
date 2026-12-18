import SwiftUI
import UniformTypeIdentifiers

struct AssistantPanel: View {
    @Bindable var editor: Editor
    var editFields: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Close", systemImage: "xmark.circle.fill", action: editor.closeInspector)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).accessibilityLabel("Close \(title)")
                    .help("Close \(title) (Esc)")
            }.padding(16)
            Divider()
            switch editor.inspector {
            case .redact: RedactionPanel(editor: editor)
            case .markup: MarkupPanel(editor: editor)
            case .setup: ProfileChooser(editor: editor, editFields: editFields)
            case .review: ReviewPanel(editor: editor)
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
        case .review: "Review answers"
        case .learn: "Profile updates"
        case .sign: "Sign document"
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
                        set: { editor.autofillSetup.select(editor.vault.profile($0)) }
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
                    .id(profile.id).disabled(busy)
                }
                TodayActions(editor: editor).disabled(processing || busy)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .onAppear { sessionExpanded = !session.isEmpty || !note.isEmpty }
        .onChange(of: profile?.revision) { editor.autofillSetup.select(profile) }
        .sheet(item: $editing) { item in
            ProfileSheet(vault: editor.vault, profile: item, creating: editor.vault.profile(item.id) == nil) {
                id in
                editor.autofillSetup.select(editor.vault.profile(id))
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
    @Bindable var editor: Editor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let review = editor.review, let answers = editor.draft?.answers {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(review.name, systemImage: "person.circle").fontWeight(.semibold)
                    Spacer()
                    Button("Run Autofill Again…") { editor.openInspector(.setup) }
                }
                Text(review.engine ?? "Basic matching").font(.caption).foregroundStyle(.secondary)
                if !editor.reviewIsCurrent && !review.pending.isEmpty {
                    Text("Profile changed. Refresh Autofill before using these sources.").foregroundStyle(
                        scheme.reviewWarning)
                }
                let missing = review.items.filter { $0.state == .missing }.count
                let confirmed = review.items.filter(\.confirmed).count
                Text(
                    "\(review.ready.count) ready · \(review.exceptions.count - missing) to review · \(missing) missing"
                )
                let resolved = review.items.count - review.pending.count
                ProgressView(value: Double(resolved), total: Double(max(1, review.items.count)))
                    .accessibilityLabel("Answers reviewed")
                    .accessibilityValue("\(resolved) of \(review.items.count)")
                HStack {
                    Text("\(confirmed) confirmed · \(resolved-confirmed) skipped").foregroundStyle(.secondary)
                    Spacer()
                    if !review.pending.isEmpty {
                        Button("Previous unanswered field", systemImage: "chevron.up") { editor.stepReview(-1) }
                            .keyboardShortcut(.upArrow, modifiers: [.command, .control])
                            .labelStyle(.iconOnly).help("Previous unanswered field (⌃⌘↑)")
                        Button("Next unanswered field", systemImage: "chevron.down") { editor.stepReview(1) }
                            .keyboardShortcut(.downArrow, modifiers: [.command, .control])
                            .labelStyle(.iconOnly).help("Next unanswered field (⌃⌘↓)")
                    }
                }.font(.callout)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            TodayActions(editor: editor)
                            ForEach(
                                review.exceptions + review.ready
                                    + review.items.filter { $0.confirmed || $0.skipped }
                            ) { item in
                                AnswerRow(
                                    editor: editor, item: item,
                                    answer: editor.proposal(item.id) ?? item.value(in: answers)
                                ).id(item.id)
                                Divider()
                            }
                        }
                    }.onChange(of: editor.selectedReviewID) {
                        if let id = editor.selectedReviewID { proxy.scrollTo(id, anchor: .top) }
                    }
                }
                if !review.ready.isEmpty {
                    Button(
                        review.ready.count == 1
                            ? "Accept 1 Ready Answer" : "Accept \(review.ready.count) Ready Answers"
                    ) {
                        do { try editor.acceptReady() } catch { editor.message = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(!editor.reviewIsCurrent)
                }
                if review.pending.isEmpty {
                    if !editor.learningItems.isEmpty {
                        Button("Review Profile Updates…") { editor.inspector = .learn }
                    }
                    Button("Sign…") { editor.openInspector(.sign) }
                }
            }.padding(14)
        } else {
            Button("Choose Profile…") { editor.openInspector(.setup) }.padding()
            Spacer()
        }
    }
}

private struct AnswerRow: View {
    @Bindable var editor: Editor
    let item: ReviewItem
    let answer: String
    @State private var input = ""
    @Environment(\.colorScheme) private var scheme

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
                    Text(item.state.rawValue).font(.caption).foregroundStyle(
                        item.state == .conflict ? scheme.reviewWarning : .secondary)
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
                    if item.attribute == .birth,
                        item.candidates.contains(where: { first in
                            item.candidates.contains {
                                $0.source == first.source && $0.excerpt == first.excerpt
                                    && $0.value != first.value
                            }
                        })
                    {
                        Text("The day and month could be reversed. Choose the correct date.").font(.callout)
                    } else {
                        Text(
                            item.manual ? "Confirm your edit." : "Check the sources and field before choosing."
                        )
                        .font(.callout)
                    }
                }
                ForEach(item.candidates) { fact in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: fact.source).font(.caption).foregroundStyle(.secondary)
                        if let model = fact.model {
                            Label(model, systemImage: "sparkles").font(.caption)
                        }
                        if item.attribute == .region && !fact.value.contains(where: \.isLetter) {
                            Text("Postal code only. Check whether a state is needed.").font(.caption)
                                .foregroundStyle(scheme.reviewWarning)
                        }
                        Text(fact.excerpt).textSelection(.enabled).font(.callout)
                        if item.candidates.count > 1 || item.previewValue == nil || input != fact.value {
                            Button(item.chosen == fact.id ? "Selected · \(fact.value)" : "Use \(fact.value)") {
                                resolve(.source(fact.id))
                            }.disabled(!editor.reviewIsCurrent)
                        }
                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(
                        .quaternary, in: RoundedRectangle(cornerRadius: 7))
                }
                TextField("Enter answer", text: $input).accessibilityLabel("Answer for \(item.label)").onSubmit
                {
                    if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        confirmInput()
                    }
                }
                .onChange(of: answer, initial: true) { input = answer }
                HStack {
                    Button("Confirm") { confirmInput() }.buttonStyle(.borderedProminent).disabled(
                        input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (!editor.reviewIsCurrent && input == item.previewValue))
                    Button(item.required ? "Skip for draft" : "Leave blank") { resolve(.skip) }
                }
            }
        }
    }
    private func confirmInput() {
        if let value = item.previewValue, input == value,
            let fact = item.candidates.first(where: { $0.value == value })
        {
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
    @State private var approved = Set<String>()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Append only the checked facts to \(editor.review?.name ?? "this profile"). Existing notes stay unchanged. Unchecked updates will be skipped."
            )
            ScrollView {
                ForEach(editor.learningItems) { item in
                    VStack(alignment: .leading) {
                        Toggle(
                            item.label,
                            isOn: Binding(
                                get: { approved.contains(item.id) },
                                set: { yes in
                                    if yes { approved.insert(item.id) } else { approved.remove(item.id) }
                                }))
                        let old = item.candidates.filter { $0.source.hasPrefix("Profile notes") }.map(\.value)
                        Text("Previous · " + (old.isEmpty ? "No entry" : old.joined(separator: ", ")))
                            .foregroundStyle(.secondary)
                        if let answers = editor.draft?.answers {
                            Text("New · " + item.value(in: answers)).fontWeight(.medium)
                        }
                        Text(
                            "From page \(item.page+1) · "
                                + (item.candidates.first { $0.id == item.chosen }?.source ?? "Manual entry")
                        ).font(.caption)
                        Divider()
                    }
                }
            }
            Button("Append Selected Facts") {
                do { try editor.learn(approved) } catch { editor.message = error.localizedDescription }
            }.buttonStyle(.borderedProminent).disabled(approved.isEmpty)
            Button("Skip") { editor.inspector = .review }
        }.padding(16)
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
