// The automation server's failures (docs/design/mcp.md "Errors", MCP-6): one
// closed code a program switches on, one sentence that names the next step for
// a model, and the code's extra fields. Every throw a tool meets maps here.

import Foundation

/// MCP-6's closed set. A code is never added without a spec row.
public enum MCPErrorCode: String, CaseIterable {
    case noPhone = "no_phone"
    case phoneOffline = "phone_offline"
    case noWindow = "no_window"
    case notReady = "not_ready"
    case staleRef = "stale_ref"
    case offScreen = "off_screen"
    case covered
    case noField = "no_field"
    /// MCP-119: the Phone Mirror of a locked phone (#411).
    case locked
    /// MCP-120: a window whose display shows a secure screen (#410).
    case secure
    /// MCP-126: the window is handed to the person (`ask_person`) until Done.
    case personHasIt = "person_has_it"
    case notFound = "not_found"
    case ambiguous
    case tooManyWindows = "too_many_windows"
    /// MCP-139: another Mac has the app, and an agent never takes it.
    case inUse = "in_use"
    case badURL = "bad_url"
    case badFile = "bad_file"
    case noFrame = "no_frame"
    case notSupported = "not_supported"
    /// MCP-137, MCP-138: a switch the person has not turned on.
    case switchedOff = "switched_off"
    case timeout
    case failed
    /// MCP-128: the shim's own codes, for a call that got no answer from the app.
    case automationOff = "automation_off"
    case appNotRunning = "app_not_running"
    case tooManyClients = "too_many_clients"
    case disconnected
    case connectionLost = "connection_lost"
}

/// MCP-123: where a call was when its bound (MCP-8) passed, on every
/// `timeout` error as `stage` (design/mcp.md "Errors"). A closed set.
public enum MCPTimeoutStage: String, CaseIterable, Sendable {
    /// Waiting for the window's turn (MCP-84) or the phone's read queue (MCP-9).
    case queued
    /// Waiting for the phone to open the window (MCP-41).
    case opening
    /// Waiting for the phone's `ui.settle` (MCP-81).
    case settle
    /// Waiting for the phone's `ui.tree` (MCP-70).
    case read
    /// Sending the input, or waiting for the phone's answer to it (`ui.press`,
    /// `ui.type`, `ui.scroll`, `link.navigate`).
    case input
    /// Waiting for the phone's `drop.result` (MCP-44).
    case drop
}

public struct MCPToolError: Error {
    public let code: MCPErrorCode
    public let message: String
    /// The code's extra fields (design/mcp.md's table), beside code and message.
    public let extra: [String: Any]

    public init(_ code: MCPErrorCode, _ message: String, _ extra: [String: Any] = [:]) {
        self.code = code
        self.message = message
        self.extra = extra
    }

    /// `{"error": {"code", "message", …extra}}`.
    public var object: [String: Any] {
        var error = extra
        error["code"] = code.rawValue
        error["message"] = message
        return ["error": error]
    }
}

extension MCPToolError: Equatable {
    public static func == (lhs: MCPToolError, rhs: MCPToolError) -> Bool {
        MCPJSON.string(lhs.object) == MCPJSON.string(rhs.object)
    }
}

// MARK: - The sentences

extension MCPToolError {
    public static func noWindow(_ id: Int, closed: MCPWindowLedger.Closed? = nil) -> MCPToolError {
        guard let closed else {
            return MCPToolError(.noWindow, "No window \(id). Call list_windows to see what is open.", ["window": id])
        }
        let seconds = Int((Double(closed.closedAgoMs) / 1000).rounded())
        return MCPToolError(.noWindow,
                            "Window \(id) closed \(seconds) s ago: \(closeClause(closed)). Call list_windows to see what is open.",
                            ["window": id, "closed": closed.object])
    }

    /// MCP-53: the clause naming a close's reason and closer.
    private static func closeClause(_ closed: MCPWindowLedger.Closed) -> String {
        switch closed.reason {
        case "app_exited": return "the app exited"
        case "moved_to_phone": return "the app moved to the phone's own screen"
        case "moved_to_computer": return "the app went to another Mac"
        case "phone_closed": return "the phone closed it"
        case "open_failed": return "the phone could not open it"
        case "phone_switched": return "the phone in use changed"
        default:
            switch closed.closedBy {
            case "you": return "you closed it"
            case "another_agent": return "another agent closed it"
            default: return "the person closed it"
            }
        }
    }

