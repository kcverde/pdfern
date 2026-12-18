import SwiftUI

struct AutofillControls: View {
    let editor: Editor
    let profile: Profile
    let references: Set<UUID>
    let session: [ReferenceFile]
    let note: String
    @Binding var processing: Bool
    @Bindable private var cloud = CloudAccess.shared
    @State private var preferredProvider = AutofillSettings.preferredProvider
    @State private var expanded = false
    @State private var savedKey = false

    private var provider: Provider {
        if preferredProvider.cloud && !cloud.enabled {
            return AutofillRequest.deviceAvailable ? .device : .excerpts
        }
        if preferredProvider == .device && !AutofillRequest.deviceAvailable { return .excerpts }
        return preferredProvider
    }

    @State private var model = ""
    @State private var key = ""
    @State private var preview: Approval?
    @State private var task: Task<Void, Never>?
    @State private var status = ""
    @State private var current = UUID()

    private struct Approval: Identifiable {
        let plan: Editor.AutofillPlan
        let provider: Provider
        let model: String
        let key: String
        var id: UUID { plan.request.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            if !provider.cloud {
                HStack {
                    Text(provider == .device ? "Apple Intelligence · On this Mac" : "Basic matching · Local rules")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(expanded ? "Done" : "Options") { expanded.toggle() }.controlSize(.small)
                }
            }
            if expanded || provider.cloud {
                Picker("Match with", selection: Binding(get: { provider }, set: { preferredProvider = $0 })) {
                    if AutofillRequest.deviceAvailable { Text("Apple Intelligence").tag(Provider.device) }
                    Text("Basic matching").tag(Provider.excerpts)
                    if cloud.enabled {
                        ForEach(Provider.allCases.filter(\.cloud), id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }.disabled(processing)
                Toggle("Allow cloud requests in this app", isOn: $cloud.enabled)
                    .toggleStyle(.switch).controlSize(.small)
                if provider.cloud {
                    cloudOptions.disabled(processing)
                } else if !AutofillRequest.deviceAvailable {
                    Text("Apple Intelligence is unavailable on this Mac.").foregroundStyle(.secondary)
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            if processing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Matching fields…")
                    Button("Cancel", action: cancel)
                }
            } else {
                Button(provider.cloud ? "Review Request…" : "Suggest Answers", action: prepare)
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!editor.canStartMatching)
                if !editor.canStartMatching && editor.scans?.running == true {
                    Text("Waiting for field recognition to finish.").foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .onChange(of: processing) { if processing { editor.announce("Matching form fields") } }
        .onChange(of: status) { if !status.isEmpty { editor.announce(status) } }
        .onChange(of: preferredProvider) { AutofillSettings.preferredProvider = preferredProvider }
        .onChange(of: provider, initial: true) {
            cancel()
            key = ""
            model = AutofillSettings.model(for: provider)
            savedKey = provider.hasSavedKey
            status = ""
        }
        .onChange(of: profile.id) {
            cancel()
            key = ""
            status = ""
        }
        .onChange(of: profile.revision) {
            cancel()
            status = ""
        }
        .onChange(of: references) {
            cancel()
            status = ""
        }
        .onChange(of: session) {
            cancel()
            status = ""
        }
        .onChange(of: note) {
            cancel()
            status = ""
        }
        .onChange(of: editor.editVersion) { invalidateResult() }
        .onChange(of: editor.scans?.version) { invalidateResult() }
        .onDisappear {
            cancel()
            key = ""
        }
        .sheet(item: $preview) { approval in
            CloudPreview(request: approval.plan.request, provider: approval.provider, model: approval.model) {
                ids in
                guard preview?.id == approval.id, !processing, cloud.enabled else { return }
                preview = nil
                run(approval, including: ids)
            }
        }
    }

    private var cloudOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Model ID", text: Binding(get: { model }, set: {
                model = $0
                AutofillSettings.saveModel($0, for: provider)
            }))
            SecureField(savedKey ? "API key override (optional)" : "API key", text: $key)
            Text(savedKey ? "Saved key in Keychain" : "No saved key").foregroundStyle(.secondary)
            HStack {
                Button("Save in Keychain") { credentials(save: true) }.disabled(key.isEmpty)
                Button("Forget") { credentials(save: false) }.disabled(!savedKey)
            }.controlSize(.small)
            Text("Only approved lines and field labels will be sent. Provider charges and data policies apply.")
                .foregroundStyle(.secondary)
        }
    }

    private func credentials(save: Bool) {
        do {
            if save { try provider.saveKey(key) } else { try provider.forgetKey() }
            key = ""
            status = save ? "Key saved for \(provider.rawValue)." : "Saved key removed for \(provider.rawValue)."
        } catch { status = error.localizedDescription }
        savedKey = provider.hasSavedKey
    }

    private func prepare() {
        status = ""
        do {
            let plan = try editor.prepareAutofill(
                profile: profile, referenceIDs: references, session: session, note: note)
            if provider == .excerpts || plan.request.fields.isEmpty || plan.request.sources.isEmpty {
                try editor.applyAutofill(
                    plan.localResult(for: provider), matches: [], included: [], engine: nil)
                return
            }
            if provider.cloud {
                guard cloud.enabled else { throw AskError.offline }
                let secret = try key.isEmpty ? provider.credential() : key
                _ = try provider.request(
                    prompt: "", model: model, key: secret, instructions: AutofillRequest.cloudInstructions)
                preview = Approval(plan: plan, provider: provider, model: model, key: secret)
            } else {
                run(Approval(plan: plan, provider: .device, model: "", key: ""), including: plan.request.allIDs)
            }
        } catch AskError.invalid { status = "Enter a valid model ID." } catch {
            status = error.localizedDescription
        }
    }

    private func invalidateResult() {
        guard editor.inspector == .setup, processing || preview != nil else { return }
        cancel()
        status = AutofillError.changed.localizedDescription
    }

    private func cancel() {
        current = UUID()
        task?.cancel()
        task = nil
        processing = false
        preview = nil
    }

    private func run(_ approval: Approval, including ids: Set<Int>) {
        task?.cancel()
        let token = UUID()
        current = token
        processing = true
        task = Task {
            defer {
                if token == current {
                    task = nil
                    processing = false
                }
            }
            let plan = approval.plan
            do {
                try Task.checkCancellation()
                try editor.validateAutofill(plan)
                let matches: [FieldMatch]
                if approval.provider.cloud {
                    let result = try await cloud.complete(
                        provider: approval.provider, model: approval.model, key: approval.key,
                        instructions: AutofillRequest.cloudInstructions,
                        prompt: plan.request.prompt(including: ids))
                    matches = try AutofillRequest.decode(result)
                } else {
                    matches = try await plan.request.onDevice()
                }
                guard token == current, editor.inspector == .setup, !Task.isCancelled else { return }
                try editor.applyAutofill(
                    plan, matches: matches, included: ids, engine: approval.provider.rawValue)
            } catch {
                guard token == current, !Task.isCancelled else { return }
                if let issue = error as? AutofillError {
                    status = issue.localizedDescription
                } else if let issue = error as? CopyError {
                    status = issue.localizedDescription
                } else if let issue = error as? AskError {
                    status = issue.localizedDescription
                } else {
                    status = "AI matching failed. Try again or select Basic matching."
                }
            }
        }
    }
}

