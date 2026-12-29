/**
 * A stand-in for the phone that runs in a browser: it leaves its card at the real server, takes the calls the test hands it
 * (rig.ts), proves itself, pairs, and serves apps that are moving pictures. Tests call it as `phone` and read what the page sent it.
 */
import { hex, random, sha256, unhex } from "../core/bytes.ts";
import { Type, encode, json, readJson, type Bytes, type Frame, type Message } from "../core/frames.ts";
import * as cards from "../core/card.ts";
import { code, commitment } from "../core/pairing.ts";
import { binding, check, newIdentity, prove, type Ends, type Identity } from "../core/proof.ts";
import { fingerprint } from "../core/sdp.ts";
import { Channels, Session } from "../core/session.ts";

const APPS = [["chat", "Chat"], ["maps", "Maps"], ["music", "Music"], ["notes", "Notes"]] as const;
const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
const unb64 = (s: string): Bytes => {
  let bits = 0, held = 0;
  const out: number[] = [];
  for (const c of s) {
    bits = (bits << 6) | ALPHABET.indexOf(c);
    held += 6;
    if (held >= 8) out.push((bits >> (held -= 8)) & 255);
  }
  return Uint8Array.from(out);
};
const u16 = (n: number): number[] => [n >> 8, n & 255];
const u64 = (n: number): Uint8Array => { const b = new Uint8Array(8); new DataView(b.buffer).setBigUint64(0, BigInt(Math.round(n))); return b; };
const cat = (...p: (Uint8Array | number[])[]): Bytes => Uint8Array.from(p.flatMap((x) => [...x]));

/** One app: a picture of its own colour with the time moving across it. */
class Screen {
  private encoder: VideoEncoder | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private key = true;
  frames = 0;
  paused = false;
  readonly canvas = new OffscreenCanvas(2, 2);
  readonly stream: number;
  readonly pkg: string;
  private readonly send: (f: Frame) => void;
  private readonly say: (m: Message) => void;
  constructor(stream: number, pkg: string, send: (f: Frame) => void, say: (m: Message) => void) {
    this.stream = stream;
    this.pkg = pkg;
    this.send = send;
    this.say = say;
  }
  size(w: number, h: number): void {
    this.stop();
    this.canvas.width = w & ~1;
    this.canvas.height = h & ~1;
    this.start();
  }
  start(): void {
    this.stop();
    this.paused = false;
    this.key = true;
    const { width, height } = this.canvas;
    let config: Bytes | null = null;
    this.encoder = new VideoEncoder({
      error: (e) => { throw e; },
      output: (chunk) => {
        const unit = new Uint8Array(chunk.byteLength);
        chunk.copyTo(unit);
        const key = chunk.type === "key" ? 1 : 0;
        if (key && !config) {
          // Everything before the first picture is the parameter sets, as MediaCodec gives them apart.
          let end = 0;
          for (let i = 0; i + 4 < unit.length && end === 0; i++) if (unit[i] === 0 && unit[i + 1] === 0 && unit[i + 2] === 1 && (unit[i + 3]! & 31) === 5) end = i;
          config = unit.slice(0, end);
          this.say({ t: "window.content", stream: this.stream, x: 0, y: 0, w: width, h: height });
          this.send({ type: Type.VIDEO_CONFIG, stream: this.stream, payload: cat([1], u16(width), u16(height), config) });
        }
        const PIECE = 16 * 1024;
        const count = Math.ceil(unit.length / PIECE);
        for (let i = 0; i < count; i++) {
          this.send({ type: Type.VIDEO_CHUNK, stream: this.stream, payload: cat(u64(chunk.timestamp), [key], u16(i), u16(count), unit.subarray(i * PIECE, (i + 1) * PIECE)) });
        }
        this.frames += 1;
      },
    });
    this.encoder.configure({ codec: "avc1.42E033", hardwareAcceleration: "prefer-software", width, height, bitrate: 2_000_000, framerate: 30, latencyMode: "realtime", avc: { format: "annexb" } });
    this.timer = setInterval(() => this.draw(), 33);
    this.draw();
  }
  private draw(): void {
    if (this.encoder!.encodeQueueSize > 2) return;
    const c = this.canvas.getContext("2d")!;
    const { width: w, height: h } = this.canvas;
    c.fillStyle = COLOURS[this.pkg] ?? "#404040";
    c.fillRect(0, 0, w, h);
    c.fillStyle = "#fff";
    c.fillRect((performance.now() / 4) % w, h - 20, 40, 20);
    const frame = new VideoFrame(this.canvas, { timestamp: performance.now() * 1000 });
    this.encoder!.encode(frame, { keyFrame: this.key });
    this.key = false;
    frame.close();
  }
  whole(): void { this.key = true; }
  stop(): void {
    this.paused = true;
    if (this.timer !== null) clearInterval(this.timer);
    this.timer = null;
    if (this.encoder && this.encoder.state !== "closed") this.encoder.close();
    this.encoder = null;
  }
}
const COLOURS: Record<string, string> = { chat: "#00a000", maps: "#c00000", music: "#0000c0", notes: "#c0c000", phone: "#800080", "example.com": "#008080" };

