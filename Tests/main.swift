import Foundation
import Darwin

let fm = FileManager.default
let sandbox = Organizer.canonical(fm.temporaryDirectory).appendingPathComponent("TidyReview-tests-" + UUID().uuidString, isDirectory: true)
func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw ReviewError(message) }
}
func rejects(_ action: () throws -> Void, _ description: String) throws {
    do { try action() } catch { return }
    throw ReviewError("Unexpected success: " + description)
}
func file(_ path: String, _ data: Data) throws -> URL {
    let url = sandbox.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    return url
}
func scan(_ roots: [URL]) throws -> Review {
    try Organizer.scan(roots: roots) { _ in }
}
func idea(_ result: Review, _ url: URL) throws -> FilingIdea {
    guard let item = result.loose.first(where: { $0.id.path == url.path }) else {
        throw ReviewError("Missing loose file: " + url.path)
    }
    return item
}
func checks() throws {
    try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: sandbox) }
    let source = try file("Atlas mix v4.wav", Data("current atlas".utf8))
    let atlas = try file("Studio A/Atlas mix v1.wav", Data("old atlas".utf8))
    let beacon = try file("Beacon mix v4.wav", Data("current beacon".utf8))
    let previous = try file("Studio B/Beacon mix v1.wav", Data("old beacon".utf8))
    let sourceDirectory = atlas.deletingLastPathComponent()
    let prefix = Data(repeating: 42, count: 1_048_576)
    let first = try file("Original.bin", prefix + Data([1]))
    let copy = try file("Studio B/Renamed.bin", prefix + Data([1]))
    _ = try file("Studio A/Original.bin", prefix + Data([2]))
    let hard = sandbox.appendingPathComponent("Studio B/Link.bin")
    try check(link(first.path, hard.path) == 0, "Could not create hard link")
    try fm.createSymbolicLink(at: sandbox.appendingPathComponent("Alias.bin"), withDestinationURL: first)
    _ = try file(".hidden.bin", prefix + Data([1]))
    _ = try file("Hidden.app/Contents/test", prefix + Data([1]))
    _ = try file("node_modules/example", prefix + Data([1]))
    _ = try file("Empty1", Data())
    _ = try file("Empty2", Data())
    let r = try scan([sandbox])
    try check(r.counted == 9, "Unexpected scan count: " + String(r.counted))
    try check(r.duplicates.count == 2, "Expected two duplicate groups, including empty files")
    guard let group = r.duplicates.first(where: { $0.files.contains(where: { $0.url.path == copy.path }) }) else { throw ReviewError("Renamed copy missing") }
    try check(group.files.count == 2 && group.extraBytes == prefix.count + 1, "Alias counted or different content grouped")
    try check(r.loose.count == 5, "Nested files appeared as loose")
    let ri = try idea(r, source)
    try check(ri.folder?.path == sourceDirectory.path, "Did not match Atlas project")
    try check(try idea(r, beacon).folder?.path == previous.deletingLastPathComponent().path, "Did not match Beacon project")
    let nested = try scan([sandbox, sourceDirectory])
    try check(nested.counted == r.counted && nested.loose.count == r.loose.count + 2, "Incorrect overlapping scan")
    try check(try idea(nested, source).folder?.path == sourceDirectory.path, "Selected project folder was excluded from suggestions")
    let moved = try Organizer.move(ri.file, into: sourceDirectory)
    try check(!fm.fileExists(atPath: source.path) && fm.fileExists(atPath: moved.url.path), "Move failed")
    let restored = try Organizer.move(moved, into: sandbox)
    let occupied = try file("Studio A/Atlas mix v4.wav", Data("existing file".utf8))
    try rejects({ _ = try Organizer.move(restored, into: sourceDirectory) }, "overwrite")
    try check(try Data(contentsOf: occupied) == Data("existing file".utf8), "Overwrote existing file")
    try Data("modified after scan".utf8).write(to: source)
    try rejects({ _ = try Organizer.move(restored, into: previous.deletingLastPathComponent()) }, "move after edit")

    let trashFolder = sandbox.appendingPathComponent("Trash verification", isDirectory: true)
    let original = try file("Trash verification/Keep", Data("disposable copy".utf8))
    let trashable = try file("Trash verification/TidyReview-test-" + UUID().uuidString, Data("disposable copy".utf8))
    let g = try scan([trashFolder]).duplicates[0]
    guard let keeper = g.files.first(where: { $0.url.path == original.path }),
          let extra = g.files.first(where: { $0.url.path == trashable.path }) else { throw ReviewError("Missing trash fixture") }
    try rejects({ _ = try Organizer.trash(keeper, keeping: keeper, digest: g.id) }, "trash only copy")
    guard let trashed = try Organizer.trash(extra, keeping: keeper, digest: g.id) else { throw ReviewError("Missing Trash result") }
    try fm.moveItem(at: trashed, to: trashable)
    try check(fm.fileExists(atPath: keeper.url.path) && (try? Data(contentsOf: trashable)) == Data("disposable copy".utf8), "Keeper or trashed contents lost")
    let fresh = Entry(url: trashable, stamp: try Stamp.read(trashable))
    try Data("changed content".utf8).write(to: original)
    try rejects({ _ = try Organizer.trash(fresh, keeping: keeper, digest: g.id) }, "changed keeper")
    try fm.removeItem(at: original)
    try rejects({ _ = try Organizer.trash(fresh, keeping: keeper, digest: g.id) }, "missing keeper")
    try check(fm.fileExists(atPath: trashable.path), "Removed remaining copy")
    print("Passed duplicate detection, folder suggestions, overlapping scopes, move, undo, collision and Trash checks.")
}
do { try checks() } catch { fputs("FAILED: " + error.localizedDescription + "\n", stderr); exit(1) }
