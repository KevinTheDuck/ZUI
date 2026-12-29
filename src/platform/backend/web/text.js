// What the user types on a canvas. A browser gives text only to a field, so while the app takes text
// one has the focus that nobody sees. It is at the app's caret and holds the text around it, so that
// input methods, corrections and the keyboards of phones work as in any field; what they change in it
// is told to the app.

// As `element.TextInput.Keyboard` counts.
const keyboards = ["text", "decimal", "numeric", "tel", "email", "url", "search"];
const multiline = 1, secret = 2, away = 4, keyboard_shift = 3;

// Phones zoom in on text smaller than 16 px.
const font = "16px sans-serif";

const count = (text) => [...text].length;
const joined = (text, at) => at > 0 && /^[\udc00-\udfff]/.test(text.slice(at)) && /[\ud800-\udbff]$/.test(text.slice(0, at));

function make(area, name, type) {
  const field = document.createElement(name);
  if (type) field.type = type;
  field.tabIndex = -1;
  field.spellcheck = false;
  field.autocomplete = "off";
  field.ariaHidden = "true";
  field.style.cssText = `position: absolute; left: 0; top: 0; width: 1px; height: 1em; margin: 0; border: 0; padding: 0;
    outline: none; resize: none; overflow: hidden; white-space: pre; font: ${font}`;
  area.append(field);
  return field;
}

