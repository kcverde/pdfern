import SwiftUI

struct AutofillControls: View {
    let editor: Editor
    let profile: Profile
    let references: Set<UUID>
    let session: [ReferenceFile]
    let note: String
    @Binding var processing: Bool
    @Bindable private var cloud = CloudAccess.shared
    @State private var provider: Provider = AutofillRequest.deviceAvailable ? .device : .excerpts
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
            Picker("Match with", selection: $provider) {
                if AutofillRequest.deviceAvailable { Text("Apple Intelligence").tag(Provider.device) }
                Text("Basic matching").tag(Provider.excerpts)
                if cloud.enabled {
                    ForEach(Provider.allCases.filter(\.cloud), id: \.self) { Text($0.rawValue).tag($0) }
                }
            }.disabled(processing)
            if provider == .device {
                Label("Runs on this Mac", systemImage: "lock").foregroundStyle(.secondary)
            } else if provider == .excerpts {
                Text(
                    AutofillRequest.deviceAvailable
                        ? "Uses local rules only."
                        : "Apple Intelligence is unavailable. Basic matching runs on this Mac without AI."
                ).foregroundStyle(.secondary)
            } else {
                TextField("Model ID", text: $model).disabled(processing)
                SecureField("API key or saved Ask key", text: $key).disabled(processing)
                Text("Only the excerpts you approve will be sent. Provider charges and data policies apply.")
                    .foregroundStyle(.secondary)
            }
            Toggle("Allow cloud requests in this app", isOn: $cloud.enabled).toggleStyle(.switch).controlSize(
                .small)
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
        .onChange(of: provider) {
            cancel()
            key = ""
            model = ""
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
        .onChange(of: cloud.enabled) {
            if !cloud.enabled && provider.cloud {
                cancel()
                provider = AutofillRequest.deviceAvailable ? .device : .excerpts
            }
        }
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

    private func prepare() {
        status = ""
        do {
            let plan = try editor.prepareAutofill(
                profile: profile, referenceIDs: references, session: session, note: note)
            if provider == .excerpts || plan.request.fields.isEmpty || plan.request.sources.isEmpty {
                try editor.applyAutofill(plan, matches: [], included: [], engine: nil)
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

private struct CloudPreview: View {
    let request: AutofillRequest
    let provider: Provider
    let model: String
    let send: (Set<Int>) -> Void
    @State private var included = Set<Int>()
    @State private var sent = false
    @Environment(\.dismiss) private var dismiss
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
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(request.sources) { source in
                        Toggle(
                            isOn: Binding(
                                get: { included.contains(source.id) },
                                set: { value in
                                    if value { included.insert(source.id) } else { included.remove(source.id) }
                                })
                        ) {
                            VStack(alignment: .leading) {
                                Text(verbatim: source.label).font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: source.text).fixedSize(horizontal: false, vertical: true)
                            }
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
                }.disabled(sent || included.isEmpty || !CloudAccess.shared.enabled)
            }
        }.padding(20).frame(width: 540, height: 540)
    }
}