interface Known { fingerprint: Bytes; key: Bytes; temporary: boolean }

class Phone {
  private me!: Identity;
  /** The one it shows every browser. */
  private certificate!: RTCCertificate;
  private print!: Bytes;
  /** Where it listens; a test moves it. */
  address = "192.168.1.20";
  port = 47123;
  /** It takes calls; a test turns it off. */
  here = true;
  private invited: Bytes | null = null;
  private readonly names = new Set<string>();
  known: Known[] = [];
  session: Session | null = null;
  readonly screens = new Map<number, Screen>();
  /** What the page said once the session was up, and its input. */
  readonly messages: Message[] = [];
  readonly input: { type: number; stream: number; payload: number[] }[] = [];
  readonly files = new Map<number, number[]>();
  readonly connections: RTCPeerConnection[] = [];
  digits = "";
  hello: Message | null = null;
  /** Answers the prompt; a test may make it wait. */
  answer: Promise<"allow" | "deny"> = Promise.resolve("allow");
  refuse: Message | null = null;
  busyWith: Record<string, string> = {};
  room = 4;
  clip: Message = { kind: "text", text: "from the phone" } as unknown as Message;

  async start(): Promise<void> {
    this.me = await newIdentity();
    this.certificate = await RTCPeerConnection.generateCertificate({ name: "ECDSA", namedCurve: "P-256" } as AlgorithmIdentifier);
    const pc = new RTCPeerConnection({ certificates: [this.certificate] });
    pc.createDataChannel("x");
    this.print = fingerprint((await pc.createOffer()).sdp!);
    pc.close();
  }

  private async write(method: "POST" | "PUT", key: Bytes): Promise<number> {
    const { id, writer } = await cards.box(key);
    const card = await cards.seal(key, { address: this.address, port: this.port, fingerprint: this.print });
    return (await fetch(`/v1/boxes/${id}`, { method, body: card, headers: { authorization: `Bearer ${writer}` } })).status;
  }

  /** What the camera read. */
  async scan(address: string): Promise<void> {
    this.invited = unb64(new URLSearchParams(new URL(address).hash.slice(1)).get("k")!);
    const status = await this.write("POST", this.invited);
    if (status !== 204) throw new Error(`card ${status}`);
  }

  /** It has another address now, and tells the browsers it knows. */
  async move(address: string, tell = true): Promise<void> {
    this.address = address;
    if (tell) await this.tell();
  }
  async tell(): Promise<void> { for (const k of this.known) await this.write("PUT", k.key); }

  /** A call, as the first packet would bring it; null when the real phone would say nothing. */
  async called(offer: string, answer: string): Promise<string | null> {
    const one = (name: string): string => new RegExp(`^a=${name}:(.*?)\r?$`, "m").exec(answer)![1]!;
    const name = one("ice-ufrag");
    const there = [...answer.matchAll(/^a=candidate:1 1 udp \d+ (\S+) (\d+) typ host/gm)].some(([, a, p]) => a === this.address && Number(p) === this.port);
    if (!this.here || !there || this.names.has(name)) return null;
    for (const [key, known] of [...(this.invited ? [[this.invited, null] as const] : []), ...this.known.map((k) => [k.key, k] as const)]) {
      const mine = await cards.call(key, name.slice(0, 16));
      if (mine.name !== name) continue;
      this.names.add(name);
      if (mine.password !== one("ice-pwd") || hex(fingerprint(answer)) !== hex(this.print)) throw new Error("a call that ICE or DTLS would refuse");
      if (!known) this.invited = null;
      return this.connect(offer, known, await cards.invitation(key));
    }
    return null;
  }

