import Foundation

let fixtures = Bundle.module.resourceURL!.appendingPathComponent("Fixtures")

func withWorkspace(_ body: (URL, URL) throws -> Void) throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: directory) }
    let root = directory.appendingPathComponent("Knowledge")
    try fm.copyItem(at: fixtures, to: root)
    try body(root, directory.appendingPathComponent("index.sqlite"))
}
