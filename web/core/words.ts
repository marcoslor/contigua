/** Every refusal in the person's words (WEB-12, WEB-24, WEB-33). A code is never shown. */
export interface Said { readonly title: string; readonly line?: string }

export function refusal(code: string, phone: string): Said {
  const name = phone || "Your phone";
  switch (code) {
    case "connections_off": return { title: `Connections are turned off on ${name}.`, line: "Open Contigua on your phone and tap Turn on." };
    case "pairing_off": return { title: `${name} isn’t accepting new pairings.` };
    case "full": return { title: `${name} is already connected to 3 computers.` };
    case "busy": return { title: `${name} is pairing with another computer.` };
    case "version": return { title: `${name} runs an incompatible version of Contigua.` };
    case "forgotten":
    case "not_paired":
    case "bad_pin": return { title: `${name} no longer trusts this computer.` };
    case "pair_denied": return { title: "Pairing was denied on the phone." };
    case "pair_cooldown": return { title: "Wait a moment, then try again." };
    case "pair_timeout": return { title: "Nobody answered on the phone." };
    case "pair_not_local": return { title: "Join the same Wi-Fi", line: "Your phone and this computer have to be on one network to pair." };
    case "server": return { title: "Can’t reach contigua.app" };
    default: return { title: "That didn’t work" };
  }
}

export function setup(needs: string): Said {
  switch (needs) {
    case "shizuku_missing": return { title: "Install Shizuku on your phone" };
    case "shizuku_stopped": return { title: "Start Shizuku on your phone" };
    case "shizuku_permission": return { title: "Allow Contigua in Shizuku" };
    case "shell_failed": return { title: "Something is wrong on your phone", line: "Open Contigua there: it says what." };
    default: return { title: "Starting on your phone" };
  }
}

export function appRefused(code: string, app: string, mirror: boolean): Said {
  switch (code) {
    case "too_many_windows": return { title: `No room for ${app} yet`, line: "Close another app first." };
    case "windows_unsupported": return { title: "This phone can’t give apps a screen of their own." };
    default: return { title: mirror ? "Can’t show your phone" : `Can’t open ${app}` };
  }
}

export function fileRefused(code: string, name: string): string {
  switch (code) {
    case "too_large": return `${name} is over 200 MB.`;
    case "empty": return `${name} is empty.`;
    case "unreadable": return "Only files can be dropped, not folders.";
    case "busy": return "Wait for the files on their way.";
    case "lost": return `The connection dropped before ${name} arrived.`;
    default: return `${name} didn’t reach the phone.`;
  }
}

export function pullRefused(kind: "none" | "sensitive" | "too_large" | "unavailable"): string {
  switch (kind) {
    case "none": return "Nothing is copied on the phone.";
    case "sensitive": return "The phone keeps that copy to itself.";
    case "too_large": return "That copy is too big.";
    case "unavailable": return "The phone didn’t answer.";
  }
}

/** What the phone calls this browser: "Firefox on Linux". */
export function browserName(agent: string): string {
  const browser = /Edg\//.test(agent) ? "Edge" : /OPR\//.test(agent) ? "Opera" : /Firefox\//.test(agent) ? "Firefox" : /Chrome\//.test(agent) ? "Chrome" : /Safari\//.test(agent) ? "Safari" : "A browser";
  const system = /Windows/.test(agent) ? "Windows" : /CrOS/.test(agent) ? "ChromeOS" : /Mac OS X/.test(agent) ? "a Mac" : /Linux|X11/.test(agent) ? "Linux" : "a computer";
  return `${browser} on ${system}`;
}

/** An address a person pasted or dropped, by the wire's rules ("Links"), or null. */
export function link(text: string): string | null {
  const url = text.trim();
  if (url.length === 0 || new TextEncoder().encode(url).length > 8192 || /[\s\p{Cc}]/u.test(url)) return null;
  if (/^(geo|tel|mailto):./i.test(url)) return url;
  if (!/^https?:\/\/[^/]/i.test(url)) return null;
  return URL.canParse(url) ? url : null;
}
