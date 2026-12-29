// The MCP stdio shim (docs/design/mcp.md "Transport"): what an MCP client runs.
// It answers `initialize`, `ping` and, while unlinked, `tools/list` itself, and
// links to Contigua's private socket on the first `tools/call`, so it outlives
// the app and every failure is an answer the model can read. When it links,
// when it gives up and what it answers is one pure machine, `MCPShimLink`
// (ContiguaCore, MCP-128); this file is its stdin, stdout and socket.
//
// It never opens Contigua and never sends a call twice. It logs nothing: the
// lines carry on-screen content and typed text (MCP-14).
//
// Built by SwiftPM as `contigua-mcp`; bundle.sh copies it into Contents/Helpers.

import ContiguaCore
import Darwin
import Foundation

private let settingSentence = "Turn on Settings › AI agents in Contigua on this Mac."

private func usage() -> String {
    let lines = [
        "contigua-mcp — connects an MCP client's stdio to Contigua's automation socket.",
        "",
        "usage: contigua-mcp [--profile NAME]",
        "",
        "  --profile NAME  use NAME's socket (default: \"default\"); NAME is 1-32 of",
        "                  a-z, 0-9 and -.",
        "  --help, -h      print this usage and exit.",
        "",
        "The MCP client configuration line:",
        "  {\"command\": \"/Applications/Contigua.app/Contents/Helpers/contigua-mcp\"}",
        "For a named profile add \"args\": [\"--profile\", \"NAME\"].",
        "",
        "Socket paths:",
        "  ~/Library/Application Support/Contigua/mcp.sock          (default profile)",
        "  ~/Library/Application Support/Contigua-<profile>/mcp.sock (any other profile)",
        "",
        settingSentence,
    ]
    return lines.joined(separator: "\n")
}

private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return true }
        var offset = 0
        while offset < raw.count {
            let written = write(fd, base.advanced(by: offset), raw.count - offset)
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { return false }
            offset += written
        }
        return true
    }
}

private func writeStderr(_ message: String) {
    _ = writeAll(STDERR_FILENO, Data((message + "\n").utf8))
}

/// The reason, then the usage, on stderr (MCP-12).
private func failUsage(_ reason: String) -> Never {
    writeStderr("contigua-mcp: \(reason)\n" + usage())
    exit(1)
}

/// Read `fd` to its end, handing over each line without its newline. A line
/// over `cap` is dropped and handed over as nil.
private func readLines(_ fd: Int32, cap: Int, _ each: (Data?) -> Void) {
    var bytes = [UInt8](repeating: 0, count: 65536)
    var line = Data()
    var tooLong = false
    while true {
        let count = read(fd, &bytes, bytes.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return }
        var rest = bytes[0..<count]
        while let newline = rest.firstIndex(of: 0x0A) {
            line.append(contentsOf: rest[rest.startIndex..<newline])
            rest = rest[(newline + 1)...]
            if line.last == 0x0D { line.removeLast() }
            if tooLong || line.count > cap {
                each(nil)
            } else if !line.isEmpty {
                each(line)
            }
            line = Data()
            tooLong = false
        }
        if !tooLong { line.append(contentsOf: rest) }
        if line.count > cap {
            tooLong = true
            line = Data()
        }
    }
}

/// How many lines the stdin thread has read, for the fence (MCP-128): a call
/// counted before the loss was answered was written without knowing of it.
private final class LineCount: @unchecked Sendable {
    private let lock = NSLock()
    private var lines = 0
    var now: Int { lock.withLock { lines } }
    func next() -> Int {
        lock.withLock {
            lines += 1
            return lines
        }
    }
}

/// Runs `MCPShimLink`. Everything here happens on `queue`.
private final class Shim: @unchecked Sendable {
    let queue = DispatchQueue(label: "app.contigua.mcp.shim")  // gcd: one serial order for lines from two blocking reader threads
    private let profile: Profile
    private let count: LineCount
    private var link = MCPShimLink()
    private var tools = MCPShimTools()
    private var socketFD: Int32 = -1
    /// Which connection a socket thread reads for: a line from an old one is dropped.
    private var generation = 0
    /// The shim's own `tools/list` on each link, to compare with what the client was shown.
    private let probeID = MCPID.string("contigua-mcp:tools")
    private let bundle: [String: Any]?

    init(profile: Profile, count: LineCount) {
        self.profile = profile
        self.count = count
        // Contents/Helpers/contigua-mcp → Contents/Info.plist: a helper has no
        // bundle of its own to name a version.
        let contents = Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
        bundle = contents.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Info.plist")) as? [String: Any] }
    }

    // MARK: Lines in

