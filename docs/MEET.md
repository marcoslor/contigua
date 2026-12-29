# Meeting: how a browser learns where the phone is

A page cannot look for a phone on the Wi-Fi. So the phone leaves a card with its address, sealed (PROTOCOL.md "The card"), in a
box on a small server, and the browser takes it from there and calls the phone itself. The server never sees who calls, a call or a
session, and it cannot read a card. Requirements: WEB-3, WEB-10, WEB-35 and WEB-36 in [web.md](specs/web.md).

It is one Cloudflare Worker with the page: `web/server/worker.ts` answers `/v1/`, everything else is a file of `web/dist`. Each box
is one Durable Object. [REMOTE.md](REMOTE.md), the relay that would carry a session, is separate and not built.

## When it is used

- **A scan.** The page makes the QR's key and waits at that key's box. The phone that scanned it leaves its card there. This is the only time both have to
  reach the internet.
- **An address that changed.** A paired browser remembers the phone's last card and calls at once, with no server. The phone writes
  its card again only when its address or port has changed, or the last is 30 days old. A browser that has had no answer for 1.5 s waits at the box too, and calls the
  address it finds there.

## Requests

A box's id and the token that may write it come from the key the two ends share. A card is 1 to 1024 bytes.

| Request | From | Answer |
|---|---|---|
| `GET /v1/boxes/{id}`, a WebSocket | browser | the card there is, if any, and each later one, as binary messages |
| `POST /v1/boxes/{id}`, `Authorization: Bearer <token, base64url>`, body: the card | phone, after a scan | `204`; `409` when the box has a card. Gone after 2 minutes |
| `PUT /v1/boxes/{id}`, the same | phone, paired | `204`; replaces the card. Gone after 90 days |
| `DELETE /v1/boxes/{id}`, the same header | either end, when it forgets the other | `204` |

- **An id** is a hash of its token, so the server checks a writer without keeping anything of theirs: what does not match is `403`.
- A box nobody has written looks the same as one that never was: the socket just stays silent.
- Nothing rests on a cookie. A refusal has a status and no body.

## Limits

An address is an IPv4 address or an IPv6 /64. Over a limit is `429`. Cloudflare counts them in each of its cities, roughly.

| What | Limit |
|---|---|
| Boxes waited at, from one address | 30 a minute |
| Cards written or removed, from one address | 10 a minute |

A socket that waits costs nothing while nothing comes: its Durable Object sleeps. The free plan (checked 2026-12-29) gives 100,000 requests a day,
13,000 GB-s of running time and 5 GB of storage; past that, new scans and changed addresses fail until midnight UTC and
paired browsers whose phone kept its address notice nothing.

## Running it

```sh
cd web && npm ci && npm run build
npx wrangler dev                                             # the page and the boxes, on http://localhost:8787
npx wrangler dev --ip 0.0.0.0 --port 47890                   # for a phone on this Wi-Fi
```

A phone needs a build that knows the server: `-Pcontigua.page=<host>` for one of your own with `https`, or in a debug build
`-Pcontigua.meet=http://<this computer>:47890`. A camera opens the app only for the address the app was built for, so for a phone with the
released address build the page with `npm run build -- --link https://web.contigua.app`.

The Worker keeps no log of its own. Cloudflare counts requests and errors for the account; no address, id or card is written anywhere by our code.
