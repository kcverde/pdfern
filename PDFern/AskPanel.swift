import SwiftUI

struct AskPanel: View {
    let reader: Reader
    @State private var provider = Provider.excerpts
    @State private var model = ""
    @State private var key = ""
    @State private var showingCredentials = true
    @State private var question = ""
    @State private var action = ReadingRequest.Action.question
    @State private var useSelection = false
    @State private var range = ""
    private struct Approval: Identifiable {
        let request: ReadingRequest
        let key: String
        var id: UUID { request.id }
    }
    @State private var preview: Approval?
    @State private var result: ReadingAnswer?
    @State private var coverage = ""
    @State private var notice = ""
    @State private var task: Task<Void, Never>?
    @State private var generation = UUID()
    @Bindable private var cloud = CloudAccess.shared

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Ask PDF") { reader.panel = nil }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label(reader.url.lastPathComponent, systemImage: "doc")
                        .lineLimit(1).truncationMode(.middle).font(.callout).foregroundStyle(.secondary)
                        .help(reader.url.lastPathComponent)
                    Toggle("Allow cloud requests in this app", isOn: $cloud.enabled)
                        .toggleStyle(.switch).controlSize(.small)
                    Picker("Provider", selection: $provider) {
                        ForEach(Provider.allCases.filter { !$0.cloud || cloud.enabled }, id: \.self) {
                            Text($0.rawValue)
                        }
                    }
                    if provider.cloud {
                        DisclosureGroup("Model and API Key", isExpanded: $showingCredentials) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("Model ID", text: $model)
                                SecureField("API key or use saved key", text: $key)
                                HStack {
                                    Button("Save in Keychain") { credentials(save: true) }.disabled(key.isEmpty)
                                    Button("Forget") { credentials(save: false) }
                                }.controlSize(.small)
                            }.padding(.top, 6)
                        }
                        Text(
                            "Requests may incur charges. Check your provider’s data retention policy before sending."
                        ).font(.caption)
                    } else if provider == .device {
                        Text(
                            "On-device model works best for summarizing, translating and extracting facts. For calculations, unit conversions or complex reasoning, enable a cloud provider."
                        ).font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    Picker("Source", selection: $useSelection) {
                        Text("Pages").tag(false)
                        Text("Selection").tag(true)
                    }.pickerStyle(.segmented)
                    if useSelection {
                        Text("Select text on a single page.").font(.caption)
                    } else {
                        HStack {
                            TextField("Pages, e.g. 1, 3-5", text: $range)
                            Button("Current") { range = String(reader.pageNumber) }
                        }
                    }
                    if provider != .excerpts {
                        Picker("Task", selection: $action) {
                            ForEach(ReadingRequest.Action.allCases, id: \.self) { Text($0.rawValue) }
                        }
                    }
                    TextField(
                        provider == .excerpts
                            ? "Words to find"
                            : action == .translate ? "Target language" : "Question or instructions",
                        text: $question, axis: .vertical
                    ).lineLimit(2...5)
                    Button(provider.cloud ? "Review Request…" : "Run on This Mac", action: prepare)
                        .buttonStyle(.borderedProminent).disabled(task != nil)
                    if task != nil {
                        HStack {
                            ProgressView().controlSize(.small)
                            Button("Cancel", action: cancel)
                        }
                    }
                    if !notice.isEmpty { Text(notice).font(.callout) }
                    if !coverage.isEmpty { Text(coverage).font(.caption).foregroundStyle(.secondary) }
                    if let result {
                        Divider()
                        Text(verbatim: result.answer).textSelection(.enabled).fixedSize(
                            horizontal: false, vertical: true)
                        Text("Sources").font(.headline)
                        ForEach(Array(result.citations.enumerated()), id: \.offset) { _, source in
                            Button {
                                reader.go(to: source.page)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Page \(source.page)").bold()
                                    Text(verbatim: source.text).font(.callout).multilineTextAlignment(.leading)
                                }.padding(9).frame(maxWidth: .infinity, alignment: .leading).background(
                                    .quaternary, in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        }
            .onAppear {
                range = String(reader.pageNumber)
                useSelection = reader.view.currentSelection != nil
            }
            .onChange(of: reader.selectionRequest) {
                resetAnswer()
                useSelection = true
            }
            .onDisappear {
                cancel()
                key = ""
            }
            .onChange(of: question) { resetAnswer() }
            .onChange(of: model) { resetAnswer() }
            .onChange(of: action) { resetAnswer() }
            .onChange(of: range) { updateScope() }
            .onChange(of: useSelection) { updateScope() }
            .onChange(of: reader.editor?.draft?.answers) { resetAnswer() }
            .onChange(of: provider) {
                cancel()
                showingCredentials = true
                model = ""
                key = ""
                result = nil
                action = .question
            }
            .onChange(of: cloud.enabled) {
                if !cloud.enabled && provider.cloud {
                    provider = .excerpts
                    cancel()
                }
            }
            .sheet(item: $preview) { approval in
                let request = approval.request
                VStack(alignment: .leading, spacing: 12) {
                    Text("Send to \(request.provider.rawValue)?").font(.title2.bold())
                    Text("\(request.model) · \(request.action.rawValue) · \(request.coverage)")
                    Text(
                        "The following instructions, question and page excerpts will leave this Mac. Cancel to change the scope."
                    )
                    ScrollView {
                        Text(verbatim: ReadingRequest.instructions + "\n\n" + request.prompt).textSelection(
                            .enabled
                        )
                        .font(.system(.body, design: .monospaced)).frame(
                            maxWidth: .infinity, alignment: .leading)
                    }.padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Spacer()
                        Button("Cancel") { preview = nil }.keyboardShortcut(.cancelAction)
                        Button("Send Once") {
                            preview = nil
                            run(request, secret: approval.key)
                        }.disabled(!cloud.enabled || reader.editor?.hasRedactions == true)
                    }
                }.padding(20).frame(width: 530, height: 480)
            }
    }

    private func credentials(save: Bool) {
        do {
            if save { try provider.saveKey(key) } else { try provider.forgetKey() }
            key = ""
            notice = save ? "Key saved for this provider." : "Saved key removed."
        } catch { notice = error.localizedDescription }
    }

    private func updateScope() {
        resetAnswer()
        guard !useSelection, let pages = try? PageBook.range(range, count: reader.document.pageCount),
            pages.contains(where: { $0 != reader.pageNumber - 1 })
        else { return }
        reader.scans?.requestAll()
    }

    private func prepare() {
        cancel()
        result = nil
        notice = ""
        do {
            let request = try ReadingRequest.make(
                reader: reader, provider: provider, model: model, action: action, question: question,
                selection: useSelection, range: range)
            coverage = request.coverage
            if provider.cloud {
                guard cloud.enabled else { throw AskError.offline }
                let secret = try key.isEmpty ? provider.credential() : key
                _ = try provider.request(prompt: request.prompt, model: model, key: secret)
                preview = Approval(request: request, key: secret)
            } else {
                run(request)
            }
        } catch { notice = error.localizedDescription }
    }
    private func resetAnswer() {
        cancel()
        result = nil
        notice = ""
        coverage = ""
    }
    private func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        preview = nil
    }
    private func run(_ request: ReadingRequest, secret: String? = nil) {
        guard reader.editor?.hasRedactions != true else { return }
        let token = generation
        task = Task {
            guard reader.editor?.hasRedactions != true, !Task.isCancelled else { return }
            defer { if token == generation { task = nil } }
            do {
                let response: ReadingAnswer
                if request.provider.cloud {
                    guard let secret else { throw AskError.credential }
                    response = try await cloud.send(request, key: secret)
                } else {
                    response = try await request.local()
                }
                guard token == generation, !Task.isCancelled else { return }
                result = response
                if request.action == .translate { notice = "Translation · see the original excerpts below." }
            } catch {
                if token == generation {
                    notice =
                        (error as? AskError)?.localizedDescription
                        ?? "The provider could not return a verifiable answer."
                }
            }
        }
    }
}
