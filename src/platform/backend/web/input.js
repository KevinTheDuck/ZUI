// Mouse, touch and keys on a canvas, told to its app: the `zui_` functions of `Platform.zig`. What
// the app does nothing with is left to the page and the browser.

const named = {
  Backspace: 0x08, Tab: 0x09, Enter: 0x0d, Escape: 0x1b, Delete: 0x7f, Insert: 0x40000049, Home: 0x4000004a,
  PageUp: 0x4000004b, End: 0x4000004d, PageDown: 0x4000004e, ArrowRight: 0x4000004f, ArrowLeft: 0x40000050,
  ArrowDown: 0x40000051, ArrowUp: 0x40000052,
};
const f1 = 0x4000003a;
// What keys type alone on most keyboards, for browsers that do not tell.
const usual = {
  Minus: "-", Equal: "=", BracketLeft: "[", BracketRight: "]", Backslash: "\\", Semicolon: ";", Quote: "'",
  Backquote: "`", Comma: ",", Period: ".", Slash: "/",
};
const start = 0, move = 1, end = 2, cancel = 3;

export const on_mac = /mac|iphone|ipad/i.test(navigator.userAgentData?.platform ?? navigator.platform);

const one = (text) => [...text].length === 1;

// Where an event is in the app, and what is held with it.
export function about(origin) {
  const altgr = (e) => e.getModifierState?.("AltGraph") ?? false;
  return {
    place: (e) => [e.offsetX - origin()[0], e.offsetY - origin()[1]],
    // Windows has AltGr hold Control and Alt as well.
    mods: (e) => e.shiftKey | ((e.ctrlKey && !altgr(e)) << 1) | ((e.altKey && !altgr(e)) << 2) | (e.metaKey << 3),
  };
}

