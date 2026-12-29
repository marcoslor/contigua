# Web client: the exchange, reviewed

> **Status: accepted and built** (2026-12-29, #560, #563; the direct call: #602). The requirements and the machines are in [docs/specs/web.md](../specs/web.md); this
> keeps the security review they were accepted on, and the decisions.

With it: [web-client.md](web-client.md), [PROTOCOL.md](../PROTOCOL.md), [THREAT-MODEL.md](../THREAT-MODEL.md).

## Security review of the exchange

Reviewed 2026-12-29 against [design/e2ee.md](e2ee.md) §4, before any code, and again the same day for the direct call, before its code. "E" is someone in the middle:
our server, someone on the Wi-Fi, or anyone who has seen the QR.

| Question | Answer |
|---|---|
| Can the stand-in for the exporter be weaker than the exporter? | The code's strength comes from the order commit, nonce, reveal, not from the exporter: E must fix its nonce and keys on one side before it learns the other side's nonce, so each try is 1 in 1 000 000 and shows a prompt on the phone. What the stand-in must give is a value fixed before the commitment and different on E's two sides. The two DTLS fingerprints are both: the browser's is new for every call, and to have the phone's on its side E would need the phone's key. |
| Can E prepare certificates so that both sides show one code? | No. The code also mixes both nonces, and E learns the last one only after it is bound. |
| The phone's certificate now stays the same. What does that lose? | Nothing a proof rests on: it signs both fingerprints, and the browser's is new each time, so a proof is good for one connection. DTLS still agrees on new keys for every connection, so a key stolen later opens no old session. Whoever records the Wi-Fi can tell that it is the same phone, which its mDNS name tells them anyway. |
| The browser never says its fingerprint beforehand. Can E answer the phone in its place? | E can take over the packets, but not finish: a paired browser's proof needs its identity key, and a scan's proof signs 32 bytes derived from the QR's key, so on-path E without the QR is closed without a word, before any prompt. |
| Can E pass a real `web.auth` on? | No. It signs the fingerprints of the connection it was made on, and E's two connections have different ones. The receiver's identity in the signature also stops a proof made for one phone from being used at another. |
| Why sign the role? | So a proof cannot be sent back to its maker. |
| Can E replay a call? | A name is answered once while the app runs. After a restart a recorded one costs the phone one 15 s try out of 3: E has neither certificate's key. Within a call a recorded packet sent from another address can turn the phone's packets there; they are sealed, and the browser calls again. E on the Wi-Fi can stop a session in simpler ways. |
| Can the server put an old card, or none, in the box? | Yes. The browser then calls an address where nobody answers, as when the phone is away. A card of its own does not open, and one with another certificate is refused. |
| What does a call to an old address tell whoever has that address now? | That some browser runs Contigua. The name is random but for 8 characters only a key holder can check, and it is new each time. |
| What does a photograph of the QR give? | Two minutes, on the same Wi-Fi, to be the browser that asks; the person then sees a code and a name that are not on their screen. Or to leave a card first, and be the phone: the person's own phone then says that it failed, and shows no code. After that it opens nothing (WEB-9). |
| What does the same link on a web page give? | What a stranger's QR gives, and nothing asks before it: the phone says "Reaching your computer" and leaves its card for whoever made the link, who learns the phone's address on the Wi-Fi, and our server its public one. Pairing still needs the same link, the digits, Allow and the sensor. |
| What if a person scans a stranger's QR? | It works only from the same link (WEB-7), and only if they then confirm the code on the stranger's screen and touch the sensor. |
| What reaches the C++ library before a proof? | While a browser is paired, every UDP packet anyone on the Wi-Fi sends to its port reaches libjuice's STUN reader, always, where before it was open only during a connection. A packet whose name does not fit a key goes no further and gets no answer, so a scan of the phone's ports does not find it. ICE and DTLS need the name and its password. It listens on the Wi-Fi's address alone, not on the mobile network. This is the price of the direct call, and why it runs in the app's sandbox, never at the shell's UID, and only with a browser paired. |
| What does our server learn? | Before: which phone is online, always, and every meeting. Now: that a phone changed its address, that a browser did not find its phone, both with their public addresses, and scans. It keeps a sealed card of a few hundred bytes for each pairing. |
| What is left? | Whoever controls the page's code can act as the person while the page is connected. WEB-37 reduces it; nothing here removes it. |

## Decisions

Accepted by the maintainer, 2026-12-29, each for this surface alone:

- **"Mutual TLS with pinned keys".** A browser's connection is DTLS 1.2 or later, as the browser negotiates; the phone's certificate is pinned, the browser's is made for one call, and the pinned
  keys are proved inside it (WEB-6). The Mac's path stays as it is.
- **"LAN only".** The page comes from the internet, and our server passes the phone's sealed address on, only once a person has scanned a browser's QR; the session stays on the Wi-Fi.
- **"No session, no work".** With a browser paired the phone listens on one UDP port (WEB-10). It holds no connection, and a port that waits sends nothing and wakes nothing. This replaced the one idle
  connection to our server, on the same day (#602).
- **"The server stores nothing".** It keeps one sealed card for each paired browser (WEB-35), so that a phone whose address changed is found again without being reachable from the internet all the time.
