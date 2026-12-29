/** One connection in the shared worker: from two DTLS certificates to a session or a refusal. */
import { equal, hex, random, unhex } from "../core/bytes.ts";
import { ProtocolError, Type, encode, json, readJson, type Bytes, type Frame, type Message } from "../core/frames.ts";
import { shake, start, type Shake, type ShakeAction, type ShakeEvent } from "../core/handshake.ts";
import { code, commitment } from "../core/pairing.ts";
import { binding, check, prove, type Ends, type Identity } from "../core/proof.ts";
import { Channels } from "../core/session.ts";
import type { Channel } from "./messages.ts";

export interface LinkHooks {
  send(bytes: Bytes): void;
  close(): void;
  state(state: Shake): void;
  /**
   * `key` came with the phone's proof, after a scan. The session begins once this is stored: a
   * window closed on the word of "In touch" must not take the pairing with it.
   */
  pin(phone: { fingerprint: Bytes; key: Bytes }): Promise<void>;
  begin(welcome: Message, path: string): void;
  frame(frame: Frame): void;
}
export interface Hello { readonly clientId: string; readonly name: string; readonly codecs: readonly string[]; readonly temporary: boolean; readonly join: string | null }

/** The phone we pin, or what its invitation gave us both. */
export type With = { readonly pin: Bytes } | { readonly invitation: Bytes };

export class Link {
  private state: Shake = start;
  private readonly channels = new Channels();
  private readonly path = hex(random(4));
  private readonly arrived: Frame[] = [];
  /** True from the start: the phone's proof waits until ours is sent, or our hello could go before it (WEB-6). */
  private checking = true;
  private phone: Bytes | null = null;
  private key: Bytes | null = null;
  private nonce: Bytes = random(16);
  private readonly me: Identity;
  private readonly pin: Bytes | null;
  private readonly invitation: Bytes | null;
  private readonly ends: Ends;
  private readonly hello: Hello;
  private readonly hooks: LinkHooks;

  constructor(me: Identity, phone: With, ends: Ends, hello: Hello, hooks: LinkHooks) {
    this.me = me;
    this.pin = "pin" in phone ? phone.pin : null;
    this.invitation = "pin" in phone ? null : phone.invitation;
    this.ends = ends;
    this.hello = hello;
    this.hooks = hooks;
  }

  get phase(): Shake["phase"] { return this.state.phase; }

  /** The channels are open. Signing takes a while: the key is in a window, and first read from its storage. */
  async open(): Promise<void> {
    this.say(await prove(this.me, "browser", this.ends, (this.pin ?? this.invitation)!));
    this.checking = false;
    this.guard(() => this.next());
  }

  read(channel: Channel, bytes: Bytes): void {
    this.guard(() => {
      this.arrived.push(...this.channels.read(channel, bytes));
      this.next();
    });
  }

  /** One thing at a time: what comes while a proof or a nonce is being checked, or a pairing stored, waits. */
  private next(): void {
    while (!this.checking && this.state.phase !== "closed" && this.arrived.length > 0) {
      const frame = this.arrived.shift()!;
      if (this.state.phase === "up") this.hooks.frame(frame);
      else if (frame.type === Type.JSON) this.event({ type: "message", message: readJson(frame.payload) });
      else throw new ProtocolError(`type ${frame.type} before the session`);
    }
  }

  private guard(run: () => void): void {
    try {
      run();
    } catch (e) {
      if (!(e instanceof ProtocolError)) throw e;
      this.fail();
    }
  }

  /** The phone broke the protocol, also after the handshake. */
  fail(): void {
    if (this.state.phase === "up") {
      this.say({ t: "error", code: "protocol" });
      this.hooks.close();
    } else this.event({ type: "bad", code: "protocol" });
  }

  closed(): void { this.event({ type: "closed" }); }

  private say(message: Message): void { this.hooks.send(encode(json(message))); }

  private event(event: ShakeEvent): void {
    const { state, actions } = shake(this.state, event);
    const changed = state !== this.state;
    this.state = state;
    // The reason is told before the connection goes: whoever hears of the end wants to know why.
    for (const action of actions) if (action.type !== "close") this.act(action);
    if (changed) this.hooks.state(state);
    if (actions.some((a) => a.type === "close")) this.hooks.close();
  }

  private act(action: ShakeAction): void {
    switch (action.type) {
      case "checkProof": return void this.asked(this.proof(action.message), "protocol");
      case "hello":
        this.say({
          t: "hello", v: 4, clientId: this.hello.clientId, name: this.hello.name, id: hex(this.me.fingerprint).slice(0, 16), path: this.path,
          codecs: this.hello.codecs, videoChunks: true, client: "web",
          ...(action.pair && { pair: true }), ...(this.hello.temporary && { temporary: true }), ...(this.hello.join !== null && { join: this.hello.join }),
        });
        if (action.pair) this.say({ t: "pair.request" });
        return;
      case "sendNonce": return this.say({ t: "pair.nonce", n: hex(this.nonce) });
      case "checkReveal": return void this.asked(this.reveal(action.commit, action.nonce), "pair_commit");
      case "refuse": return this.say({ t: "error", code: action.code });
      case "pin":
        this.checking = true;
        return void this.hooks.pin({ fingerprint: this.phone!, key: this.key! }).finally(() => {
          this.checking = false;
          this.guard(() => this.next());
        });
      case "begin": return this.hooks.begin(action.welcome, this.path);
      case "close": return; // `event` does it last
    }
  }

  private async asked(work: Promise<ShakeEvent>, code: "protocol" | "pair_commit"): Promise<void> {
    this.checking = true;
    const answer = await work.catch((): ShakeEvent => ({ type: "bad", code }));
    this.checking = false;
    this.event(answer);
    this.guard(() => this.next());
  }

  private async proof(message: Message): Promise<ShakeEvent> {
    this.phone = await check(message, "phone", this.ends, this.invitation ?? this.me.fingerprint, this.pin);
    if (this.pin !== null) return { type: "proved", known: true };
    this.key = unhex(message["key"], 32);
    return { type: "proved", known: false };
  }

  private async reveal(commit: string, nonce: string): Promise<ShakeEvent> {
    const np = unhex(nonce, 16);
    if (!equal(await commitment(np, this.phone!, this.me.fingerprint), unhex(commit, 32))) return { type: "bad", code: "pair_commit" };
    return { type: "digits", code: await code(await binding(this.ends), this.me.fingerprint, this.phone!, this.nonce, np) };
  }
}
