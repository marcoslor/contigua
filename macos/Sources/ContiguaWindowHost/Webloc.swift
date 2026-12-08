// The link inside a `.webloc` file (Safari drags a link out as one): the
// Services and scheme inputs (OpenLink.swift) and a stream window's drop
// (SHARE-11) read it through this one reader.

import Foundation

public enum Webloc: Sendable {
    /// The link a `.webloc` file holds, when it passes SHARE-7; nil otherwise.
    public static func link(at file: URL) -> String? {
        guard file.pathExtension.lowercased() == "webloc",
              let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return LinkPolicy.validate(plist["URL"] as? String)
    }
}
