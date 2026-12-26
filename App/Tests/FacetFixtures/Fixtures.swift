import Foundation

package enum Fixtures {
    private static let resources = Bundle.module.resourceURL!
    package static let root = resources.appendingPathComponent("Fixtures", isDirectory: true)
    package static let agent = resources.appendingPathComponent("fake-agent")
}
