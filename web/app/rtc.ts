/** The one thing a shared worker cannot do: this window's WebRTC connection, lent to it. */
import type { Bytes } from "../core/frames.ts";
import type { Channel, FromWindow, ToWindow } from "./messages.ts";

const CHANNELS: readonly (readonly [Channel, RTCDataChannelInit])[] = [
  ["ctl", { negotiated: true, id: 0 }],
  ["video", { negotiated: true, id: 1 }],
  ["audio", { negotiated: true, id: 2, ordered: false, maxPacketLifeTime: 60 }],
];
const GATHER_MS = 1_500;
const LAST_WORDS_MS = 200;
/** Every browser takes a message this long. */
const MESSAGE = 16 * 1024;

export class Rtc {
  private readonly tell: (m: FromWindow, transfer?: Transferable[]) => void;
  private now: { dial: number; pc: RTCPeerConnection; ctl: RTCDataChannel } | null = null;

  constructor(tell: (m: FromWindow, transfer?: Transferable[]) => void) { this.tell = tell; }

  /** True when the message was ours. */
  heard(m: ToWindow): boolean {
    switch (m.t) {
      case "dial":
        void this.dial(m.dial);
        return true;
      case "answer":
        if (this.now?.dial === m.dial) this.now.pc.setRemoteDescription({ type: "answer", sdp: m.sdp }).catch(() => this.closed(m.dial));
        return true;
      case "send":
        if (this.now?.dial === m.dial) this.send(m.bytes);
        return true;
      case "hang":
        if (this.now?.dial === m.dial) this.hang();
        return true;
      default: return false;
    }
  }

  private async dial(dial: number): Promise<void> {
    this.hang();
    // No server of anyone's is asked for our address: the phone is on this network.
    const pc = new RTCPeerConnection({ iceServers: [] });
    const open = new Set<Channel>();
    let ctl: RTCDataChannel | null = null;
    for (const [name, how] of CHANNELS) {
      const channel = pc.createDataChannel(name, how);
      channel.binaryType = "arraybuffer";
      channel.onopen = () => {
        open.add(name);
        if (open.size === CHANNELS.length) this.tell({ t: "opened", dial });
      };
      channel.onclose = () => this.closed(dial);
      channel.onmessage = ({ data }) => {
        if (data instanceof ArrayBuffer && data.byteLength > 0) this.tell({ t: "data", dial, channel: name, bytes: new Uint8Array(data) }, [data]);
      };
      ctl ??= channel;
    }
    this.now = { dial, pc, ctl: ctl! };
    pc.onconnectionstatechange = () => {
      if (pc.connectionState === "failed" || pc.connectionState === "closed") this.closed(dial);
    };
    await pc.setLocalDescription();
    if (pc.iceGatheringState !== "complete") {
      await new Promise<void>((done) => {
        const late = setTimeout(done, GATHER_MS);
        pc.onicegatheringstatechange = () => {
          if (pc.iceGatheringState !== "complete") return;
          clearTimeout(late);
          done();
        };
      });
    }
    if (this.now?.dial === dial) this.tell({ t: "offer", dial, sdp: pc.localDescription!.sdp });
  }

  private send(bytes: Bytes): void {
    const { ctl } = this.now!;
    if (ctl.readyState !== "open") return;
    for (let at = 0; at < bytes.length; at += MESSAGE) ctl.send(bytes.subarray(at, at + MESSAGE));
  }

  private closed(dial: number): void {
    if (this.now?.dial !== dial) return;
    this.hang();
    this.tell({ t: "closed", dial });
  }

  private hang(): void {
    const { now } = this;
    this.now = null;
    if (!now) return;
    now.pc.onconnectionstatechange = null;
    if (now.ctl.readyState === "open") setTimeout(() => now.pc.close(), LAST_WORDS_MS); // a refusal on its way gets there
    else now.pc.close();
  }
}
