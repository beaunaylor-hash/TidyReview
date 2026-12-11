import AppKit
import SwiftUI

enum ReviewPage: String, CaseIterable {
    case duplicates = "Duplicates"
    case loose = "Loose files"
    var icon: String { self == .duplicates ? "square.on.square" : "folder.badge.questionmark" }
}

struct Relocation {
    let moved: Entry
    let original: URL
}

@MainActor
final class ReviewModel: ObservableObject {
    @Published var page: ReviewPage = .duplicates
    @Published private(set) var locations: [URL]
    @Published private(set) var enabled: Set<URL>
    @Published private(set) var review: Review?
    @Published private(set) var scanning = false
    @Published private(set) var applying = false
    @Published private(set) var phase = ""
    @Published var selectedCopies: Set<URL> = []
    @Published var selectedMoves: Set<URL> = []
    @Published var keepers: [Data: URL] = [:]
    @Published private(set) var lastMoves: [Relocation] = []
    @Published var message = ""
    @Published var errors: [String] = []
    @Published var showErrors = false
    private var task: Task<Review, Error>?
    private var scanID = UUID()

    init() {
        let fm = FileManager.default
        let defaults = [FileManager.SearchPathDirectory.desktopDirectory, .downloadsDirectory].compactMap {
            fm.urls(for: $0, in: .userDomainMask).first
        }
        locations = defaults
        enabled = Set(defaults)
    }

    func toggleScope(_ folder: URL) {
        guard !applying else { return }
        if enabled.contains(folder) { enabled.remove(folder) } else { enabled.insert(folder) }
        clearResults()
    }

    func chooseLocations() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Include Folders"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let folder = Organizer.canonical(url)
            if let existing = locations.first(where: { $0.path == folder.path }) { enabled.insert(existing) }
            else { locations.append(folder); enabled.insert(folder) }
        }
        clearResults()
    }

    func openFolder(_ url: URL) {
        guard !applying, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
        let folder = Organizer.canonical(url)
        if let existing = locations.first(where: { $0.path == folder.path }) { enabled = [existing] }
        else { locations.append(folder); enabled = [folder] }
        clearResults()
        scan()
    }

    private func clearResults() {
        cancel()
        review = nil
        message = ""
        selectedCopies.removeAll()
        selectedMoves.removeAll()
        keepers.removeAll()
    }

    func cancel() {
        scanID = UUID()
        task?.cancel()
        task = nil
        scanning = false
    }

    func scan() {
        guard !enabled.isEmpty, !applying else { return }
        cancel()
        let id = scanID
        let roots = Array(enabled)
        scanning = true
        phase = "Starting scan…"
        selectedCopies.removeAll()
        selectedMoves.removeAll()
        keepers.removeAll()
        let worker = Task.detached(priority: .userInitiated) {
            try Organizer.scan(roots: roots) { text in
                Task { @MainActor in if self.scanID == id && self.scanning { self.phase = text } }
            }
        }
        task = worker
        Task {
            do {
                let next = try await worker.value
                guard id == scanID else { return }
                review = next
                if next.duplicates.isEmpty && !next.loose.isEmpty { page = .loose }
            } catch {
                if id == scanID, !(error is CancellationError) { errors = [error.localizedDescription]; showErrors = true }
            }
            if id == scanID { scanning = false; task = nil }
        }
    }

    func keeper(for group: Copies) -> Entry {
        group.files.first { $0.id == keepers[group.id] } ?? group.files[0]
    }

    func keep(_ file: Entry, in group: Copies) {
        keepers[group.id] = file.url
        selectedCopies.remove(file.url)
    }

    func toggleCopy(_ url: URL) {
        if selectedCopies.contains(url) { selectedCopies.remove(url) } else { selectedCopies.insert(url) }
    }

    func toggleMove(_ url: URL) {
        if selectedMoves.contains(url) { selectedMoves.remove(url) } else { selectedMoves.insert(url) }
    }

    func selectExtras() {
        for group in review?.duplicates ?? [] {
            let keep = keeper(for: group).url
            selectedCopies.formUnion(group.files.map(\.url).filter { $0 != keep })
        }
    }

    func selectSuggested() {
        selectedMoves = Set((review?.loose ?? []).filter { $0.folder != nil }.map(\.id))
    }

    func pickDestination(for idea: FilingIdea) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Choose Destination"
        panel.directoryURL = idea.folder ?? idea.file.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url,
              let index = review?.loose.firstIndex(where: { $0.id == idea.id }) else { return }
        review?.loose[index].folder = url
        review?.loose[index].reason = "Chosen by you"
        selectedMoves.insert(idea.id)
    }

    func trashSelected() {
        guard !applying, !scanning, let review else { return }
        let requests = review.duplicates.flatMap { group -> [(Entry, Entry, Data)] in
            let keeper = keeper(for: group)
            return group.files.filter { selectedCopies.contains($0.url) && $0.id != keeper.id }.map { ($0, keeper, group.id) }
        }
        guard !requests.isEmpty else { return }
        applying = true; phase = "Verifying copies before moving them to Trash…"
        Task {
            let (count, issues) = await Task.detached {
                var count = 0, issues: [String] = []
                for (file, keeper, digest) in requests {
                    do { try Organizer.trash(file, keeping: keeper, digest: digest); count += 1 }
                    catch { issues.append(file.url.lastPathComponent + " — " + error.localizedDescription) }
                }
                return (count, issues)
            }.value
            finish("\(count) \(count == 1 ? "copy" : "copies") moved to Trash.", issues)
        }
    }

    func moveSelected() {
        guard !applying, !scanning else { return }
        let requests = (review?.loose ?? []).filter { selectedMoves.contains($0.id) && $0.folder != nil }
        guard !requests.isEmpty else { return }
        applying = true; phase = "Moving selected files…"
        Task {
            let (moved, issues) = await Task.detached {
                var moved: [Relocation] = [], issues: [String] = []
                for request in requests {
                    guard let folder = request.folder else { continue }
                    do {
                        let entry = try Organizer.move(request.file, into: folder)
                        moved.append(Relocation(moved: entry, original: request.id))
                    } catch { issues.append(request.file.url.lastPathComponent + " — " + error.localizedDescription) }
                }
                return (moved, issues)
            }.value
            if !moved.isEmpty { lastMoves = moved }
            finish("Moved \(moved.count) \(moved.count == 1 ? "file" : "files").", issues)
        }
    }

    func undoMoves() {
        guard !lastMoves.isEmpty, !applying, !scanning else { return }
        let batch = lastMoves
        applying = true; phase = "Returning files to their original folders…"
        Task {
            let (remaining, issues) = await Task.detached {
                var remaining: [Relocation] = [], issues: [String] = []
                for move in batch.reversed() {
                    do { _ = try Organizer.move(move.moved, into: move.original.deletingLastPathComponent()) }
                    catch { remaining.append(move); issues.append(move.moved.url.lastPathComponent + " — " + error.localizedDescription) }
                }
                return (Array(remaining.reversed()), issues)
            }.value
            lastMoves = remaining
            let count = batch.count - remaining.count
            finish("Returned \(count) \(count == 1 ? "file" : "files").", issues)
        }
    }

    private func finish(_ notice: String, _ issues: [String]) {
        applying = false
        review = nil
        message = notice
        errors = issues
        if !issues.isEmpty { showErrors = true }
        scan()
    }
}
