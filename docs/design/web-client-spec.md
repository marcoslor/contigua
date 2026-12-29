# Web client: requirements

> **Status: accepted; the phone's half is not built** (2026-12-29, #560). The rows of the web client that need the phone (#563). What
> is built is in [docs/specs/web.md](../specs/web.md), with the purpose, the stories and the conventions; each row here moves there
> in the commit that builds it, with the test that names it.

Prefix: `WEB`. With it: [web-client.md](web-client.md), [PROTOCOL.md](../PROTOCOL.md), [THREAT-MODEL.md](../THREAT-MODEL.md).

## Requirements

### Meeting the phone

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-2 | WHEN the person points the phone's own camera at the QR and opens the link THE phone's app SHALL take it as a verified app link, with no camera permission and no scanner of its own. IF Allow connections or Allow new pairings is off THEN it SHALL say so with the switch, and send nothing. IF the app is not installed THEN the same address SHALL be a page that says where to get it and does nothing else. | untested (#563, #565) |
| WEB-3 | THE two ends SHALL introduce themselves with one sealed note each way, passed on by the server: AES-256-GCM, with a key for each direction derived by HKDF-SHA-256 from the note key, a random 96-bit nonce, and the direction and the address (the phone's id, or the word `invitation`) as associated data. The first note that opens with an invitation's key SHALL use the invitation up on the phone. A note that does not open SHALL be dropped before any of it is parsed or reaches the WebRTC library. | server and page: `meet/server_test.go`, `web/test/web.test.ts`; phone untested (#563) |
| WEB-4 | A note SHALL carry fields, never an SDP text: the ICE name and password, one SHA-256 DTLS fingerprint and at most 16 candidates, each checked against a strict form and length; each end SHALL build the SDP itself. A note over 4 KiB, with an unknown fingerprint algorithm or with more than one fingerprint SHALL be refused. | page: `web/test/web.test.ts`; phone untested (#563) |
| WEB-5 | THE browser SHALL make the offer. Each end SHALL make a new DTLS certificate for every connection, and SHALL negotiate a connection once: a later offer, answer or fingerprint on it SHALL be ignored, so the fingerprints a proof covers are the connection's for its whole life. | untested (#563, #564) |
| WEB-6 | WHEN the channels are open THE two ends SHALL each send `web.auth` first, and accept nothing else before the other's: the end's P-256 identity key (65 bytes) and an ECDSA SHA-256 signature over `"contigua-web-auth-v1"`, the sender's role, the browser's DTLS fingerprint, the phone's DTLS fingerprint and the 32-byte SHA-256 of the receiver's identity key, or 32 zero bytes while the sender does not know it. An end SHALL take the fingerprints from its own connection, never from the message. IF the signature fails, the role is the reader's own, or the key is not the pinned one THEN the end SHALL close and say nothing. | page: `web/test/web.test.ts`, `connection.test.ts`; phone untested (#563) |
| WEB-7 | THE phone SHALL accept a browser it does not pin only WHILE an invitation is open, only for the note that used it, and only on a direct path: the chosen ICE pair is not relayed and the browser's address is on the link of a Wi-Fi or Ethernet network of the phone's, judged by the phone. Otherwise it SHALL answer `pair_not_local` where the invitation was right, close, and show "Join the same Wi-Fi" on both ends. | untested (#563) |
| WEB-8 | WHEN an unpinned browser has passed WEB-6 and WEB-7 THE pairing SHALL be the Mac's, unchanged (PAIR-3 to PAIR-6, PAIR-42, PAIR-45): the same commitment, nonces, six digits, Allow, fingerprint or PIN, timeout and cooldown. The one input that differs SHALL be the exporter, which browsers do not offer: its 32 bytes SHALL be `SHA-256("contigua-web-bind-v1" ‖ browser DTLS fingerprint ‖ phone DTLS fingerprint)`. The phone SHALL name the browser and the system, such as "Firefox on Linux". | page: `web/test/web.test.ts`, `connection.test.ts`, `web/e2e/page.test.ts`; phone untested (#563) |
| WEB-9 | THE phone's `web.auth` to a browser it is about to pair SHALL carry a fresh random 256-bit note key and the phone's id at the server. The browser SHALL keep both, and the phone's identity as its pin, only after `pair.ok`; the phone SHALL keep it with the pin. Every later note SHALL use it, never the QR's key, so a photograph of the QR opens nothing later. | untested (#563, #564) |
| WEB-10 | WHILE no browser is paired and no invitation is open THE phone SHALL hold no connection to the server, SHALL load no WebRTC library and SHALL do no work for this surface. WHILE one is paired and connections are on THE app SHALL hold one idle connection to the server. | untested (#563) |

### Coming back

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-13 | WHEN the person forgets the browser on the phone THE phone SHALL end its session within 5 s (PAIR-20, PAIR-30), delete its pin and note key, and refuse its notes; the page SHALL go back to WEB-1 and delete what it kept. Forgetting the phone in the page SHALL delete the same there and tell the phone, which SHALL forget the browser. | page: `web/e2e/page.test.ts`; phone untested (#563) |
| WEB-14 | THE page SHALL keep on the computer only, for each phone, an identity key of its own (not extractable), the phone's pin, id and name and the note key, its settings, and the name and icon of each app the person installed. WHERE "Forget when I close this" was on it SHALL keep them in memory alone, and the phone SHALL forget the browser when that session ends, its 30 s grace included; reloading the last window then means pairing again. | page: `web/e2e/page.test.ts`; phone untested (#563) |
| WEB-15 | THE phone SHALL list paired browsers with the Macs, by the same rules (PHONE-9, PHONE-18), and count them against the same 3 places (PAIR-43). The page and every sentence that covers both SHALL say "computers": Your Computers, Forget all, "Connected to 2 computers". | untested (#563) |

### One session, many windows

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-19 | THE phone SHALL let at most 64 KiB wait in the library and SHALL stop reading the session while 32 KiB wait for the channel, so the phone's queue and rate control see the link (PATH-43, PATH-47). At 2 % loss the median delay of a moving picture SHALL stay under 100 ms. | spike 2026-12-29 (web-client.md §7); untested on the product (#563) |

### The server and the page's code

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WEB-36 | THE server SHALL refuse a note over 8 KiB, more than 10 invitations a minute or 30 notes a minute from one address, more than 30 notes a minute to one phone, and an invitation used twice; a refusal SHALL cost the phone nothing (the wire: [MEET.md](../MEET.md)). THE phone SHALL try at most 3 connections at once and end one that has not proved itself in 15 s. | server: `meet/server_test.go`; phone untested (#563) |

## States and events

### The gate, on the phone, one for each connection

A pure machine in the app's process. "Hand over" is `Server.handOver` (PATH-56); from there the session is the phone server's.

| State | Event | Next, and what it does |
|---|---|---|
| Waiting | a note that opens with a paired browser's key, fewer than 3 trying | Connecting(paired); answers with a note |
| Waiting | a note that opens with the open invitation's key, fewer than 3 trying | Connecting(invited); uses the invitation up; answers with a note |
| Waiting | any other note | Waiting; dropped |
| Connecting | all three channels open | Proving; sends `web.auth` |
| Proving | a valid proof by the pinned browser this note was from | HandedOver |
| Proving | a valid proof, invited, not pinned, on a direct path | HandedOver, with the pairing secret of WEB-8 |
| Proving | a valid proof, invited, not pinned, not on a direct path | Closed; `pair_not_local` |
| Proving | a valid proof, invited, by a browser already pinned | HandedOver; paired as it was |
| Proving | anything else as the first message, or a proof that fails | Closed, silent |
| Connecting, Proving | 15 s | Closed |
| HandedOver | the channel fails, or the phone server closes | Closed |
| any but Closed | connections off, this browser forgotten, or the app's identity gone | Closed |
| Connecting, Proving, HandedOver, Closed | another note or offer for this connection | ignored |

## Security review of the exchange

Reviewed 2026-12-29 against [design/e2ee.md](e2ee.md) §4, before any code. "E" is someone in the middle: our server, or anyone who has seen the QR.

| Question | Answer |
|---|---|
| Can the stand-in for the exporter be weaker than the exporter? | The code's strength comes from the order commit, nonce, reveal, not from the exporter: E must fix its nonce and keys on one side before it learns the other side's nonce, so each try is 1 in 1 000 000 and shows a prompt on the phone. What the stand-in must give is a value fixed before the commitment and different on E's two sides. The two DTLS fingerprints are both, as long as a connection is negotiated once: hence WEB-5. |
| Can E prepare certificates so that both sides show one code? | No. The code also mixes both nonces, and E learns the last one only after it is bound. |
| Can E pass a real `web.auth` on? | No. It signs the fingerprints of the connection it was made on, and E's two connections have different ones. The receiver's identity in the signature also stops a proof made for one phone from being used at another. |
| Why sign the role? | So a proof cannot be sent back to its maker. |
| Can E replay an old note? | It costs the phone one 15 s try out of 3: E does not have the certificate's key. The server can refuse service in simpler ways, so notes carry no clock or counter. |
| What does a photograph of the QR give? | Two minutes, on the same Wi-Fi, to be the browser that asks; the person then sees a code and a name that are not on their screen. After that it opens nothing (WEB-3, WEB-9). |
| What if a person scans a stranger's QR? | It works only from the same link (WEB-7), and only if they then confirm the code on the stranger's screen and touch the sensor. |
| What reaches the C++ library before a proof? | DTLS and ICE packets from anyone who learns the port, as with any WebRTC app, and fields from someone who holds a note key. That is why it runs in the app's sandbox and never at the shell's UID. |
| What is left? | Whoever controls the page's code can act as the person while the page is connected. WEB-37 reduces it; nothing here removes it. |

## Decisions

Accepted by the maintainer, 2026-12-29, each for this surface alone:

- **"Mutual TLS with pinned keys".** A browser's connection is DTLS 1.2 or later, as the browser negotiates, with one-time certificates, and the pinned keys are proved inside it (WEB-6). The Mac's path stays as it is.
- **"LAN only".** The page comes from the internet and our server introduces the two, only once a person has scanned a browser's QR; the session stays on the Wi-Fi.
- **"No session, no work".** With a browser paired, the phone holds one idle connection to our server (WEB-10), on condition that #563 measures its battery cost before release.