    /// MCP-139: `app` is open on the Mac called `mac`; nothing was moved.
    /// `window` names the window that lost it, nil when none is left behind.
    public static func inUse(app: String, mac: String, window: Int? = nil) -> MCPToolError {
        var extra: [String: Any] = ["name": mac]
        if let window { extra["window"] = window }
        return MCPToolError(.inUse, "\(app) is open on \(mac.isEmpty ? "another Mac" : mac). Ask the person to bring it here.",
                            extra)
    }

    public static func phoneOffline(_ phone: String?) -> MCPToolError {
        MCPToolError(.phoneOffline,
                     "\(phone ?? "The phone") is not connected. Wait until phone_status says connected, then try again.")
    }

    public static let noPhone = MCPToolError(
        .noPhone, "No phone is paired with Contigua. Pair one in Contigua's Settings, then try again.")

    /// Phones are paired, but none is the one in use (several, none connected).
    public static func noPhoneInUse(paired: Int) -> MCPToolError {
        MCPToolError(.noPhone,
                     "No phone is in use: \(paired) phones are paired and none is connected. Connect one in Contigua, then call phone_status.")
    }

    public static let appsNotReady = MCPToolError(
        .notReady, "The phone's app list has not arrived yet; try again in a few seconds.")

    public static func notFound(_ query: String) -> MCPToolError {
        MCPToolError(.notFound, "No app on the phone matches \"\(query)\". Call list_apps with a query to find it.")
    }

    public static func ambiguous(_ query: String, matches: [AppInfo]) -> MCPToolError {
        MCPToolError(.ambiguous, "Several apps match \"\(query)\". Pass one of these packages as app.",
                     ["matches": matches.map { ["label": $0.label, "package": $0.pkg] }])
    }

    public static let badURL = MCPToolError(
        .badURL, "That link can't be opened: only http, https, geo, tel and mailto links up to 8 KiB are allowed.")

    public static let badFile = MCPToolError(
        .badFile, "That file can't be sent: it must be an absolute path to a readable regular file of at most \(DropLimits.maxMegabytes) MB.")

    /// `state` is the window's state word (live, offline, …).
    public static func noFrame(window id: Int, state: String) -> MCPToolError {
        let sentence = state == "opening"
            ? "Window \(id) is opening: no picture yet. Try again in a few seconds."
            : "Window \(id) is \(state): no new picture arrived in 2 s. Use ui_tree, or try again."
        return MCPToolError(.noFrame, sentence, ["window": id, "state": state])
    }

    /// MCP-123: `stage` says where the call was when its bound passed.
    public static func timeout(_ phone: String?, stage: MCPTimeoutStage) -> MCPToolError {
        MCPToolError(.timeout,
                     "\(phone ?? "The phone") did not answer in time. Try again; if it keeps failing, check phone_status.",
                     ["stage": stage.rawValue])
    }

    /// MCP-119 (#411): the phone refused the Phone Mirror's read, press or
    /// typing while it is locked. `ref` is the tap's, when there is one.
    public static func locked(window id: Int, ref: String? = nil) -> MCPToolError {
        var fields: [String: Any] = ["window": id]
        if let ref { fields["ref"] = ref }
        return MCPToolError(.locked,
                            "The phone is locked: the Phone Mirror (window \(id)) shows only its lock screen, so nothing was read, pressed or typed there. Use an app window (open_app works while the phone is locked), or ask the person to unlock the phone.",
                            fields)
    }

    /// MCP-120 (#410): the phone refused a read, press or typing on a window
    /// whose display shows a secure screen, which reaches the Mac black.
    public static func secure(window id: Int, ref: String? = nil) -> MCPToolError {
        var fields: [String: Any] = ["window": id]
        if let ref { fields["ref"] = ref }
        return MCPToolError(.secure,
                            "Window \(id) shows a secure screen the app hides from capture, so nothing was read, pressed or typed there. Ask the person to do this step on the phone.",
                            fields)
    }

    /// MCP-126: an agent's call on a window handed to the person: nothing
    /// was read, pressed, typed or closed, and nothing reached the phone.
    public static func personHasIt(window id: Int) -> MCPToolError {
        MCPToolError(.personHasIt,
                     "Window \(id) is the person's until they press Done, so nothing was read, pressed, typed or closed there. Call ask_person on it to wait for them.",
                     ["window": id])
    }

    /// The switch, by the words on it: only the person turns it on.
    public static func switchedOff(_ name: String, in place: String) -> MCPToolError {
        MCPToolError(.switchedOff,
                     "\"\(name)\" is off in \(place), so nothing was read. Only the person can turn it on: ask them if you need it.")
    }

