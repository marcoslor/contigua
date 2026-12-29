/** The little this page needs of a framework. */
type Child = Node | string | null | false | undefined;
type Props = Record<string, unknown>;

/** `on…` are listeners, `class` and `aria-…` attributes, the rest the element's own properties. */
export function el<K extends keyof HTMLElementTagNameMap>(tag: K, props: Props = {}, ...children: Child[]): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (value === undefined || value === false && !name.startsWith("aria-")) continue;
    if (name.startsWith("on")) e.addEventListener(name.slice(2), value as EventListener);
    else if (name === "class" || name === "role" || name.startsWith("aria-") || name.startsWith("data-")) e.setAttribute(name, String(value));
    else (e as unknown as Props)[name] = value;
  }
  e.append(...children.filter((c): c is Node | string => c !== null && c !== false && c !== undefined));
  return e;
}

const SVG = "http://www.w3.org/2000/svg";
export function svg(viewBox: string, d: readonly string[], props: Record<string, string> = {}): SVGSVGElement {
  const s = document.createElementNS(SVG, "svg");
  for (const [k, v] of Object.entries({ viewBox, "aria-hidden": "true", ...props })) s.setAttribute(k, v);
  for (const path of d) {
    const p = document.createElementNS(SVG, "path");
    p.setAttribute("d", path);
    s.append(p);
  }
  return s;
}

/** Puts `next` in place of what is there, unless it is already what is there. */
export function fill(into: Element, ...next: Child[]): void {
  const nodes = next.filter((c): c is Node | string => c !== null && c !== false && c !== undefined);
  if (nodes.length === into.childNodes.length && nodes.every((n, i) => n === into.childNodes[i])) return;
  into.replaceChildren(...nodes);
}