// `tell` calls a function of the app; `tree` has its elements. Until `signal`.
export function typing(canvas, { tell, tree, mac, signal }) {
  const lines = make(tree.area, "textarea");
  const line = make(tree.area, "input", "text");
  const hidden = make(tree.area, "input", "password");
  const fields = [lines, line, hidden];
  const tab_index = canvas.tabIndex;
  // The one in use while the app takes text.
  let field = null;
  // What the app has: `field` differs from it only while something is being changed.
  let had = { id: 0, text: "", start: 0, end: 0 };
  let composing = false;
  // The app went on to other text, which what is composed does not belong to.
  let dropping = false;

  const active = () => canvas.getRootNode().activeElement;
  const within = (el) => el === canvas || tree.area.contains(el);
  const has_focus = () => within(active());
  // The one of all that has the app's place in the page's order of focus, and the focus while the app
  // has it.
  let holder = canvas;
  // Focus goes from one to another by the app's doing.
  let moving = false;
  function quietly(f) {
    const was = moving;
    moving = true;
    f();
    moving = was;
  }
  function hold() {
    const taking = tree.passing() ? null : field;
    tree.dress(taking);
    const to = taking ?? tree.at();
    if (to !== holder) {
      holder.tabIndex = -1;
      to.tabIndex = tab_index;
      holder = to;
    }
    if (has_focus() && active() !== to) quietly(() => to.focus({ preventScroll: true }));
  }
  function focus() {
    hold();
    if (!has_focus()) holder.focus({ preventScroll: true });
  }

  // What was changed around the caret, which is after it.
  function change() {
    const now = field.value;
    const was = had.text;
    let same_after = 0;
    const after = Math.min(was.length - had.end, now.length - field.selectionEnd);
    while (same_after < after && now.at(-1 - same_after) === was.at(-1 - same_after)) same_after++;
    let start = 0;
    const before = Math.min(had.start, now.length - same_after);
    while (start < before && now[start] === was[start]) start++;
    // Not within a character.
    if (joined(now, start) || joined(was, start)) start--;
    if (joined(now, now.length - same_after) || joined(was, was.length - same_after)) same_after--;
    return {
      text: now.slice(start, now.length - same_after),
      before: count(was.slice(start, had.start)),
      after: count(was.slice(had.end, was.length - same_after)),
      cursor: count(now.slice(start, field.selectionEnd)),
    };
  }
  function commit({ text, before, after }) {
    had = { ...had, text: field.value, start: field.selectionEnd, end: field.selectionEnd };
    // From a keyboard that sends no key for it.
    if (text === "\n" && before === 0 && after === 0) {
      for (const down of [true, false]) tell("zui_key", down, 0x0d, 0, false, false);
      return;
    }
    tell("zui_text", text, before, after);
  }
  function changed() {
    if (field.value === had.text && had.start === had.end) return false;
    const c = change();
    if (composing && c.before === 0 && c.after === 0) tell("zui_composing", c.text, c.cursor);
    else commit(c);
    return true;
  }

  for (const f of fields) {
    const on = (type, g) => f.addEventListener(type, g, { signal });
    // The app has its own.
    on("beforeinput", (e) => {
      if (/^(history|format)/.test(e.inputType)) e.preventDefault();
    });
    on("input", () => {
      if (f === field && !dropping) changed();
    });
    on("compositionstart", () => (composing = true));
    on("compositionend", () => {
      composing = false;
      if (f === field && !dropping && !changed()) tell("zui_composing", "", 0);
    });
  }
  signal.addEventListener("abort", () => {
    canvas.tabIndex = tab_index;
  });

  // The keyboards of phones move the caret, and menus of the browser's select all.
  function selected() {
    if (!field || composing || dropping || active() !== field || field.value !== had.text) return;
    const { selectionStart: start, selectionEnd: end } = field;
    if (start === had.start && end === had.end) return;
    const far = (from, to) => (from < to ? count(had.text.slice(from, to)) : -count(had.text.slice(to, from)));
    const by = [far(had.start, start), far(had.end, end)];
    had = { ...had, start, end };
    tell("zui_selected", ...by);
  }
  // Some browsers tell the page of it, some the field.
  for (const el of [document, ...fields]) el.addEventListener("selectionchange", selected, { signal });

  // iPhones move the caret to where a finger on the keyboard has it, so there the field is as large
  // as its text, with its caret at the app's.
  const pen = mac && navigator.maxTouchPoints > 1 ? new OffscreenCanvas(1, 1).getContext("2d") : null;
  if (pen) pen.font = font;
  let caret = { left: 0, top: 0, height: 16 };
  function place() {
    let { left, top, height } = caret;
    const style = { left, top, width: 1, height };
    if (pen && field) {
      const wide = (text) => pen.measureText(text).width;
      const above = field.value.slice(0, had.end).split("\n");
      const all = field.value.split("\n");
      style.left -= wide(above.at(-1));
      style.top -= (above.length - 1) * height;
      style.width = Math.max(...all.map(wide)) + height;
      style.height *= all.length;
      field.style.lineHeight = `${height}px`;
    }
    for (const f of fields) for (const name in style) f.style[name] = `${style[name]}px`;
  }

  function use(to) {
    if (field === to) return;
    const from = field;
    dropping = true;
    field = to;
    // From one to another at once; what else has the focus is known once the app has drawn.
    if (from && to) hold();
    if (from) from.value = "";
    composing = dropping = false;
  }

  function finish() {
    field.blur();
    field.focus({ preventScroll: true });
  }

  return {
    within,
    has_focus,
    focus,
    hold,
    selected,
    moving: () => moving,
    active: () => field !== null,
    // A press elsewhere takes what is composed as it is.
    settle() {
      if (composing) quietly(finish);
    },
    // Asked for again, the user wants a keyboard they put away.
    input(on) {
      if (on && field && field.inputMode !== "none") navigator.virtualKeyboard?.show();
      use(on ? (field ?? lines) : null);
    },
    area(x, y, height) {
      // Out of sight, the browser would scroll to it.
      const [left, top] = [[x, tree.area.clientWidth - 1], [y, tree.area.clientHeight - height]].map(([v, most]) => Math.max(0, Math.min(v, most)));
      caret = { left, top, height };
      place();
    },
    // The text the app has around the caret, with `start` to `end` selected.
    show(id, text, start, end, how) {
      if (!field) return;
      if (composing) {
        if (id === had.id) return;
        dropping = true;
        quietly(finish);
        composing = dropping = false;
      }
      const to = how & secret ? hidden : how & multiline ? lines : line;
      const mode = how & away ? "none" : keyboards[how >> keyboard_shift];
      const waited = to.inputMode === "none" && mode !== "none";
      if (to.inputMode !== mode) to.inputMode = mode;
      use(to);
      if (waited && has_focus()) {
        navigator.virtualKeyboard?.show();
        // An iPhone shows it only for a field that gets the focus anew.
        if (pen && active() === field) quietly(finish);
      }
      if (how & secret) [text, start, end] = ["•".repeat(count(text)), count(text.slice(0, start)), count(text.slice(0, end))];
      const go = how & multiline ? "enter" : "done";
      if (field.enterKeyHint !== go) field.enterKeyHint = go;
      had = { id, text, start, end };
      // Setting what is there already would have a keyboard start over.
      if (field.value !== text) field.value = text;
      if (field.selectionStart !== start || field.selectionEnd !== end) field.setSelectionRange(start, end);
      if (pen) place();
    },
  };
}
