import ContiguaCore
import XCTest

/// [SHARE-21] Paste from Phone's machine: every state and event.
final class ClipPullMachineTests: XCTestCase {
    private let png = Data([0x89, 0x50, 0x4E, 0x47])

    /// A machine in `.awaiting(seq: 1)` with its result timer armed (token 1).
    private func awaiting() -> ClipPullMachine {
        var machine = ClipPullMachine()
        _ = machine.handle(.request(online: true))
        return machine
    }

    /// A machine in `.receiving(seq: 1, id: 9)` with its image timer armed (token 2).
    private func receiving() -> ClipPullMachine {
        var machine = awaiting()
        _ = machine.handle(.result(seq: 1, .image(id: 9, mime: "image/png", size: 4)))
        return machine
    }

    func testIdleRequestOnlineSendsAndArmsTheTimer() {
        var machine = ClipPullMachine()
        XCTAssertEqual(machine.handle(.request(online: true)),
                       [.send(seq: 1), .armTimer(token: 1, seconds: ClipPullMachine.resultTimeout)])
        XCTAssertEqual(machine.state, .awaiting(seq: 1))
        XCTAssertTrue(machine.isBusy)
        XCTAssertEqual(machine.logState, "awaiting(1)")
    }

    func testIdleRequestOfflineSaysConnect() {
        var machine = ClipPullMachine()
        XCTAssertEqual(machine.handle(.request(online: false)), [.show(.offline)])
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.lastSeq, 0, "an offline request used a seq")
    }

    func testARequestWhileBusyIsIgnored() {
        var waiting = awaiting()
        XCTAssertEqual(waiting.handle(.request(online: true)), [])
        XCTAssertEqual(waiting.state, .awaiting(seq: 1))
        var busy = receiving()
        XCTAssertEqual(busy.handle(.request(online: true)), [])
        XCTAssertEqual(busy.state, .receiving(seq: 1, id: 9))
    }

    func testTextResultWritesAndSaysCopied() {
        var machine = awaiting()
        XCTAssertEqual(machine.handle(.result(seq: 1, .text("synthetic"))),
                       [.writeText("synthetic"), .show(.copied)])
        XCTAssertEqual(machine.state, .idle)
        // The next pull takes the next seq.
        XCTAssertEqual(machine.handle(.request(online: true)).first, .send(seq: 2))
    }

    func testImageResultReceivesThenWrites() {
        var machine = awaiting()
        XCTAssertEqual(machine.handle(.result(seq: 1, .image(id: 9, mime: "image/png", size: 4))),
                       [.beginImage(id: 9, mime: "image/png", size: 4),
                        .armTimer(token: 2, seconds: ClipPullMachine.imageTimeout)])
        XCTAssertEqual(machine.state, .receiving(seq: 1, id: 9))
        XCTAssertEqual(machine.handle(.imageEnded(id: 9, image: png, mime: "image/png")),
                       [.writeImage(png, mime: "image/png"), .show(.copied)])
        XCTAssertEqual(machine.state, .idle)
    }

    func testEveryRefusalKindHasItsLine() {
        let expected: [ClipPullKind: ClipPullNotice] = [
            .sensitive: .sensitive, .none: .nothing, .tooLarge: .tooLarge, .unavailable: .unavailable,
        ]
        for (kind, notice) in expected {
            var machine = awaiting()
            XCTAssertEqual(machine.handle(.result(seq: 1, .refused(kind))), [.show(notice)], "\(kind)")
            XCTAssertEqual(machine.state, .idle)
        }
    }

    func testAStaleSeqIsIgnored() {
        var machine = awaiting()
        XCTAssertEqual(machine.handle(.result(seq: 0, .text("old"))), [])
        XCTAssertEqual(machine.state, .awaiting(seq: 1))
        var busy = receiving()
        XCTAssertEqual(busy.handle(.result(seq: 1, .text("again"))), [])
        XCTAssertEqual(busy.handle(.imageEnded(id: 8, image: png, mime: "image/png")), [],
                       "another image's end finished the pull")
        XCTAssertEqual(busy.state, .receiving(seq: 1, id: 9))
        // An image end before any image result belongs to the background sync.
        XCTAssertEqual(machine.handle(.imageEnded(id: 9, image: png, mime: "image/png")), [])
    }

    func testTimeoutInEveryBusyState() {
        var waiting = awaiting()
        XCTAssertEqual(waiting.handle(.timeout(token: 1)), [.show(.timedOut)])
        XCTAssertEqual(waiting.state, .idle)

        var busy = receiving()
        // The result timer's token is stale once the image timer is armed.
        XCTAssertEqual(busy.handle(.timeout(token: 1)), [])
        XCTAssertEqual(busy.state, .receiving(seq: 1, id: 9))
        XCTAssertEqual(busy.handle(.timeout(token: 2)), [.discardImage, .show(.timedOut)])
        XCTAssertEqual(busy.state, .idle)

        var answered = awaiting()
        _ = answered.handle(.result(seq: 1, .refused(.none)))
        XCTAssertEqual(answered.handle(.timeout(token: 1)), [], "a pull that ended timed out")
    }

    func testSessionEndInEveryBusyState() {
        var waiting = awaiting()
        XCTAssertEqual(waiting.handle(.sessionEnded), [.show(.disconnected)])
        XCTAssertEqual(waiting.state, .idle)
        var busy = receiving()
        XCTAssertEqual(busy.handle(.sessionEnded), [.discardImage, .show(.disconnected)])
        XCTAssertEqual(busy.state, .idle)
    }

    func testABadImageSaysCouldNotRead() {
        var machine = receiving()
        XCTAssertEqual(machine.handle(.imageEnded(id: 9, image: nil, mime: "")), [.show(.unavailable)])
        XCTAssertEqual(machine.state, .idle)
        var empty = receiving()
        XCTAssertEqual(empty.handle(.imageEnded(id: 9, image: Data(), mime: "image/png")), [.show(.unavailable)])
    }

    func testEventsInIdleDoNothing() {
        var machine = ClipPullMachine()
        XCTAssertEqual(machine.handle(.result(seq: 1, .text("late"))), [])
        XCTAssertEqual(machine.handle(.imageEnded(id: 1, image: png, mime: "image/png")), [])
        XCTAssertEqual(machine.handle(.timeout(token: 0)), [])
        XCTAssertEqual(machine.handle(.sessionEnded), [])
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.logState, "idle")
    }

    // MARK: An agent's read (MCP-138)

    /// A machine in `.reading(seq: 1)` with its result timer armed (token 1).
    private func reading() -> ClipPullMachine {
        var machine = ClipPullMachine()
        _ = machine.handle(.read(online: true))
        return machine
    }

    func testAnAgentsReadAsksForTextAndWritesNothing_MCP138() {
        var machine = ClipPullMachine()
        XCTAssertEqual(machine.handle(.read(online: true)),
                       [.sendTextOnly(seq: 1), .armTimer(token: 1, seconds: ClipPullMachine.resultTimeout)])
        XCTAssertEqual(machine.state, .reading(seq: 1))
        XCTAssertTrue(machine.isBusy)
        XCTAssertEqual(machine.logState, "reading(1)")
        XCTAssertEqual(machine.handle(.result(seq: 1, .text("synthetic"))), [.deliver(.text("synthetic"))])
        XCTAssertEqual(machine.state, .idle)
    }

    func testEveryEndOfAnAgentsReadIsDelivered_MCP138() {
        for kind in [ClipPullKind.sensitive, .none, .tooLarge, .unavailable] {
            var machine = reading()
            XCTAssertEqual(machine.handle(.result(seq: 1, .refused(kind))), [.deliver(.refused(kind))], "\(kind)")
            XCTAssertEqual(machine.state, .idle)
        }
        var image = reading()
        XCTAssertEqual(image.handle(.result(seq: 1, .image(id: 9, mime: "image/png", size: 4))),
                       [.deliver(.refused(.none))], "an image nobody asked for is no text")
        var late = reading()
        XCTAssertEqual(late.handle(.timeout(token: 1)), [.deliver(.timedOut)])
        XCTAssertEqual(late.state, .idle)
        var ended = reading()
        XCTAssertEqual(ended.handle(.sessionEnded), [.deliver(.disconnected)])
        XCTAssertEqual(ended.state, .idle)
        var offline = ClipPullMachine()
        XCTAssertEqual(offline.handle(.read(online: false)), [.deliver(.disconnected)])
        XCTAssertEqual(offline.lastSeq, 0, "an offline read used a seq")
    }

    func testWhatAnAgentsReadIgnores_MCP138() {
        var machine = reading()
        XCTAssertEqual(machine.handle(.result(seq: 0, .text("old"))), [])
        XCTAssertEqual(machine.handle(.timeout(token: 0)), [])
        XCTAssertEqual(machine.handle(.imageEnded(id: 9, image: png, mime: "image/png")), [])
        XCTAssertEqual(machine.handle(.read(online: true)), [])
        XCTAssertEqual(machine.state, .reading(seq: 1))
        var waiting = awaiting()
        XCTAssertEqual(waiting.handle(.read(online: true)), [])
        XCTAssertEqual(waiting.state, .awaiting(seq: 1))
        var busy = receiving()
        XCTAssertEqual(busy.handle(.read(online: true)), [])
        XCTAssertEqual(busy.state, .receiving(seq: 1, id: 9))
    }

    /// The person's own Paste from Phone is never lost to an agent's read.
    func testAPasteDuringAnAgentsReadRunsNext_MCP138() {
        var machine = reading()
        XCTAssertEqual(machine.handle(.request(online: true)), [])
        XCTAssertTrue(machine.pasteNext)
        XCTAssertEqual(machine.handle(.result(seq: 1, .text("synthetic"))),
                       [.deliver(.text("synthetic")), .send(seq: 2),
                        .armTimer(token: 2, seconds: ClipPullMachine.resultTimeout)])
        XCTAssertEqual(machine.state, .awaiting(seq: 2))
        XCTAssertFalse(machine.pasteNext)

        var late = reading()
        _ = late.handle(.request(online: true))
        XCTAssertEqual(late.handle(.timeout(token: 1)).prefix(2), [.deliver(.timedOut), .send(seq: 2)])

        var ended = reading()
        _ = ended.handle(.request(online: true))
        XCTAssertEqual(ended.handle(.sessionEnded), [.deliver(.disconnected), .show(.disconnected)])
        XCTAssertFalse(ended.pasteNext)
    }

    func testTheReplyParseRefusesWhatItCannotWrite() {
        typealias Reply = ClipPullMachine.Reply
        XCTAssertEqual(Reply.parse(kind: "text", text: "hi", id: nil, mime: nil, size: nil), .text("hi"))
        XCTAssertEqual(Reply.parse(kind: "text", text: nil, id: nil, mime: nil, size: nil), .refused(.unavailable))
        XCTAssertEqual(Reply.parse(kind: "text", text: "", id: nil, mime: nil, size: nil), .refused(.none))
        XCTAssertEqual(Reply.parse(kind: "text", text: String(repeating: "x", count: ClipPullMachine.maxTextBytes + 1),
                                   id: nil, mime: nil, size: nil), .refused(.tooLarge))
        XCTAssertEqual(Reply.parse(kind: "image", text: nil, id: 3, mime: "image/jpeg", size: 10),
                       .image(id: 3, mime: "image/jpeg", size: 10))
        XCTAssertEqual(Reply.parse(kind: "image", text: nil, id: 3, mime: "image/gif", size: 10), .refused(.unavailable))
        XCTAssertEqual(Reply.parse(kind: "image", text: nil, id: 0, mime: "image/png", size: 10), .refused(.unavailable))
        XCTAssertEqual(Reply.parse(kind: "image", text: nil, id: 3, mime: "image/png",
                                   size: ClipPullMachine.maxImageBytes + 1), .refused(.tooLarge))
        XCTAssertEqual(Reply.parse(kind: "too_large", text: nil, id: nil, mime: nil, size: nil), .refused(.tooLarge))
        XCTAssertEqual(Reply.parse(kind: "sensitive", text: nil, id: nil, mime: nil, size: nil), .refused(.sensitive))
        XCTAssertEqual(Reply.parse(kind: "junk", text: nil, id: nil, mime: nil, size: nil), .refused(.unavailable))
        XCTAssertEqual(Reply.parse(kind: nil, text: nil, id: nil, mime: nil, size: nil), .refused(.unavailable))
    }

    func testTheLinesAreTheSpecCopy() {
        XCTAssertEqual(ClipPullNotice.copied.line(phoneName: "Pixel"), "Copied from Pixel.")
        XCTAssertEqual(ClipPullNotice.nothing.line(phoneName: "Pixel"), "Nothing on the phone's clipboard.")
        XCTAssertEqual(ClipPullNotice.sensitive.line(phoneName: "Pixel"),
                       "That's marked private, so it didn't leave your phone.")
        XCTAssertEqual(ClipPullNotice.tooLarge.line(phoneName: "Pixel"), "That's too large to paste from your phone.")
        XCTAssertEqual(ClipPullNotice.unavailable.line(phoneName: "Pixel"), "Couldn't read your phone's clipboard.")
        XCTAssertEqual(ClipPullNotice.timedOut.line(phoneName: "Pixel"), "Your phone didn't answer in time.")
        XCTAssertEqual(ClipPullNotice.disconnected.line(phoneName: "Pixel"),
                       "Your phone disconnected before it answered.")
        XCTAssertEqual(ClipPullNotice.offline.line(phoneName: "Pixel"), "Connect your phone to paste from it.")
    }
}
