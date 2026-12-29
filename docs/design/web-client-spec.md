# Web client: the exchange, reviewed

> **Status: accepted and built** (2026-12-29, #560, #563). The requirements and the machines are in [docs/specs/web.md](../specs/web.md); this
> keeps the security review they were accepted on, and the decisions.

With it: [web-client.md](web-client.md), [PROTOCOL.md](../PROTOCOL.md), [THREAT-MODEL.md](../THREAT-MODEL.md).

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
| What does the same link on a web page give? | What a stranger's QR gives, and nothing asks before it: the phone says "Reaching your computer" and answers whoever made the link, who learns the phone's addresses on the Wi-Fi and its public one. Pairing still needs the same link, the digits, Allow and the sensor. |
| What if a person scans a stranger's QR? | It works only from the same link (WEB-7), and only if they then confirm the code on the stranger's screen and touch the sensor. |
| What reaches the C++ library before a proof? | DTLS and ICE packets from anyone who learns the port, as with any WebRTC app, and fields from someone who holds a note key. That is why it runs in the app's sandbox and never at the shell's UID. |
| What is left? | Whoever controls the page's code can act as the person while the page is connected. WEB-37 reduces it; nothing here removes it. |

## Decisions

Accepted by the maintainer, 2026-12-29, each for this surface alone:

- **"Mutual TLS with pinned keys".** A browser's connection is DTLS 1.2 or later, as the browser negotiates, with one-time certificates, and the pinned keys are proved inside it (WEB-6). The Mac's path stays as it is.
- **"LAN only".** The page comes from the internet and our server introduces the two, only once a person has scanned a browser's QR; the session stays on the Wi-Fi.
- **"No session, no work".** With a browser paired, the phone holds one idle connection to our server (WEB-10), on condition that its battery cost is measured before a release that people can pair a browser with. That needs a real phone and is not done.