    public static func failed(_ sentence: String, window: Int? = nil) -> MCPToolError {
        MCPToolError(.failed, sentence, window.map { ["window": $0] } ?? [:])
    }
}

// MARK: - Mapping

extension MCPToolError {
    /// Any error a tool threw, as one closed code. `phone` fills a sentence's
    /// blank; it is on-screen content and stays in the result (MCP-14).
    public static func mapping(_ error: Error, phone: String?) -> MCPToolError {
        switch error {
        case let failure as MCPToolError:
            return failure
        case let failure as IntentFailure:
            switch failure {
            case .noPhone, .unknownPhone: return noPhone
            case .choosePhone(let names): return noPhoneInUse(paired: names.count)
            case .phoneNotConnected, .phoneNotReady: return phoneOffline(phone)
            case .phoneNoDnd: return MCPToolError(.notSupported, failure.message)
            case .appNotFound(let query): return notFound(query)
            case .severalApps(let query):
                // This path has no list to give (open_app's own chooseApp
                // does); point at the call that lists them.
                return MCPToolError(.ambiguous,
                    "Several apps match \"\(query)\". Call list_apps with a query to see them.", ["matches": [Any]()])
            case .badLink: return badURL
            case .fileMissing, .fileUnreadable: return badFile
            }
        case let failure as UITreeError:
            switch failure {
            case .notConnected: return phoneOffline(phone)
            case .timedOut: return timeout(phone, stage: .read)
            }
        default:
            return failed("Contigua could not do that. Try again; if it keeps failing, check phone_status.")
        }
    }

    /// MCP-70: the phone's `ui.tree` failure codes.
    public static func uiTreeFailed(code: String?, message: String?, window id: Int, phone: String?) -> MCPToolError {
        switch code {
        case "no_window":
            return noWindow(id)
        case "no_display":
            // The Mac has the window (requireWindow ran first); its display
            // has no accessibility window yet: an app still opening.
            return MCPToolError(.notReady,
                                "Window \(id) has nothing on screen to read yet: its app may still be opening. Try again in a moment.",
                                ["window": id])
        case "not_available", "no_a11y":
            return MCPToolError(.notSupported,
                                "\(phone ?? "The phone") can't read this window's accessibility tree.",
                                ["window": id])
        case "locked":
            return locked(window: id)
        case "secure":
            return secure(window: id)
        default:
            return failed(message ?? "The phone could not read that display's accessibility tree.", window: id)
        }
    }

    /// #162's ref refusals (WIN-79): every refusal but the off-screen one is
    /// `stale_ref`, with #162's sentence kept. nil when the ref resolves.
    /// A `ui.press` the phone refused (MCP-71, MCP-86, MCP-89); nothing was pressed.
    public static func pressRefusal(code: String, ref: String, window id: Int, latestSnapshot: Int?,
                             expect: String?, now: String?, coveredBy: String?) -> MCPToolError {
        var fields: [String: Any] = ["window": id, "ref": ref]
        if let latestSnapshot { fields["snapshot"] = latestSnapshot }
        switch code {
        case "gone", "not_visible":
            guard let latestSnapshot else {
                return MCPToolError(.staleRef, UITreeRefusal.noTree(ref), fields)
            }
            return MCPToolError(.staleRef,
                                "\(ref) is no longer on window \(id): the screen changed after its latest tree (snapshot \(latestSnapshot)). Call ui_tree and use a ref from it.",
                                fields)
        case "changed":
            if let now { fields["now"] = now }
            return MCPToolError(.staleRef,
                                "\(ref) now reads \"\(now ?? "")\", not \"\(expect ?? "")\". Call ui_tree and use the ref it gives.",
                                fields)
        case "off_screen":
            return MCPToolError(.offScreen, UITreeRefusal.offScreen(ref), fields)
        case "covered":
            let cover = coveredBy ?? "window"
            fields["coveredBy"] = cover
            let over = cover == "window" ? "another window" : cover
            return MCPToolError(.covered,
                                "\(ref) is covered by \(over), so nothing was pressed. Close or move what covers it, then call ui_tree.",
                                fields)
        case "no_window":
            return .noWindow(id)
        case "locked":
            return locked(window: id, ref: ref)
        case "secure":
            return secure(window: id, ref: ref)
        default:
            return MCPToolError(.failed, "The phone could not press \(ref) in window \(id).", fields)
        }
    }

