import SwiftUI

struct Conversation: View {
    @ObservedObject var studio: Studio
    @FocusState private var composing: Bool
    @State private var showLatest = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(Ink.mint)
                Text("Project chat").font(.system(size: 12, weight: .medium))
                Spacer()
                if studio.replying {
                    Button("Stop", action: studio.stopReply).buttonStyle(.plain)
                        .foregroundStyle(Ink.warning).help("Stop reply (⌘Return)")
                }
                Button { studio.showSettings = true } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 27, height: 27)
                }.buttonStyle(.plain).help("Assistant settings").disabled(studio.replying)
                    .accessibilityLabel("Assistant settings")
            }.padding(.horizontal, 12).frame(height: 30).background(Ink.inset).overlay(alignment:.top) { Ink.mint.frame(height:2) }
            Divider()
            if studio.document != nil {
                Picker("Assistant access", selection: $studio.projectMode) {
                    Text("Draft").tag(false)
                    Text("Project tools").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().disabled(studio.replying)
                .accessibilityIdentifier("assistant.access")
                .help("Project tools can read project sources, run code, create files and export until you leave this project.")
                .padding(.horizontal, 10).padding(.vertical, 6)
                Divider()
            }
            if studio.document?.chat.isEmpty != false {
                GeometryReader { region in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 11) {
                            Iris().frame(width: 28).accessibilityHidden(true)
                            Text(studio.document == nil ? "Chat stays with your project" : "What would you like to make?")
                                .font(.system(size: 15, weight: .semibold)).tracking(-0.4)
                            Text(studio.document == nil ? "Create or open a project to save the conversation and drafts." :
                                 studio.projectMode ? "Ask for edits, frame checks, exports or a batch. The assistant works in this project’s folder." :
                                 studio.source == nil ? "Describe your idea to the assistant. You can review the scene before exporting." :
                                 "Describe a change. Select Source to include the current scene in your next message.")
                                .foregroundStyle(Ink.muted).lineSpacing(3).lineLimit(nil).fixedSize(horizontal:false,vertical:true)
                            if studio.apiKey.isEmpty {
                                Button { studio.showSettings = true } label: {
                                    Label("Set up OpenAI", systemImage: "key")
                                }.buttonStyle(ToolButton()).padding(.top, 5)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24)
                            .padding(.vertical, 14).frame(minHeight: region.size.height)
                    }
                }
            } else {
                history
            }
            if !studio.chatError.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(studio.chatError).foregroundStyle(Ink.warning).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { studio.chatError = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                        .accessibilityLabel("Dismiss message")
                }.padding(.horizontal, 16).padding(.bottom, 10)
            }
            composer
        }
        .onChange(of: composing) { _, value in studio.composingMessage = value }
        .onDisappear { studio.composingMessage = false }
    }

    private var history: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 21) {
                    ForEach(studio.document?.chat ?? [], id: \.id) { message in
                        MessageRow(studio: studio, message: message)
                    }
                    if studio.replying {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text(studio.streaming.isEmpty ? studio.activity : "Assistant").foregroundStyle(Ink.mint)
                        }
                        if !studio.streaming.isEmpty { Text(studio.streaming).textSelection(.enabled) }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: Bool.self) { scroll in
                scroll.contentSize.height - scroll.visibleRect.maxY > 60
            } action: { _, away in showLatest = away }
            .overlay(alignment: .bottom) {
                if showLatest {
                    Button { proxy.scrollTo("end", anchor: .bottom) } label: {
                        Label("Latest", systemImage: "arrow.down")
                    }.buttonStyle(ToolButton()).padding(.bottom, 7)
                }
            }
            .onChange(of: studio.document?.chat.count) { _, _ in
                if !showLatest || studio.document?.chat.last?.role == .user {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .onChange(of: studio.activity) { _, _ in
                if !showLatest { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: studio.streaming) { _, _ in
                if !showLatest { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Message the assistant…", text: Binding(get: { studio.document?.draft ?? "" },
                            set: { studio.setDraft($0) }), axis: .vertical)
                    .focused($composing).lineLimit(2...5).textFieldStyle(.plain)
                    .onExitCommand { composing = false }
                    .font(.system(size: 14)).disabled(studio.document == nil)
                if !studio.projectMode, let name = studio.document?.model {
                    HStack(spacing: 7) {
                        Button { studio.includeModel.toggle() } label: {
                            Label("Model", systemImage: studio.includeModel ? "checkmark.circle.fill" : "cube")
                                .foregroundStyle(studio.includeModel ? Ink.mint : Ink.muted)
                        }.buttonStyle(.plain).disabled(studio.replying)
                         .help("Attach technical metadata and allow this model in local frame checks for the next message")
                        Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.muted)
                        Spacer()
                        Button { if let url = studio.session.media(name) { studio.open(url) } } label: {
                            Image(systemName: "eye")
                        }.buttonStyle(.plain).disabled(!studio.canChange).help("Inspect this model")
                    }.font(.system(size: 12))
                    if studio.includeModel {
                        Text("Sends model metadata to OpenAI. The GLB stays local. Frame checks can include its appearance.")
                            .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if studio.projectMode {
                    Text("Can run scenes and save files. Requested source, file details and frames go to OpenAI. Up to \(Prompt.projectRounds) billed requests per message.")
                        .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                } else if studio.allowFrames {
                    Text("Runs attached or proposed scenes locally. Sends up to 2 frames or crops to OpenAI in up to 5 billed requests.")
                        .font(.system(size: 11)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    if studio.projectMode {
                        Label("Project access", systemImage: "folder.badge.gearshape")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.mint)
                            .help("Switch to Draft to disconnect project tools. Closing the project also resets access.")
                    } else if studio.source != nil {
                        Button { studio.includeSource.toggle() } label: {
                            Label("Source", systemImage: studio.includeSource ? "checkmark.circle.fill" : "paperclip")
                                .font(.system(size: 12)).foregroundStyle(studio.includeSource ? Ink.mint : Ink.muted)
                        }.buttonStyle(.plain).help("Include the full HTML or SVG source in your next message")
                            .disabled(studio.replying)
                    }
                    if !studio.projectMode && studio.document != nil {
                        Button { studio.allowFrames.toggle() } label: {
                            Label("Check frames", systemImage: studio.allowFrames ? "checkmark.circle.fill" : "viewfinder")
                                .font(.system(size: 12)).foregroundStyle(studio.allowFrames ? Ink.mint : Ink.muted)
                        }.buttonStyle(.plain).disabled(studio.replying)
                            .help("Allow local rendering and share up to two frame images with OpenAI for this message")
                    }
                    Spacer(minLength: 0)
                    Button {
                        if studio.replying { studio.stopReply() } else { studio.send() }
                    } label: {
                        Image(systemName: studio.replying ? "stop.fill" : "arrow.up")
                            .font(.system(size: 15, weight: .semibold)).frame(width: 31, height: 31)
                            .foregroundStyle(Ink.base).background(Ink.mint, in: Circle())
                    }
                    .buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
                    .disabled(!studio.replying && studio.document?.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                    .accessibilityLabel(studio.replying ? "Stop reply" : "Send message")
                    .help(studio.replying ? "Stop reply (⌘Return)" : "Send message (⌘Return)")
                }
            }.padding(13).background(Ink.inset, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(composing ? Ink.mint.opacity(0.64) : Ink.edge))
            AssistantSelectors(choice: $studio.assistantChoice, compact: true)
                .disabled(studio.replying)
        }.padding(.horizontal, 15).padding(.bottom, 17)
    }
}

private struct AssistantSelectors: View {
    @Binding var choice: AssistantChoice
    var compact = false

    private var model: some View {
        Picker("OpenAI model", selection: Binding(
            get: { choice.model },
            set: { choice = AssistantChoice(model: $0, effort: choice.effort) }
        )) {
            ForEach(AssistantModel.allCases, id: \.self) { Text($0.title).tag($0) }
        }.accessibilityIdentifier("assistant.model")
    }

    private var effort: some View {
        Picker("Effort", selection: Binding(
            get: { choice.effort },
            set: { choice = AssistantChoice(model: choice.model, effort: $0) }
        )) {
            ForEach(choice.model.efforts, id: \.self) { Text($0.title).tag($0) }
        }.accessibilityIdentifier("assistant.effort")
    }

    var body: some View {
        if compact {
            HStack(spacing: 5) {
                Image(systemName: "cpu").foregroundStyle(Ink.mint).accessibilityHidden(true)
                model.fixedSize().help("Choose the OpenAI model")
                Spacer(minLength: 0)
                Text("Effort").foregroundStyle(Ink.muted)
                effort.fixedSize().help("Choose reasoning effort")
            }
            .pickerStyle(.menu).labelsHidden().controlSize(.small)
            .font(.system(size: 12, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 3)
        } else {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("OpenAI model")
                    model
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reasoning effort")
                    effort
                }.frame(width: 165)
            }.fontWeight(.medium).pickerStyle(.menu).labelsHidden()
        }
    }
}

