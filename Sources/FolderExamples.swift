import Foundation

// A bounded, in-memory sample of filenames. Reading directory entries never opens file contents.
struct FolderExamples {
    let folder: URL
    private var extensions: [String: Int] = [:]
    private var namesByWord: [String: Set<Int>] = [:]
    private var fileCount = 0
    private let folderWords: Set<String>

    private static let generic: Set<String> = [
        "the", "and", "for", "from", "untitled", "copy", "final", "draft", "version", "edit", "edited",
        "new", "old", "export", "exports", "project", "audio", "video", "photo", "image", "img", "dsc",
        "file", "document", "recording", "track", "mix", "master", "render", "take", "wav", "mp3", "pdf"
    ]

    static func words(_ name: String) -> Set<String> {
        let text = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(tokens.filter { word in
            word.count >= 3 && word.contains(where: { $0.isLetter }) &&
            !generic.contains(word) && !(word.first == "v" && word.dropFirst().allSatisfy { $0.isNumber })
        })
    }

    init(_ folder: URL) {
        self.folder = folder
        folderWords = Self.words(folder.lastPathComponent)
    }

    func score(for words: Set<String>, extension ext: String) -> Double? {
        var matches: [Int: Int] = [:]
        for word in words {
            for id in namesByWord[word] ?? [] { matches[id, default: 0] += 1 }
        }
        let extCount = extensions[ext, default: 0]
        let folderMatches = folderWords.intersection(words).count
        let strongest = matches.values.max() ?? 0
        if strongest > 0 || folderMatches > 0 {
            return 155 + Double(min(strongest, 4) * 10 + min(folderMatches, 3) * 7 +
                                min(matches.count, 4) * 2 + min(extCount, 4))
        }
        // A folder with a consistent file type is a useful fallback even for a new filename.
        if !ext.isEmpty, extCount >= 3, Double(extCount) / Double(max(1, fileCount)) >= 0.7 {
            return 90 + Double(min(extCount, 7))
        }
        return nil
    }

    // One pass over the user's selected folders supplies both the scan and the sample.
    mutating func record(_ file: URL) {
        let id = fileCount
        fileCount += 1
        extensions[file.pathExtension.lowercased(), default: 0] += 1
        if id < 128 {
            for word in Self.words(file.deletingPathExtension().lastPathComponent) {
                namesByWord[word, default: []].insert(id)
            }
        }
    }

    var indexedWords: Set<String> { Set(namesByWord.keys).union(folderWords) }
    var indexedTypes: [String] { extensions.compactMap { $0.value >= 3 ? $0.key : nil } }
}
