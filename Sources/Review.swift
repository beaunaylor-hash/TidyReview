import Foundation
import CryptoKit
import UniformTypeIdentifiers
import Darwin

struct ReviewError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct FileID: Hashable {
    let device: dev_t
    let inode: ino_t
}

struct Stamp: Equatable {
    let id: FileID
    let bytes: Int64
    let modified: Int
    let nanos: Int
    let changed: Int
    let changeNanos: Int

    init(_ s: stat) {
        id = FileID(device: s.st_dev, inode: s.st_ino)
        bytes = s.st_size
        modified = s.st_mtimespec.tv_sec
        nanos = s.st_mtimespec.tv_nsec
        changed = s.st_ctimespec.tv_sec
        changeNanos = s.st_ctimespec.tv_nsec
    }

    static func read(_ url: URL) throws -> Stamp {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else {
            throw ReviewError("File unavailable: " + url.lastPathComponent)
        }
        guard s.st_flags & UInt32(SF_DATALESS) == 0 else { throw ReviewError("File is stored online.") }
        return Stamp(s)
    }
}

struct Entry: Identifiable {
    let url: URL
    let stamp: Stamp
    var id: URL { url }
    func check() throws {
        guard try Stamp.read(url) == stamp else {
            throw ReviewError("“" + url.lastPathComponent + "” changed since the scan.")
        }
    }
}

struct Copies: Identifiable {
    let id: Data
    let files: [Entry]
    var extraBytes: Int64 { (files.first?.stamp.bytes ?? 0) * Int64(files.count - 1) }
}

struct FilingIdea: Identifiable {
    let file: Entry
    var folder: URL?
    var reason: String
    var id: URL { file.id }
}

struct Review {
    var duplicates: [Copies] = []
    var loose: [FilingIdea] = []
    var counted = 0
    var skipped = 0
    var extraBytes: Int64 { duplicates.reduce(0) { $0 + $1.extraBytes } }
}