  private async connect(offer: string, known: Known | null, invitation: Bytes): Promise<string> {
    const pc = new RTCPeerConnection({ certificates: [this.certificate] });
    this.connections.push(pc);
    await pc.setRemoteDescription({ type: "offer", sdp: offer });
    const channels = [["ctl", 0], ["video", 1], ["audio", 2]] as const;
    const all = channels.map(([name, id]) => pc.createDataChannel(name, { negotiated: true, id, ...(id === 2 && { ordered: false, maxPacketLifeTime: 60 }) }));
    for (const c of all) c.binaryType = "arraybuffer";
    await pc.setLocalDescription();
    if (pc.iceGatheringState !== "complete") await new Promise<void>((done) => { pc.onicegatheringstatechange = () => { if (pc.iceGatheringState === "complete") done(); }; });
    const ends: Ends = { browser: fingerprint(offer), phone: this.print };
    let open = 0;
    for (const c of all) c.onopen = () => { if (++open === 3) void this.serve(pc, all as [RTCDataChannel, RTCDataChannel, RTCDataChannel], ends, known, invitation).catch((e) => { console.error(String(e)); pc.close(); }); };
    return pc.localDescription!.sdp;
  }

  private async serve(pc: RTCPeerConnection, [ctl, video, audio]: [RTCDataChannel, RTCDataChannel, RTCDataChannel], ends: Ends, known: Known | null, invitation: Bytes): Promise<void> {
    const reader = new Channels();
    const inbox: Frame[] = [];
    let wake = (): void => {};
    let up = false;
    ctl.onmessage = ({ data }) => {
      for (const f of reader.read("ctl", new Uint8Array(data))) {
        if (up) this.session!.receive(f);
        else inbox.push(f);
      }
      wake();
    };
    const next = async (): Promise<Message> => {
      while (inbox.length === 0) await new Promise<void>((done) => { wake = done; });
      return readJson(inbox.shift()!.payload);
    };
    const raw = (bytes: Bytes, on = ctl): void => {
      if (on.readyState === "open") for (let at = 0; at < bytes.length; at += 16384) on.send(bytes.subarray(at, at + 16384));
    };
    const say = (m: Message): void => raw(encode(json(m)));

    // At once, as the phone's app does: it does not wait for the browser's.
    const key = random(32);
    say({ ...(await prove(this.me, "phone", ends, known?.fingerprint ?? invitation)), ...(!known && { key: hex(key) }) });
    const browser = await check(await next(), "browser", ends, known ? this.me.fingerprint : invitation, known?.fingerprint ?? null);
    const hello = this.hello = await next();
    if (this.refuse) return say(this.refuse);
    if (!known) {
      if ((await next()).t !== "pair.request") throw new Error("no pair.request");
      const np = random(16);
      say({ t: "pair.commit", c: hex(await commitment(np, this.me.fingerprint, browser)) });
      const nm = unhex((await next())["n"], 16);
      say({ t: "pair.reveal", n: hex(np) });
      this.digits = await code(await binding(ends), browser, this.me.fingerprint, nm, np);
      if (await this.answer === "deny") return say({ t: "error", code: "pair_denied" });
      this.known.push({ fingerprint: browser, key, temporary: hello["temporary"] === true });
      say({ t: "pair.ok", phoneFP: hex(this.me.fingerprint), macFP: hex(browser) });
    }
    const joins = hello["join"] !== undefined;
    if (joins && this.session?.id !== hello["join"]) return say({ t: "error", code: "no_session" });
    if (!joins) {
      this.session?.detach();
      for (const s of this.screens.values()) s.stop();
      this.screens.clear();
      this.session = new Session(hex(random(16)), {
        message: (m) => this.heard(m), lost: () => {}, now: () => performance.now(),
        frame: (f) => {
          if (f.type === Type.DROP_DATA || f.type === Type.CLIP_DATA) this.files.set(f.stream, [...(this.files.get(f.stream) ?? []), ...f.payload]);
          else this.input.push({ type: f.type, stream: f.stream, payload: [...f.payload] });
        },
        after: (ms, run) => { const t = setTimeout(run, ms); return () => clearTimeout(t); },
      });
    }
    say({ t: "welcome", session: this.session!.id, device: { id: "1f2e3d4c5b6a7980", name: "Test Phone", model: "Pixel", sdk: 36, locked: true,
      screen: { w: 1080, h: 2340, dpi: 450 }, encoder: { widthAlign: 2, heightAlign: 2, maxWidth: 4096, maxHeight: 4096, maxPixels60: 4096 * 2304 } } });
    this.session!.attach({
      send: (b) => { const t = b[4]!; raw(b, t === Type.VIDEO_CONFIG || t === Type.VIDEO_CHUNK || t === Type.VIDEO_FRAME ? video : t === Type.AUDIO_FRAME ? audio : ctl); },
      close: () => pc.close(),
    }, String(hello["path"]));
    up = true;
    for (const f of inbox.splice(0)) this.session!.receive(f);
    if (!joins) this.say({ t: "state", locked: true, battery: 82, charging: false, screen: "on", maxWindows: 4 });
  }