    func client(_ line: Data?, seq: Int) {
        guard let line else { return toClient(MCPDispatcher.oversizedLine) }
        switch MCPDispatcher.route(line, version: MCPProtocol.appVersion(bundle)) {
        case .ignore: break
        case .answer(let reply): toClient(reply)
        case .list(let id): feed(.list(id: id, line: line))
        case .call(let id): feed(.call(MCPShimLink.Call(id: id, line: line, seq: seq)))
        case .cancel(let id): feed(.cancel(id: id, line: line))
        }
    }

    private func app(_ line: Data, generation: Int) {
        guard generation == self.generation else { return }
        switch MCPDispatcher.reply(line) {
        case .closing(let reason): feed(.closing(reason))
        case .reply(probeID):
            if tools.isStale(line) { toClient(MCPShimTools.changedLine) }
        case .reply(let id): feed(.reply(id: id, line: line + Data("\n".utf8)))
        }
    }

    // MARK: The machine

    func feed(_ event: MCPShimLink.Event) {
        let (next, actions) = MCPShimLink.step(link, event)
        link = next
        for action in actions { run(action) }
    }

    private func run(_ action: MCPShimLink.Action) {
        switch action {
        case .connect: feed(connect().map { .connectFailed($0) } ?? .connected)
        case .relay(let line):
            // A failed write is the app gone: the socket thread's EOF says so.
            _ = writeAll(socketFD, line + Data("\n".utf8))
        case .write(let line):
            tools.answered(line)
            toClient(line)
        case .answerList(let id):
            let line = MCPDispatcher.list(id: id, devTools: false)
            tools.answered(line)
            toClient(line)
        case .fail(let id, let code, let sent):
            toClient(MCPDispatcher.failed(id: id, .link(code, sent)))
        case .fence: feed(.fenced(upTo: count.now))
        case .closeLink:
            generation += 1
            shutdown(socketFD, SHUT_RDWR)  // its reader thread sees EOF and closes it
            socketFD = -1
        case .exit(let sentence):
            if let sentence { writeStderr("contigua-mcp: \(sentence)") }
            exit(sentence == nil ? 0 : 1)
        }
    }

    private func toClient(_ line: Data) {
        // The client is gone: nobody is left to answer.
        if !writeAll(STDOUT_FILENO, line) { exit(0) }
    }

    // MARK: The socket

    /// nil when linked; otherwise why not.
    private func connect() -> MCPErrorCode? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .appNotRunning }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let name = Array(profile.supportDirectoryUrl.appendingPathComponent("mcp.sock").path.utf8)
        // A path too long is one the app could not listen on either.
        guard name.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return .appNotRunning
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }
        guard connected == 0 else {
            close(fd)
            return isEnabled ? .appNotRunning : .automationOff
        }
        socketFD = fd
        let generation = self.generation
        Thread.detachNewThread { [self] in
            readLines(fd, cap: .max) { line in
                guard let line else { return }
                queue.async { self.app(line, generation: generation) }
            }
            queue.async {
                if generation == self.generation { self.feed(.eof) }
                close(fd)
            }
        }
        var probe: [String: Any] = ["jsonrpc": "2.0", "method": "tools/list"]
        if case .string(let id) = probeID { probe["id"] = id }
        _ = writeAll(fd, MCPJSON.data(probe) + Data("\n".utf8))
        return nil
    }

    /// The profile's Settings › AI agents switch, as the app stores it.
    private var isEnabled: Bool {
        let domain = (profile.defaultsDomain ?? bundle?["CFBundleIdentifier"] as? String ?? Profile.bundleId) as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesGetAppBooleanValue(MCPProtocol.enabledKey as CFString, domain, nil)
    }
}

@main
private enum Main {
    static func main() {
        // --help and -h exit 0 without connecting; an unknown argument or a bad
        // --profile exits 1 with the usage (MCP-12).
        var name = Profile.defaultName
        var arguments = CommandLine.arguments.dropFirst()
        while let argument = arguments.popFirst() {
            switch argument {
            case "--help", "-h":
                _ = writeAll(STDOUT_FILENO, Data((usage() + "\n").utf8))
                exit(0)
            case "--profile":
                guard let value = arguments.popFirst() else { failUsage("--profile needs a name") }
                name = value
            default:
                failUsage("unknown argument \(argument)")
            }
        }
        guard let profile = Profile(name: name) else { failUsage("--profile takes 1-32 of a-z, 0-9 and -") }
        signal(SIGPIPE, SIG_IGN)

        let count = LineCount()
        let shim = Shim(profile: profile, count: count)
        Thread.detachNewThread {
            readLines(STDIN_FILENO, cap: MCPProtocol.maxLineBytes) { line in
                let seq = count.next()
                shim.queue.async { shim.client(line, seq: seq) }
            }
            shim.queue.async { shim.feed(.stdinEOF) }
        }
        dispatchMain()
    }
}