enum Organizer {
    static let fm = FileManager.default
    private static let excluded = Set(["Library", "node_modules", "DerivedData", "Pods", "System", "Backups.backupdb"])
    static func canonical(_ url: URL) -> URL {
        guard let path = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: url.hasDirectoryPath)
    }

    static func fingerprint(_ file: Entry) throws -> Data {
        let fd = open(file.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ReviewError("Cannot read " + file.url.lastPathComponent) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Stamp(info) == file.stamp else {
            throw ReviewError("File changed during comparison.")
        }
        // A nonempty classic Mac resource fork can carry content independently of the data fork.
        let forkSize = fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0)
        guard forkSize == 0 || (forkSize < 0 && (errno == ENOATTR || errno == ENOTSUP)) else {
            throw ReviewError("Skipped a file with an additional resource fork.")
        }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let block = try handle.read(upToCount: 1024 * 1024)
            guard let block, !block.isEmpty else { break }
            hash.update(data: block)
        }
        try file.check()
        return Data(hash.finalize())
    }

    static func category(_ url: URL) -> FileManager.SearchPathDirectory? {
        let ext = url.pathExtension.lowercased()
        if ["docx","xlsx","pptx","pages","numbers","key","md","csv","odt"].contains(ext) { return .documentDirectory }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .image) { return .picturesDirectory }
        if type.conforms(to: .audio) { return .musicDirectory }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .moviesDirectory }
        if type.conforms(to: .text) || type.conforms(to: .pdf) { return .documentDirectory }
        return nil
    }

    static func scan(roots: [URL], progress: (String) -> Void) throws -> Review {
        let selected = Set(roots.map(canonical).map(\.path))
        // Nested selections share one enumeration, but each still defines a loose-file location.
        let paths = selected.sorted().filter { path in
            !selected.contains { other in other != path && path.hasPrefix(other.hasSuffix("/") ? other : other + "/") }
        }
        var result = Review()
        var bySize: [Int64: [Entry]] = [:]
        var loose: [Entry] = []
        var samples: [URL: FolderExamples] = [:]
        var seen: Set<FileID> = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.isPackageKey,.ubiquitousItemDownloadingStatusKey]
        for path in paths {
            try Task.checkCancellation()
            let root = URL(fileURLWithPath: path, isDirectory: true)
            samples[root] = FolderExamples(root)
            progress("Reading " + root.lastPathComponent + "…")
            guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                       options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in result.skipped += 1; return true }) else {
                result.skipped += 1
                continue
            }
            for case let url as URL in iterator {
                try Task.checkCancellation()
                do {
                    let info = try url.resourceValues(forKeys: keys)
                    if info.isSymbolicLink == true || info.isPackage == true { continue }
                    if info.isDirectory == true {
                        if excluded.contains(url.lastPathComponent) { iterator.skipDescendants() }
                        else { samples[url] = FolderExamples(url) }
                        continue
                    }
                    guard info.isRegularFile == true else { continue }
                    if info.ubiquitousItemDownloadingStatus == .notDownloaded { result.skipped += 1; continue }
                    let stamp = try Stamp.read(url)
                    let file = Entry(url: url, stamp: stamp)
                    let parent = url.deletingLastPathComponent()
                    if selected.contains(parent.path) { loose.append(file) }
                    samples[parent, default: FolderExamples(parent)].record(url)
                    if seen.insert(stamp.id).inserted {
                        bySize[stamp.bytes, default: []].append(file)
                        result.counted += 1
                        if result.counted % 512 == 0 { progress("Read " + String(result.counted) + " files…") }
                    }
                } catch { result.skipped += 1 }
            }
        }
        var digests: [Data: [Entry]] = [:]
        let candidates = bySize.values.filter { $0.count > 1 }
        let total = candidates.reduce(0) { $0 + $1.count }
        var checked = 0
        for bucket in candidates {
            for file in bucket {
                if checked % 32 == 0 { progress("Comparing contents · " + String(checked) + " of " + String(total)) }
                checked += 1
                do { let digest = try fingerprint(file); digests[digest, default: []].append(file) }
                catch is CancellationError { throw CancellationError() }
                catch { result.skipped += 1 }
            }
        }
        result.duplicates = digests.compactMap { digest, files in
            guard files.count > 1 else { return nil }
            return Copies(id: digest, files: files.sorted {
                if $0.stamp.modified != $1.stamp.modified { return $0.stamp.modified < $1.stamp.modified }
                return $0.url.path < $1.url.path
            })
        }.sorted {
            if $0.extraBytes != $1.extraBytes { return $0.extraBytes > $1.extraBytes }
            return $0.files[0].url.path < $1.files[0].url.path
        }

        progress("Finding folders for loose files…")
        var wordIndex: [String: Set<URL>] = [:], typeIndex: [String: Set<URL>] = [:]
        let inboxes = Set([FileManager.SearchPathDirectory.desktopDirectory, .downloadsDirectory].compactMap {
            fm.urls(for: $0, in: .userDomainMask).first.map { canonical($0).path }
        })
        for (folder, sample) in samples where !inboxes.contains(folder.path) && fm.isWritableFile(atPath: folder.path) {
            for word in sample.indexedWords { wordIndex[word, default: []].insert(folder) }
            for ext in sample.indexedTypes { typeIndex[ext, default: []].insert(folder) }
        }
        result.loose = try loose.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }.map { file in
            try Task.checkCancellation()
            let words = FolderExamples.words(file.url.deletingPathExtension().lastPathComponent)
            let ext = file.url.pathExtension.lowercased()
            var options = typeIndex[ext] ?? []
            for word in words { options.formUnion(wordIndex[word] ?? []) }
            let parent = file.url.deletingLastPathComponent()
            func available(_ folder: URL) -> Bool {
                var info = stat()
                return folder.path != parent.path && stat(folder.path, &info) == 0 &&
                    info.st_dev == file.stamp.id.device && info.st_mode & S_IFMT == S_IFDIR &&
                    !fm.fileExists(atPath: folder.appendingPathComponent(file.url.lastPathComponent).path)
            }
            let ranked = options.compactMap { folder -> (URL, Double)? in
                guard available(folder), let score = samples[folder]?.score(for: words, extension: ext) else { return nil }
                return (folder, score)
            }.sorted { $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1 }
            if let best = ranked.first, ranked.count == 1 || best.1 > ranked[1].1 {
                return FilingIdea(file: file, folder: best.0, reason: best.1 >= 155 ? "Related names in this folder" : "Similar file types in this folder")
            }
            if let dir = category(file.url), let folder = fm.urls(for: dir, in: .userDomainMask).first,
               available(folder), fm.isWritableFile(atPath: folder.path) {
                return FilingIdea(file: file, folder: folder, reason: "Suggested by file type")
            }
            return FilingIdea(file: file, folder: nil, reason: "Choose a destination")
        }
        return result
    }

    static func move(_ file: Entry, into folder: URL) throws -> Entry {
        try file.check()
        let target = folder.appendingPathComponent(file.url.lastPathComponent)
        guard renamex_np(file.url.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            switch errno {
            case EEXIST: throw ReviewError("“" + target.lastPathComponent + "” already exists in " + folder.lastPathComponent + ".")
            case EXDEV: throw ReviewError("Choose a folder on the same volume.")
            default: throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        return Entry(url: target, stamp: try Stamp.read(target))
    }

    @discardableResult
    static func trash(_ file: Entry, keeping keeper: Entry, digest: Data) throws -> URL? {
        guard file.stamp.id != keeper.stamp.id, try fingerprint(file) == digest,
              try fingerprint(keeper) == digest else { throw ReviewError("The files no longer match.") }
        try file.check()
        try keeper.check()
        var trashed: NSURL?
        try fm.trashItem(at: file.url, resultingItemURL: &trashed)
        return trashed as URL?
    }
}

extension URL {
    var displayPath: String { (path as NSString).abbreviatingWithTildeInPath }
}
