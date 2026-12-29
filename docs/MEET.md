# Meeting: how a browser and a phone find each other

`meet/` is a small server that introduces a browser and a phone (requirements:
WEB-35 in [web.md](specs/web.md), WEB-3 and WEB-36 in [web-client-spec.md](design/web-client-spec.md)). It passes sealed notes it cannot read, holds everything in memory and
writes nothing but counts to its log. A session never passes through it. [REMOTE.md](REMOTE.md), the relay that would
carry one, is separate and not built.

It speaks HTTP and nothing else: a request that waits for its answer, and one long response for the phone. So the
browser uses `fetch`, the phone its own HTTPS client, and the server Go's standard library.

## Requests

A note is 1 to 8192 bytes. Ids are 128 random bits in base64url.

| Request | From | Answer |
|---|---|---|
| `POST /v1/invites`, body: the offer note | browser | `201 {"invite":"…","seconds":120}` |
| `GET /v1/invites/{invite}/offer` | phone, after the scan | `200` the offer, to the first who asks; `409` after that |
| `POST /v1/invites/{invite}/answer`, body: the answer note | phone | `204`; `409` before the offer was read or after an answer |
| `GET /v1/invites/{invite}/answer` | browser | `200` the answer; `204` after 25 s without one: ask again |
| `GET /v1/phone`, `Authorization: Bearer <32 bytes, base64url>` | phone | `200`, then a line `{"r":"<reply id>","n":"<note, base64>"}` for each note, and an empty line at once and every 4 minutes |
| `POST /v1/phones/{phone}/notes`, body: an offer note | paired browser | `200` the phone's answer; `404` when the phone is not there or says nothing for 15 s |
| `POST /v1/replies/{reply id}`, body: an answer note | phone | `204`; `404` when nobody waits any more |

- **A phone's id** is the first 16 bytes of `SHA-256("contigua-meet-v1" ‖ secret)`. The phone makes the secret once and sends
  it only to the server, so nobody else can listen in its place. A newer stream replaces an older one.
- An invitation ends after 2 minutes. What nobody knows, has ended, or is not answering is `404` alike.
- Any origin may call: nothing rests on a cookie. A refusal has a status and no body.

## Limits

| What | Limit | Refusal |
|---|---|---|
| Note | 8 KiB | `413` |
| Invitations from one address | 10 a minute | `429` |
| Offers read, or notes sent, from one address | 30 a minute each | `429` |
| Notes to one phone | 30 a minute, 4 waiting | `429` |
| Phones listening from one address | 20 | `429` |

An address is an IPv4 address or an IPv6 /64. Behind a proxy, `--proxy-header` names the header it sets.

## Running it

```sh
cd meet && go test ./... && go build -o contigua-meet .
./contigua-meet --listen 127.0.0.1:8080                       # behind a TLS proxy
./contigua-meet --listen :443 --cert c.pem --key k.pem --site ../web/dist   # everything on one machine
```

The page needs `https`, and so does the phone. With `--site` the same binary serves the page, with the content policy the page is
built for. The log is one JSON line a minute: phones listening, invitations open and made, notes passed, refusals by status.
It holds no address, id or note.