/// Use the saved snapshot so an older conversation still shows its own facts.
private struct ComparisonView: View {
    let table: ProductGuide.Table

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: table.before.hasPrefix("# ") ? String(table.before.dropFirst(2)) : table.before)
                .fontWeight(.medium)
            // Stack each task's fields in the narrow chat pane. Keep both
            // product names beside their values without horizontal scrolling.
            ForEach(table.rows.indices, id: \.self) { index in
                let row = table.rows[index]
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: row[0]).fontWeight(.semibold).foregroundStyle(Ink.mint)
                    Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 6) {
                        ForEach(1..<4, id: \.self) { col in
                            GridRow {
                                Text(verbatim: table.headings[col]).font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Ink.muted).frame(width: 75, alignment: .leading)
                                Text(verbatim: row[col]).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }.padding(10).background(Ink.inset, in: RoundedRectangle(cornerRadius: 8))
            }
            if !table.after.isEmpty { Text(verbatim: table.after).lineSpacing(2) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(.system(size: 12)).textSelection(.enabled)
    }
}

struct MessageRow: View {
    @ObservedObject var studio: Studio
    let message: ProjectFile.Message
    @State private var expanded = false
    @State private var showUsage = false

    private var projectUsage: [String:Int]? {
        studio.document?.chat.reduce(nil as [String:Int]?) { sum, row in
            guard row.role == .assistant, let counters = row.tokenUsage else { return sum }
            return ResponseUsage.adding(counters, to:sum)
        }
    }

