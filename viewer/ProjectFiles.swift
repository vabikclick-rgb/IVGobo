import SwiftUI

struct ProjectMedia: Identifiable {
    let url: URL
    let modified: Date
    var id: URL { url }
    var model: Bool { url.pathExtension.lowercased() == "glb" }
    var video: Bool { ["mp4", "mov","webp"].contains(url.pathExtension.lowercased()) }

    static func list(in folder: URL, videosOnly: Bool = false) async throws -> [ProjectMedia] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                              options: [.skipsHiddenFiles])
        let extensions = videosOnly ? ["mp4", "mov","webp"] : ["mp4", "mov","webp", "html", "htm", "svg", "glb"]
        var files = [ProjectMedia]()
        for url in urls {
            try Task.checkCancellation()
            guard extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink != true else { continue }
            files.append(ProjectMedia(url: url, modified: values.contentModificationDate ?? .distantPast))
        }
        return files.sorted { $0.modified > $1.modified }
    }
}

struct ProjectFiles: View {
    @ObservedObject var studio: Studio
    @State private var presented = false
    @State private var files: [ProjectMedia] = []
    @State private var note = ""
    @State private var refresh = UUID()

    var body: some View {
        Button { presented.toggle() } label: {
            Label("Files", systemImage: "folder.badge.gearshape").fixedSize()
        }.buttonStyle(.plain).help("Browse project sources and videos, newest first")
            .disabled(!studio.canChange)
            .onChange(of: studio.session.handle) { _, _ in presented = false }
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text("Project files").font(.headline)
                        Spacer()
                        Text("Newest first").font(.caption).foregroundStyle(Ink.muted)
                        Button { refresh = UUID() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.plain).help("Refresh files")
                    }
                    Divider()
                    if !note.isEmpty {
                        Text(note).foregroundStyle(Ink.muted)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 3) {
                                ForEach(files) { item in
                                    Button {
                                        presented = false
                                        studio.open(item.url)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: item.model ? "cube" : item.video ? "film" : "chevron.left.forwardslash.chevron.right")
                                                .frame(width: 20).foregroundStyle(Ink.mint)
                                            Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            if item.url == studio.source || item.url == studio.clip || item.url.lastPathComponent == studio.document?.model {
                                                Image(systemName: "checkmark").foregroundStyle(Ink.mint)
                                            }
                                        }.padding(.horizontal, 9).frame(height: 31)
                                         .background(Ink.inset, in: RoundedRectangle(cornerRadius: 6))
                                    }.buttonStyle(.plain).help(item.url.lastPathComponent)
                                }
                            }
                        }.frame(height: CGFloat(min(8, files.count)) * 34)
                    }
                }.padding(16).frame(width: 344)
                .task(id: refresh) {
                    files = []
                    note = "Loading…"
                    guard let root = studio.root else { return }
                    do {
                        let items = try await ProjectMedia.list(in: root)
                        guard !Task.isCancelled, studio.root == root else { return }
                        files = items
                        note = files.isEmpty ? "No sources, models or videos here." : ""
                    } catch { if !Task.isCancelled { note = "Could not read this folder." } }
                }
            }
    }
}
