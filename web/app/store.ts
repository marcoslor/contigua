/** What this browser keeps: WEB-14 is the whole list. */
import type { Card } from "../core/card.ts";
import type { PublicIdentity } from "../core/proof.ts";
import type { Bytes } from "../core/frames.ts";

export interface KnownPhone {
  /** Hex of its identity fingerprint. */
  readonly id: string;
  readonly name: string;
  readonly pin: Bytes;
  /** What the two of us share, for every call. */
  readonly key: Bytes;
  /** Where it was last reached. */
  readonly card: Card;
  /** Its private key is in `keys`, which only a window can read (vault.ts). */
  readonly me: PublicIdentity;
}
export interface Settings { readonly sound: boolean; readonly clipboard: boolean; readonly last: string | null; readonly clientId: string }
export interface Installed { readonly id: string; readonly pkg: string; readonly label: string; readonly icon: string; readonly phone: string }

const TABLES = ["phones", "settings", "installed", "keys"] as const;
type Table = (typeof TABLES)[number];

const done = <T>(request: IDBRequest<T>): Promise<T> => new Promise((ok, no) => {
  request.onsuccess = () => ok(request.result);
  request.onerror = () => no(request.error);
});

function database(): Promise<IDBDatabase> {
  const open = indexedDB.open("contigua", 2);
  open.onupgradeneeded = () => {
    for (const old of [...open.result.objectStoreNames]) open.result.deleteObjectStore(old);
    for (const t of TABLES) open.result.createObjectStore(t);
  };
  return done(open);
}

async function on<T>(table: Table, mode: IDBTransactionMode, run: (s: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  const db = await database();
  try {
    const work = db.transaction(table, mode);
    // Written means committed: a window may close the moment it is told.
    const committed = new Promise<void>((ok, no) => {
      work.oncomplete = () => ok();
      work.onabort = () => no(work.error);
    });
    const [result] = await Promise.all([done(run(work.objectStore(table))), committed]);
    return result;
  } finally {
    db.close();
  }
}

export const store = {
  phones: (): Promise<KnownPhone[]> => on("phones", "readonly", (s) => s.getAll()),
  keepPhone: (p: KnownPhone): Promise<unknown> => on("phones", "readwrite", (s) => s.put(p, p.id)),
  forgetPhone: (id: string): Promise<unknown> => on("phones", "readwrite", (s) => s.delete(id)),
  /** By the hex fingerprint of the identity it belongs to. */
  key: (id: string): Promise<CryptoKey | undefined> => on("keys", "readonly", (s) => s.get(id)),
  keepKey: (id: string, key: CryptoKey): Promise<unknown> => on("keys", "readwrite", (s) => s.put(key, id)),
  keyIds: (): Promise<IDBValidKey[]> => on("keys", "readonly", (s) => s.getAllKeys()),
  dropKey: (id: string): Promise<unknown> => on("keys", "readwrite", (s) => s.delete(id)),
  settings: (): Promise<Settings | undefined> => on("settings", "readonly", (s) => s.get("all")),
  keepSettings: (v: Settings): Promise<unknown> => on("settings", "readwrite", (s) => s.put(v, "all")),
  installed: (id: string): Promise<Installed | undefined> => on("installed", "readonly", (s) => s.get(id)),
  everyInstalled: (): Promise<Installed[]> => on("installed", "readonly", (s) => s.getAll()),
  keepInstalled: (v: Installed): Promise<unknown> => on("installed", "readwrite", (s) => s.put(v, v.id)),
};