    private func usageLine(_ title: String, _ values: [String:Int]) -> String {
        guard let input = values["input"], let output = values["output"], let count = values["responses"],
              input >= 0, output >= 0, count > 0 else { return title + " · unavailable" }
        var fields = [title, count == 1 ? "1 response" : "\(count) responses", "\(input) in", "\(output) out"]
        if let cached = values["cached"], (0...input).contains(cached) { fields.append("\(cached) cached") }
        if let reasoning = values["reasoning"], (0...output).contains(reasoning) { fields.append("\(reasoning) reasoning") }
        return fields.joined(separator:" · ")
    }

    var body: some View {
        let user = message.role == .user
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                if user {
                    Image(systemName: "person.crop.circle").foregroundStyle(Ink.muted)
                } else { Iris().frame(width: 17) }
                Text(user ? "You" : "Assistant").fontWeight(.semibold)
                    .foregroundStyle(user ? Color.white : Ink.mint)
                if message.interrupted == true { Text("Interrupted").font(.caption).foregroundStyle(Ink.warning) }
                Spacer()
                Text(message.created, style: .time).font(.caption).foregroundStyle(Ink.muted)
            }
            Text(verbatim: expanded || message.text.count <= 900 ? message.text : String(message.text.prefix(900)) + "…")
                .font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled).foregroundStyle(Color.white.opacity(0.9))
            if user && message.interrupted == true && studio.document?.draft.isEmpty == true {
                Button("Use as draft") { studio.setDraft(message.text) }.buttonStyle(.link)
            }
            if message.text.count > 900 {
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }.buttonStyle(.link)
            }
            if !user, let markdown = message.comparison, markdown.utf8.count <= 16_384,
               let table = ProductGuide.Table(markdown) {
                ComparisonView(table: table)
            }
            if !user, let usage = message.tokenUsage {
                DisclosureGroup("Reported tokens", isExpanded:$showUsage) {
                    if showUsage {
                        VStack(alignment:.leading, spacing:4) {
                            Text(verbatim:usageLine("This turn", usage))
                            if let projectUsage { Text(verbatim:usageLine("Project", projectUsage)) }
                            Text("Only responses with usage data count. Input includes cached tokens. Output includes reasoning tokens.")
                        }.fixedSize(horizontal:false, vertical:true).textSelection(.enabled)
                    }
                }.font(.caption).foregroundStyle(Ink.muted)
            }
            if let frames = message.sharedFrames {
                ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                    HStack(spacing: 6) {
                        Image(systemName: "viewfinder").foregroundStyle(Ink.mint)
                        Text(frame.draft ? "Draft" : "Source")
                        Text("·  Frame \(frame.frame)  ·  \(frame.width) × \(frame.height)")
                    }.font(.system(size: 11)).monospacedDigit().foregroundStyle(Ink.muted)
                        .help("Rendered from pixel \(frame.x), \(frame.y) for this reply")
                }
            }
            if let actions = message.actions, !actions.isEmpty {
                ProjectReceipts(studio: studio, actions: actions)
            }
            if let scene = message.scene {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text").foregroundStyle(Ink.mint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(scene.svg == true ? "SVG image" : "HTML scene").fontWeight(.medium)
                        Text("\(scene.settings.width) × \(scene.settings.height) · \(scene.settings.fps) fps")
                            .font(.caption).foregroundStyle(Ink.muted)
                    }
                    Spacer()
                    Button("Use source") { studio.use(scene) }.buttonStyle(ToolButton()).disabled(!studio.canChange)
                        .help("Save a new source file and select it for export")
                }.padding(10).background(Ink.base, in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .contextMenu {
            Button("Copy message") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            }
        }
    }
}

