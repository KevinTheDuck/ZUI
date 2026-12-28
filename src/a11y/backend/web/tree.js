// The app as elements that nobody sees, over its canvas, for screen readers and all else that reads
// a page. Their roles and states are ARIA's; none has a behavior of its own, as the app has it. What
// a reader does to one, a click or giving it the focus, the app does.

// As `Attribute` in `meaning.zig` counts.
const names = ["role", "aria-label", "aria-description", "aria-placeholder", "aria-checked", "aria-pressed", "aria-selected",
  "aria-expanded", "aria-sort", "aria-valuenow", "aria-valuemin", "aria-valuemax", "aria-valuetext", "aria-disabled",
  "aria-readonly", "aria-required", "aria-invalid", "aria-multiline", "aria-modal", "aria-live", "aria-level", "aria-posinset",
  "aria-setsize", "aria-rowindex", "aria-rowcount", "aria-orientation", "aria-activedescendant", "aria-controls", "tabindex", "cuts"];
const refers = new Set(["aria-activedescendant", "aria-controls"]);
const click = 0, focus = 1, show = 2;
const window_id = 1n;
// How long what was said stays, for readers that are slow to get it.
const said_ms = 5000;
// How often elements are put where they are, at most.
const place_ms = 100;
let apps = 0;

// `tell` calls a function of the app. The elements are in `area`, until `signal`.
export function tree(canvas, { tell, turn, memory, mac, signal }) {
  const mark = `zui-${++apps}-`;
  const area = document.createElement("div");
  area.dataset.zui = "area";
  area.style.cssText = `position: absolute; overflow: hidden; contain: strict; opacity: 0; pointer-events: none;
    font: 16px / 1 sans-serif; white-space: pre-wrap; text-align: left`;
  const root = document.createElement("div");
  root.style.cssText = "position: absolute; inset: 0; outline: none";
  root.tabIndex = -1;
  const speakers = ["polite", "assertive"].map((how) => {
    const el = document.createElement("div");
    el.ariaLive = how;
    return el;
  });
  area.append(root, ...speakers);
  canvas.after(area);
  const hidden = canvas.getAttribute("aria-hidden");
  canvas.ariaHidden = "true";
  signal.addEventListener("abort", () => {
    area.remove();
    if (hidden === null) canvas.removeAttribute("aria-hidden");
    else canvas.ariaHidden = hidden;
  });

  const nodes = new Map([[window_id, { id: window_id, el: root, set: new Map(), pieces: [], kids: [], at: [0, 0] }]]);
  const ids = new WeakMap([[root, window_id]]);
  let at = root;
  // The text field that stands for `at` while it has the focus.
  let field = null;
  // A reader that reads on gives these the focus in passing, and would stop at a text field in their
  // place. One it went to stays as it is until it is used.
  const passed = ["spinbutton", "combobox"];
  let passing = null;

  const put = (el, x, y, w, h) => Object.assign(el.style, { left: `${x}px`, top: `${y}px`, width: `${w}px`, height: `${h}px` });
  const phone = mac && navigator.maxTouchPoints > 1;
  // iPhones have readers scroll only what a finger could.
  const scrolls = phone ? "auto" : "hidden";
  // Elements that are to move, and where to, and those that are to scroll.
  const moved = new Map();
  const scrolled = new Map();
  let placing = 0;
  // `told` where the browser has told of all that was scrolled until now.
  function place(told = false) {
    clearTimeout(placing);
    placing = 0;
    let wait = false;
    for (const [el, box] of moved) put(el, ...box);
    moved.clear();
    for (const [n, [x, y, most_x, most_y]] of scrolled) {
      const { el } = n;
      // A reader scrolled it, and to put it back now would hide that from the app.
      if (!told && (Math.abs(el.scrollLeft - n.at[0]) >= 1 || Math.abs(el.scrollTop - n.at[1]) >= 1)) {
        wait = true;
        continue;
      }
      scrolled.delete(n);
      if (most_x > 0 || most_y > 0) {
        if (!n.end) {
          n.end = document.createElement("div");
          n.end.ariaHidden = "true";
          n.end.style.cssText = "position: absolute; overflow-anchor: none";
          el.append(n.end);
        }
        // It ends as far as what is in it does.
        put(n.end, 0, 0, el.clientWidth + most_x, el.clientHeight + most_y);
      } else if (n.end) {
        n.end.remove();
        n.end = null;
      }
      cut(n);
      el.scrollTo(x, y);
      n.at = [el.scrollLeft, el.scrollTop];
      n.most = [most_x, most_y];
    }
    // Browsers tell of it right before the next frame.
    if (wait) requestAnimationFrame(() => place(true));
  }
  // Text here is in a font of its own. Where it is longer than what it is for, Safari would have that
  // be as long, and click on the middle of it.
  function cut(n) {
    const words = n.kids.length === 0 && textOf(n).length > 0;
    n.el.style.overflow = n.end ? scrolls : n.set.has("cuts") ? "hidden" : words ? "clip" : "";
  }
  const soon = () => (placing ||= setTimeout(() => place(), place_ms));
  signal.addEventListener("abort", () => clearTimeout(placing));

  const text = (ptr, len) => new TextDecoder().decode(new Uint8Array(memory().buffer, ptr, len));
  // Ids come as signed numbers, or as text.
  const dom_id = (id) => mark + BigInt.asUintN(64, BigInt(id));
  const active = () => canvas.getRootNode().activeElement;

  function write(el, name, value) {
    if (name === "cuts") cut(nodes.get(ids.get(el)));
    // Only one of all is in the page's order of focus, and that is not said here.
    else if (name === "tabindex") value === null ? el.removeAttribute(name) : el.tabIndex < 0 && (el.tabIndex = -1);
    else if (value === null) el.removeAttribute(name);
    else el.setAttribute(name, refers.has(name) ? dom_id(value) : value);
  }
  // These are the element's own, whatever stands for it.
  const stays = (name) => name === "tabindex" || name === "cuts";
  // A text field says these of itself.
  const native = (name, value) => name === "aria-multiline" || (name === "role" && value === "textbox");
  const dressed = (n) => field !== null && n.el === at;
  const textOf = (n) => (n.number === undefined ? n.pieces : [n.number]);

  // Puts in it the text before each child, the children, and the text after them.
  function fill(n) {
    const pieces = dressed(n) ? [] : textOf(n);
    const want = [];
    for (let i = 0; i < Math.max(n.kids.length, pieces.length); i++) {
      if (pieces[i]) want.push(pieces[i]);
      if (i < n.kids.length) want.push(n.kids[i].el);
    }
    if (n.end) want.push(n.end);
    const had_focus = area.contains(active());
    const kept = new Set(want);
    for (const c of [...n.el.children]) if (!kept.has(c)) c.remove();
    let next = n.el.firstChild;
    for (const w of want) {
      const is_text = next?.nodeType === Node.TEXT_NODE;
      if (typeof w !== "string") {
        if (next === w) next = next.nextSibling;
        else n.el.insertBefore(w, next);
      } else if (is_text) {
        if (next.data !== w) next.data = w;
        next = next.nextSibling;
      } else n.el.insertBefore(document.createTextNode(w), next);
    }
    while (next) {
      const gone = next;
      next = next.nextSibling;
      gone.remove();
    }
    // It went with what had it.
    if (had_focus && !area.contains(active())) root.focus({ preventScroll: true });
  }

  const calls = {
    tree_add(id) {
      const el = document.createElement("div");
      el.id = dom_id(id);
      // A browser that keeps what shows in place as more comes in would scroll the app.
      el.style.cssText = "position: absolute; outline: none; overflow-anchor: none";
      ids.set(el, id);
      nodes.set(id, { id, el, set: new Map(), pieces: [], kids: [], at: [0, 0] });
    },
    tree_set(id, attribute, ptr, len) {
      const n = nodes.get(id);
      const name = names[attribute];
      let value = ptr === 0 ? null : text(ptr, len);
      // VoiceOver on an iPhone tells nobody of a double tap on a number field. There it is a text
      // field, as in apps, with the buttons that step it next to it.
      if (phone && name === "role") {
        if (value === "spinbutton") [value, n.number] = ["textbox", n.number ?? ""];
        else delete n.number;
      }
      if (n.number !== undefined && name.startsWith("aria-value")) {
        if (name === "aria-valuetext") n.number = value ?? "";
        return n.el.isConnected && fill(n);
      }
      value === null ? n.set.delete(name) : n.set.set(name, value);
      if (stays(name) || !dressed(n)) write(n.el, name, value);
      else if (!native(name, value)) write(field, name, value);
    },
    tree_box(id, x, y, w, h) {
      const { el } = nodes.get(id);
      if (!el.isConnected) return put(el, x, y, w, h);
      moved.set(el, [x, y, w, h]);
      soon();
    },
    tree_scroll(id, ...to) {
      scrolled.set(nodes.get(id), to);
      soon();
    },
    tree_fill(id, children, count, ptr, ends, pieces) {
      const n = nodes.get(id);
      n.kids = [...new BigInt64Array(memory().buffer, children, count)].map((k) => nodes.get(k));
      let from = 0;
      n.pieces = [...new Uint32Array(memory().buffer, ends, pieces)].map((to) => text(ptr + from, -from + (from = to)));
      cut(n);
      fill(n);
    },
    tree_focus(id) {
      const was = field;
      dress(null);
      at = nodes.get(id)?.el ?? root;
      if (at !== passing) passing = null;
      dress(was);
    },
    tree_drop(id) {
      moved.delete(nodes.get(id).el);
      scrolled.delete(nodes.get(id));
      nodes.delete(id);
    },
    tree_say(ptr, len, now) {
      const line = document.createElement("div");
      line.textContent = text(ptr, len);
      speakers[now ? 1 : 0].append(line);
      setTimeout(() => line.remove(), said_ms);
    },
  };

  // Has `to`, a text field, be what `at` is to readers, in its place; null gives it back.
  function dress(to) {
    if (to === field) return;
    const from = field;
    field = to;
    if (from) {
      for (const name of names) if (!stays(name)) write(from, name, null);
      from.ariaHidden = "true";
      at.removeAttribute("aria-owns");
    }
    to?.removeAttribute("aria-hidden");
    const n = nodes.get(ids.get(at));
    if (!n || n.el === root) return;
    for (const [name, value] of n.set) {
      if (stays(name)) continue;
      write(at, name, to ? null : value);
      if (to && !native(name, value)) write(to, name, value);
    }
    if (to) {
      to.id ||= `${mark}${to.type}`;
      at.setAttribute("aria-owns", to.id);
    }
    fill(n);
  }

  const on = (type, f, options) => area.addEventListener(type, f, { signal, ...options });
  const node_of = (el) => {
    while (el && el !== area && !ids.has(el)) el = el.parentElement;
    return el === field && field ? ids.get(at) : ids.get(el);
  };
  on("click", (e) => {
    const id = node_of(e.target);
    passing = null;
    if (id === undefined || id === window_id) return;
    tell("zui_act", id, click);
    // A phone shows its keyboard only for a field that gets the focus while it tells of the click.
    turn();
  });
  // A reader scrolls, or has something scrolled into view: the app does it.
  on("scroll", (e) => {
    const box = e.target;
    // A text field follows its caret, where input methods show what to pick.
    if (box === field) return;
    const n = nodes.get(ids.get(box));
    if (n?.end) {
      const at = [box.scrollLeft, box.scrollTop].map((v, i) => Math.min(v, Math.ceil(n.most[i])));
      if (at[0] < box.scrollLeft || at[1] < box.scrollTop) box.scrollTo(...at);
      const by = at.map((v, i) => v - n.at[i]);
      if (by.every((v) => Math.abs(v) < 1)) return;
      n.at = at;
      return tell("zui_scroll", n.id, ...by);
    }
    const by = [box.scrollLeft, box.scrollTop];
    if (by[0] === 0 && by[1] === 0) return;
    // The app does not say that this one scrolls, so nothing here moves, and what came in nearest to
    // the middle is taken to be what is wanted.
    place();
    const seen = box.getBoundingClientRect();
    const middle = [seen.x + seen.width / 2, seen.y + seen.height / 2];
    let nearest = null;
    let least = Infinity;
    for (const el of box.querySelectorAll("[id]")) {
      if (!ids.has(el)) continue;
      const r = el.getBoundingClientRect();
      const inside = (dx, dy) => r.right + dx > seen.x && r.x + dx < seen.right && r.bottom + dy > seen.y && r.y + dy < seen.bottom;
      if (!inside(0, 0) || inside(...by)) continue;
      const far = Math.hypot(r.x + r.width / 2 - middle[0], r.y + r.height / 2 - middle[1]);
      if (far <= least) [nearest, least] = [el, far];
    }
    box.scrollTo(0, 0);
    if (nearest) tell("zui_act", ids.get(nearest), show);
  }, { capture: true });

  return {
    area,
    calls,
    dress,
    // Has the focus when no text field does.
    at: () => at,
    named: (title) => {
      root.role = title ? "region" : null;
      root.ariaLabel = title || null;
    },
    // The app is told of an element that got the focus from elsewhere.
    ask(el) {
      const id = node_of(el);
      if (id === undefined || id === window_id || el === at || el === field) return;
      passing = passed.includes(el.role) ? el : null;
      tell("zui_act", id, focus);
    },
    passing: () => passing !== null && passing === at && passing === active(),
    used: () => (passing = null),
    // Over the canvas: `x` and `y` from where it is placed, in CSS pixels.
    cover: (x, y, width, height) => put(area, x, y, width, height),
  };
}
