import SwiftUI
import AppKit

@main
struct TidyReviewApp: App {
    @StateObject private var model = ReviewModel()
    var body: some Scene {
        Window("TidyReview", id: "review") {
            ReviewWindow(model: model)
                .onOpenURL { model.openFolder($0) }
        }
        .defaultSize(width: 970, height: 660)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Folders…") { model.chooseLocations() }.keyboardShortcut("o").disabled(model.applying)
                Button("Scan Selected Folders") { model.scan() }.keyboardShortcut("r").disabled(model.enabled.isEmpty || model.applying)
            }
        }
    }
}

private let accent = Color(red: 0.09, green: 0.48, blue: 0.39)
private func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

struct ReviewWindow: View {
    @ObservedObject var model: ReviewModel
    @State private var confirmTrash = false
    private var busy: Bool { model.scanning || model.applying }
    private var selectedCount: Int { model.page == .duplicates ? model.selectedCopies.count : model.selectedMoves.count }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 215)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.page.rawValue).font(.system(size: 29, weight: .semibold))
                        Text(model.page == .duplicates ? "Review identical file contents side by side." : "File items left at the top of your scan folders.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !model.lastMoves.isEmpty {
                        Button("Undo last move", action: model.undoMoves).disabled(busy)
                    }
                }.padding(24)
                Divider()
                if !model.message.isEmpty {
                    Text(model.message).foregroundStyle(accent).padding(.horizontal, 24).padding(.top, 10)
                }
                if busy {
                    VStack(spacing: 13) {
                        ProgressView().controlSize(.regular)
                        Text(model.phase).foregroundStyle(.secondary)
                        if model.scanning { Button("Cancel scan", action: model.cancel) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let review = model.review {
                    if model.page == .duplicates { duplicateList(review) } else { looseList(review) }
                    footer(review)
                } else {
                    empty("folder.badge.magnifyingglass", model.enabled.isEmpty ? "Choose a folder to scan" : "Ready to review",
                          "Select the folders to check. Scanning only reads your files.")
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 825, minHeight: 480)
        .tint(accent)
        .confirmationDialog("Move \(model.selectedCopies.count) selected \(model.selectedCopies.count == 1 ? "copy" : "copies") to Trash?", isPresented: $confirmTrash, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive, action: model.trashSelected)
            Button("Cancel", role: .cancel) {}
        } message: { Text("TidyReview will check that a matching copy still exists for each file.") }
        .alert("Some items need attention", isPresented: $model.showErrors) {
            Button("OK") {}
        } message: { Text(model.errors.prefix(5).joined(separator: "\n") + (model.errors.count > 5 ? "\n…and \(model.errors.count - 5) more." : "")) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("TidyReview", systemImage: "tray.2.fill").font(.title2.weight(.semibold)).padding(.top, 20)
            ForEach(ReviewPage.allCases, id: \.self) { page in
                Button {
                    model.page = page
                } label: {
                    HStack {
                        Image(systemName: page.icon).frame(width: 18)
                        Text(page.rawValue)
                        Spacer()
                        if let r = model.review {
                            Text(String(page == .duplicates ? r.duplicates.count : r.loose.count)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }.padding(9).contentShape(Rectangle())
                        .background(model.page == page ? accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain)
            }
            Divider().padding(.vertical, 4)
            Text("Scan folders").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.locations, id: \.self) { folder in
                        Toggle(isOn: Binding(get: { model.enabled.contains(folder) }, set: { _ in model.toggleScope(folder) })) {
                            Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        }.help(folder.displayPath)
                    }
                    Button("Add folders…", action: model.chooseLocations)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(busy)
            Spacer()
            Button(action: model.scan) {
                Label(model.review == nil ? "Scan folders" : "Scan again", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.enabled.isEmpty || busy)
        }.padding(.horizontal, 16).padding(.bottom, 17)
            .background(Color(nsColor: .controlBackgroundColor))
    }

    private func empty(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 35)).foregroundStyle(accent)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func duplicateList(_ review: Review) -> some View {
        if review.duplicates.isEmpty {
            empty("checkmark.circle", "No duplicate groups found", "No matching copies were found among the files compared.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(review.duplicates) { group in
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Text(group.files[0].url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("\(group.files.count) copies · \(bytes(group.files[0].stamp.bytes)) each").font(.caption).foregroundStyle(.secondary)
                            }
                            Divider()
                            ForEach(group.files) { file in
                                let isKeeper = model.keeper(for: group).url == file.url
                                HStack {
                                    Toggle(isOn: Binding(get: { model.selectedCopies.contains(file.url) }, set: { _ in model.toggleCopy(file.url) })) {
                                        Text("Select " + file.url.lastPathComponent)
                                    }.labelsHidden().disabled(isKeeper)
                                    fileLabel(file.url)
                                    Spacer()
                                    if isKeeper {
                                        Label("Keeping", systemImage: "checkmark.circle.fill").foregroundStyle(accent).font(.callout)
                                    } else { Button("Keep this one") { model.keep(file, in: group) }.controlSize(.small) }
                                    reveal(file.url)
                                }
                            }
                        }.padding(14).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
                    }
                }.padding(20)
            }
        }
    }

    @ViewBuilder private func looseList(_ review: Review) -> some View {
        if review.loose.isEmpty {
            empty("tray", "No loose files found", "Only files directly inside a selected scan folder appear here.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(review.loose) { idea in
                        HStack(spacing: 10) {
                            Toggle(isOn: Binding(get: { model.selectedMoves.contains(idea.id) }, set: { _ in model.toggleMove(idea.id) })) {
                                Text("Select " + idea.file.url.lastPathComponent)
                            }.labelsHidden().disabled(idea.folder == nil)
                            fileLabel(idea.id).frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Button { model.pickDestination(for: idea) } label: {
                                    Label(idea.folder?.lastPathComponent ?? "Choose folder…", systemImage: "folder")
                                        .lineLimit(1).truncationMode(.middle)
                                }.buttonStyle(.link).help(idea.folder?.displayPath ?? "Choose a folder")
                                Text(idea.reason).font(.caption).foregroundStyle(.secondary)
                            }.frame(width: 180, alignment: .leading)
                            reveal(idea.id)
                        }.padding(.vertical, 12)
                        Divider()
                    }
                }.padding(.horizontal, 20)
            }
        }
    }

    private func fileLabel(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            Text(url.deletingLastPathComponent().displayPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }.help(url.displayPath)
    }

    private func reveal(_ url: URL) -> some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
            Image(systemName: "magnifyingglass")
        }.buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show " + url.lastPathComponent + " in Finder")
    }

    private func footer(_ review: Review) -> some View {
        VStack(spacing: 9) {
            Divider()
            HStack {
                Text("\(review.counted) files scanned" + (review.skipped > 0 ? " · \(review.skipped) skipped" : ""))
                Spacer()
                if model.page == .duplicates && !review.duplicates.isEmpty {
                    Text("\(bytes(review.extraBytes)) in extra copies")
                }
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                if model.page == .duplicates {
                    Button("Select extra copies", action: model.selectExtras).disabled(review.duplicates.isEmpty)
                } else {
                    Button("Select suggested moves", action: model.selectSuggested).disabled(review.loose.allSatisfy { $0.folder == nil })
                }
                if selectedCount > 0 {
                    Button("Clear") {
                        if model.page == .duplicates { model.selectedCopies.removeAll() } else { model.selectedMoves.removeAll() }
                    }
                }
                Spacer()
                if model.page == .duplicates {
                    Button("Trash selected (\(selectedCount))…") { confirmTrash = true }.disabled(selectedCount == 0)
                } else {
                    Button("Move selected (\(selectedCount))", action: model.moveSelected).buttonStyle(.borderedProminent).disabled(selectedCount == 0)
                }
            }
        }.padding([.horizontal,.bottom], 16)
    }
}
