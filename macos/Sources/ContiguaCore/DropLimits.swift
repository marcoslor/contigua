// The drop's size cap, shared by FileDrop, the intents and the MCP errors.

import Foundation

/// The wire's caps (docs/PROTOCOL.md "Drop Mac → phone").
public enum DropLimits {
    public static let maxBytes = 200 * 1024 * 1024
    public static var maxMegabytes: Int { maxBytes / (1024 * 1024) }
    /// Tests shorten the cap instead of writing a 200 MB file.
    public static var testCap: Int?
    /// The cap checks read this, so a test's small file can be "too large".
    public static var current: Int { testCap ?? maxBytes }
}