enum AutofillSettings {
    // New forms inherit the last choice without switching engines in other open windows.
    static var preferredProvider: Provider {
        get {
            UserDefaults.standard.string(forKey: "autofill.provider").flatMap(Provider.init(rawValue:))
                ?? (AutofillRequest.deviceAvailable ? .device : .excerpts)
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "autofill.provider") }
    }

    static func model(for provider: Provider, defaults: UserDefaults = .standard) -> String {
        guard provider.cloud else { return "" }
        return defaults.string(forKey: "autofill.model.\(provider.rawValue)") ?? ""
    }

    static func saveModel(_ model: String, for provider: Provider, defaults: UserDefaults = .standard) {
        guard provider.cloud else { return }
        defaults.set(model, forKey: "autofill.model.\(provider.rawValue)")
    }
}

extension Editor.AutofillPlan {
    func localResult(for provider: Provider) -> Self {
        guard provider != .excerpts, request.fields.isEmpty || request.sources.isEmpty else { return self }
        var result = review
        result.engine = request.fields.isEmpty
            ? "Basic matching · no AI-eligible fields" : "Basic matching · no source notes for AI"
        return Self(
            request: request, answers: answers, review: result, editVersion: editVersion,
            partialScan: partialScan, scanVersion: scanVersion, documentID: documentID)
    }
}

extension AutofillRequest {
    struct SourceGroup: Identifiable {
        let id: String
        var lines: [Source]
        var ids: Set<Int> { Set(lines.map(\.id)) }
    }

    var sourceGroups: [SourceGroup] {
        var groups: [SourceGroup] = []
        for line in sources {
            let end = line.label.range(of: " · line ", options: .backwards)?.lowerBound ?? line.label.endIndex
            let origin = String(line.label[..<end])
            if let index = groups.firstIndex(where: { $0.id == origin }) {
                groups[index].lines.append(line)
            } else {
                groups.append(SourceGroup(id: origin, lines: [line]))
            }
        }
        return groups
    }
}

private struct CloudPreview: View {
    let request: AutofillRequest
    let provider: Provider
    let model: String
    let send: (Set<Int>) -> Void
    @State private var included = Set<Int>()
    @State private var sent = false
    @Environment(\.dismiss) private var dismiss

    private func selection(_ id: Int) -> Binding<Bool> {
        Binding(
            get: { included.contains(id) },
            set: { selected in
                if selected { included.insert(id) } else { included.remove(id) }
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Autofill request").font(.title2.bold())
            Text("\(provider.rawValue) · \(model)")
            Text(
                "Choose the exact lines to send with the field labels. Unchecked lines stay on this Mac and can still be matched by local rules."
            )
            if request.partial {
                Text("Only part of this form or its sources fits the AI request.").foregroundStyle(.orange)
            }
            HStack {
                Text("\(included.count) of \(request.sources.count) lines selected")
                Spacer()
                Button("Select All") { included = request.allIDs }.disabled(included == request.allIDs)
                Button("Clear") { included.removeAll() }.disabled(included.isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(request.sourceGroups) { group in
                        Toggle(sources: group.lines.map { selection($0.id) }, isOn: \.self) {
                            Text(verbatim: group.id).font(.headline)
                            Text("\(included.intersection(group.ids).count) of \(group.lines.count)")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(group.lines) { source in
                            Toggle(isOn: selection(source.id)) {
                                VStack(alignment: .leading) {
                                    Text(verbatim: String(source.label.dropFirst(group.id.count + " · ".count)).capitalized)
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(verbatim: source.text).fixedSize(horizontal: false, vertical: true)
                                }
                            }.padding(.leading, 20)
                        }
                    }
                    Divider()
                    Text("Text sent to the provider").font(.headline)
                    Text(
                        verbatim: AutofillRequest.cloudInstructions + "\n\n"
                            + request.prompt(including: included)
                    )
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled).fixedSize(
                        horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send Once") {
                    guard !sent, !included.isEmpty, CloudAccess.shared.enabled else { return }
                    sent = true
                    send(included)
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(sent || included.isEmpty || !CloudAccess.shared.enabled)
            }
        }.padding(20).frame(width: 540, height: 540)
    }
}