    /// MCP-116: `ui_tree`'s `root` names no row in the fresh read. The screen
    /// changed, so the ref is stale: name it, the window and the read.
    public static func rootMissing(ref: String, window id: Int, snapshot: Int?) -> MCPToolError {
        var fields: [String: Any] = ["window": id, "ref": ref]
        if let snapshot { fields["snapshot"] = snapshot }
        let read = snapshot.map { " (snapshot \($0))" } ?? ""
        return MCPToolError(.staleRef,
                            "\(ref) is not in window \(id)'s latest tree\(read): root must name a row from this read. Call ui_tree and use a ref from it.",
                            fields)
    }

    /// A `ui.scroll` the phone refused (MCP-118); nothing scrolled. `gone` is
    /// a tap's `stale_ref`; `not_supported` names what the element cannot do.
    public static func scrollRefusal(code: String, ref: String, window id: Int, latestSnapshot: Int?,
                                     action: String) -> MCPToolError {
        switch code {
        case "gone":
            return pressRefusal(code: code, ref: ref, window: id, latestSnapshot: latestSnapshot,
                                expect: nil, now: nil, coveredBy: nil)
        case "not_supported":
            let message = action == "show"
                ? "\(ref) on window \(id) can't be brought on screen by toRef. Swipe its list with direction instead."
                : "\(ref) on window \(id) is no list that scrolls. Use mode: \"page\" with the ref of a row marked scroll in ui_tree, or swipe without mode."
            return MCPToolError(.notSupported, message, ["window": id, "ref": ref])
        case "no_window":
            return .noWindow(id)
        case "locked":
            return locked(window: id, ref: ref)
        case "secure":
            return secure(window: id, ref: ref)
        default:
            return MCPToolError(.failed, "The phone could not scroll \(ref) in window \(id).", ["window": id, "ref": ref])
        }
    }

    public static func tapRefusal(_ resolution: UITreeResolution, ref: String, window id: Int) -> MCPToolError? {
        switch resolution {
        case .placed(_, let placed):
            guard placed.point == nil || placed.off else { return nil }
            return MCPToolError(.offScreen, UITreeRefusal.offScreen(ref), ["window": id, "ref": ref])
        case .stale(let stale, let snapshot, let latest):
            return MCPToolError(.staleRef, UITreeRefusal.stale(ref: stale, snapshot: snapshot, latest: latest),
                                ["window": id, "ref": ref, "snapshot": latest])
        case .noTree:
            return MCPToolError(.staleRef, UITreeRefusal.noTree(ref), ["window": id, "ref": ref])
        }
    }
}

// MARK: - JSON

/// JSON text with sorted keys and shortest round-trip numbers: a 0.651 prints
/// as 0.651, never as 17 digits (the `UITree.encoded` rule, WIN-79).
public enum MCPJSON {
    public static func string(_ value: Any) -> String {
        var out = ""
        write(value, into: &out)
        return out
    }

    public static func data(_ value: Any) -> Data { Data(string(value).utf8) }

    private static func write(_ value: Any, into out: inout String) {
        switch value {
        case let dictionary as [String: Any]:
            out += "{"
            for (index, key) in dictionary.keys.sorted().enumerated() {
                if index > 0 { out += "," }
                writeString(key, into: &out)
                out += ":"
                write(dictionary[key] as Any, into: &out)
            }
            out += "}"
        case let array as [Any]:
            out += "["
            for (index, element) in array.enumerated() {
                if index > 0 { out += "," }
                write(element, into: &out)
            }
            out += "]"
        case let string as String:
            writeString(string, into: &out)
        case is NSNull:
            out += "null"
        case let number as NSNumber:
            if MCPValue.isBool(number) {
                out += number.boolValue ? "true" : "false"
            } else if CFNumberIsFloatType(number) {
                let double = number.doubleValue
                guard double.isFinite else {
                    out += "null"
                    return
                }
                if double == double.rounded(), abs(double) < 1e15 {
                    out += String(Int64(double))
                } else {
                    out += "\(double)"
                }
            } else {
                out += number.stringValue
            }
        default:
            // A nil that reached a dictionary as Any, or a value with no JSON form.
            let mirror = Mirror(reflecting: value)
            if mirror.displayStyle == .optional {
                if let wrapped = mirror.children.first?.value {
                    write(wrapped, into: &out)
                } else {
                    out += "null"
                }
            } else {
                // A Date, a struct or another type with no JSON form reached an
                // answer: a schema's non-null field would silently become null.
                assertionFailure("MCPJSON: no JSON form for \(type(of: value))")
                out += "null"
            }
        }
    }

    private static func writeString(_ string: String, into out: inout String) {
        out += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{8}": out += "\\b"
            case "\u{c}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}
