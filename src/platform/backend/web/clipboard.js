// The clipboard's text, for an app on a canvas. A page may write to it when the user presses
// something, and gets what is in it only with the browser's own pasting, or by asking the user.

const primary = (mac) => (mac ? 8 : 2);
const refused = (e) => console.warn(`ZUI: the clipboard is not to be had (${e.message})`);

// `tell` calls a function of the app; `all` has the focus for it. Until `signal`.
export function board({ tell, all, mac, signal }) {
  let pasting = null;
  // Waits for the paste event of a key, in case none comes.
  let late = 0;
  let press = null;
  // The browser's own copying: what goes with it.
  let copying = null;
  let own = null;
  let by_key = false;

  const on = (type, f) => all.forEach((el) => el.addEventListener(type, f, { signal }));
  on("paste", (e) => {
    e.preventDefault();
    clearTimeout(late);
    pasting = e.clipboardData.getData("text/plain");
    const key = press;
    press = null;
    try {
      if (!key?.() && pasting !== "") tell("zui_paste", pasting);
    } finally {
      pasting = null;
    }
  });
  for (const [type, key] of [["copy", "c"], ["cut", "x"]]) {
    on(type, (e) => {
      if (own !== null) {
        e.clipboardData.setData("text/plain", own);
        return e.preventDefault();
      }
      // From the browser's menu, or a key the app had no use for.
      if (by_key) return;
      copying = e.clipboardData;
      for (const down of [true, false]) if (tell("zui_key", down, key.charCodeAt(0), primary(mac), false, false)) e.preventDefault();
      copying = null;
    });
  }

  return {
    pasting: () => pasting,
    pressed() {
      by_key = true;
      setTimeout(() => (by_key = false));
    },
    await_paste(f) {
      press = f;
      late = setTimeout(() => {
        press = null;
        f();
      });
    },
    copy(text) {
      if (copying) return copying.setData("text/plain", text), true;
      if (navigator.clipboard) return navigator.clipboard.writeText(text).catch(refused), true;
      // A page that did not come by HTTPS.
      own = text;
      const done = document.execCommand("copy");
      own = null;
      return done;
    },
    ask() {
      if (!navigator.clipboard?.readText) return refused(new Error("no HTTPS"));
      navigator.clipboard.readText().then((text) => tell("zui_paste", text), refused);
    },
  };
}