// `tell` calls a function of the app and returns what it says; `origin` returns where the app starts
// in the canvas, in CSS pixels; `text` is what `typing` gives, `tree` and `clipboard` what those do.
// `turn` has the app draw at once. Listens until `signal`.
export function listen(canvas, { tell, turn, origin, text, tree, clipboard, signal }) {
  const on = (target, type, f, options) => target.addEventListener(type, f, { signal, ...options });
  // The canvas, and the elements that have the focus for it.
  const on_focused = (type, f) => [canvas, tree.area].forEach((el) => on(el, type, f));
  const altgr = (e) => e.getModifierState("AltGraph");
  const { mods, place } = about(origin);

  // Presses come as mouse events, which count clicks, and moves as pointer events, which are finer.
  let at = [0, 0];
  // Held in place, the pointer only tells how far it would have moved.
  const kept = () => document.pointerLockElement === canvas;
  const point = (e) => (at = kept() ? [at[0] + e.movementX, at[1] + e.movementY] : place(e));
  // Whether the app does something with where the finger went.
  let follows = false;
  const touch = (phase, e, at = place(e)) => {
    follows = tell("zui_touch", phase, e.pointerId, ...at, mods(e));
  };
  // VoiceOver on an iPhone clicks on an element, and before that has a finger go down and up on the
  // middle of it, both at once. Only the click is what was asked for, so there a finger is told of
  // when that would be over.
  const imitates = on_mac && navigator.maxTouchPoints > 1;
  const at_once = 8;
  const { port1: later, port2: now } = new MessageChannel();
  signal.addEventListener("abort", () => later.close());
  let waits = null;
  // A tap gets the focus as it ends: iPhones show no keyboard for a field that had it before. A finger
  // that scrolls does not get it.
  const slack = 10;
  let from = [0, 0];
  const taps = (e) => e.isPrimary && Math.hypot(e.clientX - from[0], e.clientY - from[1]) < slack;
  function down(e, at) {
    if (e.isPrimary) from = [e.clientX, e.clientY];
    text.settle();
    touch(start, e, at);
  }
  function went() {
    const w = waits;
    waits = null;
    if (w) down(w.e, w.at);
  }
  later.onmessage = went;
  const fingers = (phase) => (e) => {
    if (e.pointerType !== "touch") return;
    if (phase === end && waits?.e.pointerId === e.pointerId && e.timeStamp - waits.e.timeStamp < at_once) return void (waits = null);
    went();
    touch(phase, e);
    return true;
  };
  const moved = (e) => {
    // Let go of, it comes back to where it was held.
    if (e.pointerType === "touch" || (kept() && !e.buttons)) return;
    tell("zui_moved", ...point(e), mods(e));
  };
  on(canvas, "pointerenter", moved);
  on(canvas, "pointermove", moved);
  on(canvas, "pointermove", fingers(move));
  on(canvas, "pointerleave", (e) => {
    if (e.pointerType !== "touch") tell("zui_event", mouse_left);
  });
  // Safari has a tap come once more as a click of the mouse.
  let by_finger = false;
  let again = false;
  on(canvas, "pointerdown", (e) => {
    tree.used();
    by_finger = e.pointerType === "touch";
    if (by_finger) {
      // No mouse events besides.
      e.preventDefault();
      went();
      if (!imitates) return down(e);
      waits = { e, at: place(e) };
      return now.postMessage(null);
    }
    canvas.setPointerCapture(e.pointerId);
    point(e);
  });
  on(canvas, "pointerup", (e) => {
    if (e.pointerType !== "touch") return void point(e);
    const tapped = fingers(end)(e) && taps(e);
    // A phone shows its keyboard only for a field that gets the focus while it tells of the finger.
    turn();
    if (tapped) text.focus();
  });
  on(canvas, "pointercancel", fingers(cancel));
  // Comes after the pointer's. A page that scrolls by fingers leaves alone those the app follows.
  on(canvas, "touchmove", (e) => {
    if (follows && e.cancelable) e.preventDefault();
  }, { passive: false });
  // Back and forward are the browser's.
  const sides = 3;
  on(canvas, "mousedown", (e) => {
    if (e.button >= sides) return;
    e.preventDefault();
    again = by_finger;
    if (again) return;
    text.settle();
    text.focus();
    tell("zui_button", true, ...at, e.button, e.detail, mods(e));
  });
  on(canvas, "mouseup", (e) => {
    if (e.button < sides && !again) tell("zui_button", false, ...at, e.button, e.detail, mods(e));
  });
  // Apps have their own.
  on(canvas, "contextmenu", (e) => e.preventDefault());

  // Browsers do not tell a touchpad from a wheel, which turns by whole notches.
  const lately = 200;
  let touchpad_at = -Infinity;
  function by_touchpad(e) {
    const whole = e.deltaMode !== 0 || (e.wheelDeltaX % 120 === 0 && e.wheelDeltaY % 120 === 0);
    if (whole && e.timeStamp - touchpad_at > lately) return false;
    touchpad_at = e.timeStamp;
    return true;
  }
  let ctrl_held = false;
  let pinching = 0;
  // One that scrolled the app to its end does not go on in the page.
  const latch = 300;
  let took_at = -Infinity;
  on(canvas, "wheel", (e) => {
    // Read before `deltaMode`, Firefox gives pixels.
    let { deltaX: dx, deltaY: dy } = e;
    const unit = [1, 40, canvas.clientHeight][e.deltaMode];
    [dx, dy] = [dx * unit, dy * unit];
    let took;
    if (e.ctrlKey && !ctrl_held) {
      // Fingers closing on a touchpad come as a wheel with a Control key nobody holds.
      const pinch = (phase, scale) => tell("zui_pinch", phase, ...place(e), scale, mods(e) & ~2);
      if (!pinching) pinch(start, 1);
      took = pinch(move, Math.exp(-dy / 100));
      clearTimeout(pinching);
      pinching = setTimeout(() => {
        pinching = 0;
        pinch(end, 1);
      }, lately);
    } else {
      took = tell("zui_wheel", ...place(e), dx, dy, by_touchpad(e), mods(e));
    }
    if (took) took_at = e.timeStamp;
    if (e.timeStamp - took_at < latch) e.preventDefault();
  }, { passive: false });

  // Keys go by what they type alone, whatever is held with them.
  let layout = null;
  navigator.keyboard?.getLayoutMap?.().then((map) => (layout = map), () => {});
  const learned = new Map();
  // Only Chromium tells the layout. The others have its letters here.
  const lettered = ({ keyCode: c }) => (c >= 65 && c <= 90 ? String.fromCharCode(c) : null);
  function alone(e) {
    const digit = /^Digit(\d)$/.exec(e.code);
    if (digit) return digit[1];
    let key = e.key;
    if (one(key) && !e.shiftKey && !e.altKey && !altgr(e)) learned.set(e.code, key);
    else key = layout?.get(e.code) ?? learned.get(e.code) ?? (/^Key/.test(e.code) ? lettered(e) : usual[e.code]) ?? key;
    // Alphabets other than Latin have shortcuts where Latin has its letters.
    const letter = /^Key([A-Z])$/.exec(e.code);
    if (letter && !(key.codePointAt(0) < 0x80)) key = letter[1];
    return one(key) ? key.toLowerCase() : "";
  }
  function code_of(e) {
    if (Object.hasOwn(named, e.key)) return named[e.key];
    const f = /^F(\d+)$/.exec(e.key);
    if (f) return f[1] <= 12 ? f1 + Number(f[1]) - 1 : 0;
    return alone(e).codePointAt(0) ?? 0;
  }
  const held = new Map();
  // Those that would move the caret of the field nobody sees.
  const moves = /^(Arrow|Home|End|Page)/;
  on_focused("keydown", (e) => {
    // A reader presses keys on an element of its choice.
    tree.ask(e.target);
    tree.used();
    text.hold();
    // An input method has it.
    if (e.isComposing || e.keyCode === 229) return;
    const code = code_of(e);
    if (code === 0) return;
    const typed = one(e.key) && (altgr(e) || (on_mac && e.altKey)) && e.key.toLowerCase() !== alone(e);
    held.set(e.code, code);
    const press = () => tell("zui_key", true, code, mods(e), e.repeat, typed);
    // What to paste comes with an event of its own, right after.
    const main = on_mac ? e.metaKey : e.ctrlKey;
    if ((main && !e.altKey && code === "v".charCodeAt(0)) || (e.shiftKey && e.key === "Insert")) return clipboard.await_paste(press);
    let took = press();
    clipboard.pressed();
    const types = one(e.key) && (typed || !(e.ctrlKey || e.altKey || e.metaKey));
    // A field gets text of itself.
    if (!took && types && !text.active()) took = tell("zui_text", e.key, 0, 0);
    if (took || (text.active() && moves.test(e.key))) e.preventDefault();
  });
  const lift = (e, name) => {
    const code = held.get(name);
    if (code === undefined) return;
    held.delete(name);
    tell("zui_key", false, code, mods(e), false, false);
  };
  on_focused("keyup", (e) => {
    lift(e, e.code);
    // macOS does not tell of keys let go while Command was down.
    if (e.key === "Meta") for (const name of [...held.keys()]) lift(e, name);
  });
  on_focused("focusout", (e) => {
    if (text.moving() || text.within(e.relatedTarget) || text.has_focus()) return;
    held.clear();
    tell("zui_event", focus_lost);
  });
  // Where Tab came from outside, it goes on to the app's first control, or its last.
  let tabbed = null;
  on(window, "keydown", (e) => {
    ctrl_held = e.ctrlKey;
    if (e.key !== "Tab" || text.has_focus()) return;
    tabbed = e.shiftKey;
    setTimeout(() => (tabbed = null));
  }, { capture: true });
  on(window, "keyup", (e) => (ctrl_held = e.ctrlKey), { capture: true });
  on(window, "blur", () => (ctrl_held = false));
  on_focused("focusin", (e) => {
    if (text.moving()) return;
    // Focused by the page, or by a reader.
    if (e.target === canvas) text.hold();
    else tree.ask(e.target);
    if (text.within(e.relatedTarget)) return;
    tell("zui_event", focus_gained);
    if (tabbed !== null) tell("zui_key", true, named.Tab, tabbed ? 1 : 0, false, false);
  });
}

// `Told` in `Platform.zig`.
export const close = 0, resized = 1, scale_changed = 2, exposed = 3, seen = 4, unseen = 5, focus_lost = 6, mouse_left = 7,
  theme = 8, motion = 9, focus_gained = 10;