  say(m: Message): void { this.session!.send(m); }

  private heard(m: Message): void {
    this.messages.push(m);
    const stream = Number(m["stream"]);
    const screen = this.screens.get(stream);
    switch (m.t) {
      case "apps.list": return this.say({ t: "apps", apps: APPS.map(([pkg, label]) => ({ pkg, label, activity: `${pkg}/.Main`, multi: false })) });
      case "apps.icon": return void this.icon(String(m["pkg"]));
      case "window.open":
      case "link.open":
      case "window.adopt": {
        const pkg = m["mode"] === "phone" ? "phone" : typeof m["pkg"] === "string" ? m["pkg"] : new URL(String(m["url"])).hostname;
        const owner = this.busyWith[pkg];
        if (owner && m["take"] === false) return this.say({ t: "error", code: "in_use", stream, name: owner });
        if (this.screens.size >= this.room) return this.say({ t: "error", code: "too_many_windows", stream });
        const s = new Screen(stream, pkg, (f) => this.session!.sendFrame(f), (x) => this.say(x));
        this.screens.set(stream, s);
        this.say({ t: "window.opened", stream, displayId: 2, w: m["w"], h: m["h"], taskId: 100 + stream });
        return s.size(Number(m["w"]), Number(m["h"]));
      }
      case "window.resize":
        screen?.size(Number(m["w"]), Number(m["h"]));
        return this.say({ t: "window.resize.ack", stream, w: m["w"], h: m["h"], dpi: m["dpi"], outcome: "resized" });
      case "window.pause": return screen?.stop();
      case "window.resume": return screen?.start();
      case "window.keyframe": return screen?.whole();
      case "window.close":
        screen?.stop();
        this.screens.delete(stream);
        return this.say({ t: "window.closed", stream, reason: "requested" });
      case "clip.pull": return this.say({ ...this.clip, t: "clip.pull.result", seq: m["seq"] });
      case "clip.image.end": return this.say({ t: "clip.image.done", id: m["id"], ok: true });
      case "page.front": return this.say({ t: "page.front", seq: m["seq"], ok: true, url: "https://example.com/page", exact: true });
      case "drop.start": return void this.land(m);
      case "web.forget":
        this.known = [];
        return this.connections.at(-1)!.close();
    }
  }

  private async land(m: Message): Promise<void> {
    const id = Number(m["id"]);
    while ((this.files.get(id)?.length ?? 0) < Number(m["size"])) await new Promise((r) => setTimeout(r, 10));
    const good = hex(await sha256(Uint8Array.from(this.files.get(id)!))) === m["sha256"];
    this.say({ t: "drop.result", id, ok: good, ...(good ? { path: `/sdcard/Download/Contigua/${m["name"]}` } : { code: "checksum" }) });
  }

  private async icon(pkg: string): Promise<void> {
    const c = new OffscreenCanvas(96, 96);
    const x = c.getContext("2d")!;
    x.fillStyle = COLOURS[pkg] ?? "#777";
    x.fillRect(0, 0, 96, 96);
    this.say({ t: "icon", pkg, png: btoa(String.fromCharCode(...new Uint8Array(await (await c.convertToBlob()).arrayBuffer()))) });
  }

  // ---- what a test does to it ----------------------------------------------------

  /** The link breaks; the session does not. */
  cut(): void { this.connections.at(-1)!.close(); }

  /** A tone, as the phone would send it. */
  async sing(): Promise<void> {
    const encoder = new AudioEncoder({ error: () => {}, output: (chunk) => {
      const b = new Uint8Array(chunk.byteLength);
      chunk.copyTo(b);
      this.session!.sendFrame({ type: Type.AUDIO_FRAME, stream: 0, payload: cat(u64(chunk.timestamp), b) });
    } });
    encoder.configure({ codec: "opus", sampleRate: 48000, numberOfChannels: 2, bitrate: 96000 });
    this.session!.sendFrame({ type: Type.AUDIO_CONFIG, stream: 0, payload: cat([2], [0, 0, 0xbb, 0x80], [2], u16(20)) });
    for (let i = 0; i < 50; i++) {
      const data = Float32Array.from({ length: 1920 }, (_, n) => 0.2 * Math.sin((2 * Math.PI * 440 * (i * 960 + (n % 960))) / 48000));
      encoder.encode(new AudioData({ format: "f32-planar", sampleRate: 48000, numberOfFrames: 960, numberOfChannels: 2, timestamp: i * 20_000, data }));
      await new Promise((r) => setTimeout(r, 20));
    }
  }
}

(globalThis as unknown as { phone: Phone }).phone = new Phone();