struct AssistantSettings: View {
    @ObservedObject var studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var choice = AssistantChoice()
    @State private var remember = false
    @State private var warning = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Label("Assistant settings", systemImage: "bubble.left.and.text.bubble.right").font(.title2.bold())
            Text("Messages use your OpenAI API account. Each request includes export settings and up to eight recent messages.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true).lineSpacing(2)
            VStack(alignment: .leading, spacing: 8) {
                AssistantSelectors(choice: $choice).disabled(studio.replying)
                Text("Higher effort can take longer and cost more. Model access depends on your OpenAI account.")
                    .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("OpenAI API key").fontWeight(.medium)
                SecureField("Enter a key for this session", text: $key)
                Toggle("Save in this Mac’s Keychain", isOn: $remember)
                HStack {
                    Button("Load saved key") {
                        do { key = try KeyVault.load(); warning = "" }
                        catch { warning = "No saved key available. Check Keychain access." }
                    }
                    Button("Remove saved key") {
                        do { try KeyVault.remove(); key = ""; studio.apiKey = ""; remember = false; warning = "" }
                        catch { warning = ChatIssue.vault.rawValue }
                    }
                }.padding(.top, 4).disabled(studio.replying)
            }
            DisclosureGroup("What gets shared with a message") {
                Text("Draft attachments reset after sending. Source shares HTML or SVG. Model shares GLB metadata. Check frames allows up to two images and five billed requests. Project tools can read sources, run scenes and export in this project folder until you switch modes or projects. Selected filenames, recent action receipts and requested results go to OpenAI. Each requested PNG is sent once. Use a dedicated folder.")
                    .font(.system(size: 12)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Text("Keys stay separate from projects. Anyone with the project file can read its chat and drafts.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            if !warning.isEmpty { Text(warning).foregroundStyle(Ink.warning) }
            HStack {
                Button("Clear session") { studio.apiKey = ""; key = ""; remember = false }.disabled(studio.replying)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    let choicesOnly = !remember && studio.apiKey.isEmpty && choice != studio.assistantChoice
                    guard !secret.contains(where: \.isWhitespace), !secret.isEmpty || choicesOnly else {
                        warning = "Enter a valid OpenAI API key."
                        return
                    }
                    do {
                        if remember { try KeyVault.save(secret) }
                        studio.apiKey = secret
                        studio.assistantChoice = choice
                        studio.chatError = ""
                        dismiss()
                    } catch { warning = ChatIssue.vault.rawValue }
                }.keyboardShortcut(.defaultAction).disabled(studio.replying)
            }
        }
        .onAppear { choice = studio.assistantChoice; key = studio.apiKey }
        .padding(26).frame(width: 490).background(Ink.panel)
    }
}

private struct ProjectReceipts: View {
    @ObservedObject var studio: Studio
    let actions: [ProjectAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            DisclosureGroup {
                ForEach(Array(actions.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.tool.replacingOccurrences(of: "ivgobo_", with: "").replacingOccurrences(of: "_", with: " ").capitalized)
                            Spacer()
                            if item.image == true { Image(systemName:"viewfinder").help("PNG shared with OpenAI") }
                            if let state = item.state {
                                Text(state.capitalized).foregroundStyle(state == "failed" ? Ink.warning : Ink.muted)
                            }
                        }
                        if let id = item.runID ?? item.job {
                            Text(id).font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.muted).textSelection(.enabled)
                        }
                        if let file = item.file {
                            Text(file).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        }
                    }.padding(.vertical, 3)
                }
            } label: {
                Text(actions.count == 1 ? "1 project action" : "\(actions.count) project actions").foregroundStyle(Ink.mint)
            }
            if let name = actions.reversed().compactMap(\.file).first(where: {
                ["html","htm","svg","mp4","mov","webp"].contains(($0 as NSString).pathExtension.lowercased())
            }), let url = studio.session.media(name) {
                Button { studio.open(url) } label: {
                    Label(name, systemImage:"arrow.up.right.square").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).disabled(!studio.canChange).help("Open \(name) in this project")
            }
        }.font(.system(size: 12)).padding(10).background(Ink.base, in: RoundedRectangle(cornerRadius: 9))
    }
}
