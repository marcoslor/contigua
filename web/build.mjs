// Builds web/dist, the whole page. The same source gives the same bytes.
//   node build.mjs [--meet https://…]   the meeting server, when another machine than the page's own
import { build } from "esbuild";
import { cp, mkdir, rm, writeFile } from "node:fs/promises";

const at = process.argv.indexOf("--meet");
const meet = at < 0 ? "" : new URL(process.argv[at + 1]).origin;
const out = new URL("dist/", import.meta.url).pathname;
const from = (name) => new URL(`app/${name}`, import.meta.url).pathname;

const SCRIPTS = ["page", "hub", "decoder", "speaker"];
const FILES = ["page.css", "icon.svg", "icon-192.png", "icon-512.png", "manifest.webmanifest"];

await rm(out, { recursive: true, force: true });
await mkdir(`${out}home`, { recursive: true });
await mkdir(`${out}p`);
const common = { bundle: true, minify: true, target: "es2024", legalComments: "none", logLevel: "warning", define: { MEET: JSON.stringify(meet) } };
await build({ ...common, entryPoints: SCRIPTS.map((s) => from(`${s}.ts`)), outdir: out, format: "esm" });
const kept = ["/home/", ...SCRIPTS.map((s) => `/${s}.js`), ...FILES.map((f) => `/${f}`)];
await build({ ...common, entryPoints: [from("sw.ts")], outdir: out, format: "iife", define: { FILES: JSON.stringify(kept) } });
for (const f of FILES) await cp(from(f), out + f);
await cp(from("index.html"), `${out}home/index.html`);
await cp(from("phone.html"), `${out}p/index.html`);

// The same headers as meet's own page server (meet/main.go).
const policy = "default-src 'none'; script-src 'self'; worker-src 'self'; style-src 'self'; img-src 'self' blob: data:; media-src blob:; " +
  `manifest-src 'self' blob:; connect-src ${meet === "" ? "'self'" : `'self' ${meet}`}; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`;
await writeFile(`${out}_headers`, `/*\n  Content-Security-Policy: ${policy}\n  X-Frame-Options: DENY\n  Referrer-Policy: no-referrer\n  X-Content-Type-Options: nosniff\n  Cache-Control: no-cache\n`);
await writeFile(`${out}_redirects`, "/ /home/ 302\n/a/* /home/ 200\n");
