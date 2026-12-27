// Drives Firefox by WebDriver BiDi, asked in the words of the DevTools protocol that `drive.mjs` uses.
//
//   MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1 firefox --headless --profile <empty folder> --remote-debugging-port 9222
//
// It is asked for its own insides, for what BiDi lacks: input methods, downloads, and what it tells
// screen readers. Its profile needs `dom.events.testing.asyncClipboard`. The page and the files are
// this program's, so Firefox may run on another machine that has the two ports.
import { readFile, writeFile } from "node:fs/promises";
import { basename, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { settle } from "./tree.mjs";

const held_keys = { Shift: "\uE008", Control: "\uE009", Alt: "\uE00A", Meta: "\uE03D" };
const keys = {
  ...held_keys, Enter: "\uE007", Tab: "\uE004", Backspace: "\uE003", Delete: "\uE017", Escape: "\uE00C", End: "\uE010", Home: "\uE011",
  ArrowLeft: "\uE012", ArrowUp: "\uE013", ArrowRight: "\uE014", ArrowDown: "\uE015", F5: "\uE035", F6: "\uE036",
};

export async function drive({ at, gone }, heard) {
  const socket = new WebSocket(`${at}/session`);
  const asked = new Map();
  let last = 0;
  const saved = [];
  function ask(method, params = {}) {
    socket.send(JSON.stringify({ id: ++last, method, params }));
    return new Promise((resolve, reject) => asked.set(last, { resolve, reject, method }));
  }
  socket.onmessage = ({ data }) => {
    const { id, method, params: p, result, error, message } = JSON.parse(data);
    if (method === "log.entryAdded" && p.level === "error" && !p.text.includes("/favicon.ico")) heard.problem(p.text);
    if (method === "log.entryAdded" && p.type === "console" && p.method === "log") heard.line(p.args.map((a) => a.value).join(" "));
    if (method === "input.fileDialogOpened") heard.chooser({ mode: p.multiple ? "selectMultiple" : "selectSingle", backendNodeId: p.element.sharedId });
    if (method === "browsingContext.downloadEnd" && p.status === "complete") saved.push(p.filepath);
    if (id === undefined || id === null) return;
    const to = asked.get(id);
    asked.delete(id);
    error ? to.reject(new Error(`${to.method}: ${error}: ${message}`)) : to.resolve(result);
  };
  await new Promise((resolve, reject) => ((socket.onopen = resolve), (socket.onerror = () => reject(new Error(`no Firefox at ${at}`)))));
  socket.onclose = gone;
  await ask("session.new", { capabilities: { alwaysMatch: { unhandledPromptBehavior: { file: "ignore" } } } });
  await ask("session.subscribe", { events: ["log.entryAdded", "input.fileDialogOpened", "browsingContext.downloadEnd"] });
  // Nothing kept from before.
  const { userContext } = await ask("browser.createUserContext");
  const { context } = await ask("browsingContext.create", { type: "tab", userContext });
  const own = (await ask("browsingContext.getTree", { "moz:scope": "chrome" })).contexts[0].context;

  async function run(target, code, args = []) {
    const { result, exceptionDetails: e } = await ask("script.callFunction", {
      functionDeclaration: `async (...args) => JSON.stringify(await (${code})(...args.map((a) => typeof a === "string" ? JSON.parse(a) : a)))`,
      arguments: args.map((a) => a?.sharedId ? a : { type: "string", value: JSON.stringify(a) }),
      target: { context: target }, awaitPromise: true, userActivation: target === context,
    });
    if (e) throw new Error(e.text);
    return result.value === undefined ? undefined : JSON.parse(result.value);
  }
  const inside = (f, ...args) => run(own, f.toString(), args);
  const in_page = (f, ...args) => run(context, f.toString(), args);

  // On before the page is there, and until the end, as for a reader.
  await inside(() => {
    globalThis.zui_reader = Cc["@mozilla.org/accessibilityService;1"].getService(Ci.nsIAccessibilityService);
    globalThis.zui_typing = Cc["@mozilla.org/text-input-processor;1"].createInstance(Ci.nsITextInputProcessor);
    // The one for files gives up at once when nobody sees it.
    globalThis.zui_picker ??= {
      picked: [],
      QueryInterface: ChromeUtils.generateQI(["nsIFilePicker"]),
      init() {},
      appendFilters() {},
      appendRawFilter() {},
      get file() { return this.picked[0]; },
      get files() { return this.picked[Symbol.iterator](); },
      open(done) { this.done = done; },
    };
    const picker = globalThis.zui_picker;
    Components.manager.QueryInterface(Ci.nsIComponentRegistrar).registerFactory(
      Services.uuid.generateUUID(), "", "@mozilla.org/filepicker;1", { createInstance: (iid) => picker.QueryInterface(iid) });
  });

  const act = (...actions) => ask("input.performActions", { context, actions });
  const mouse = (...actions) => act({ type: "pointer", id: "mouse", parameters: { pointerType: "mouse" }, actions });
  const finger = (...actions) => act({ type: "pointer", id: "finger", parameters: { pointerType: "touch" }, actions });
  const spot = (p) => ({ type: "pointerMove", x: Math.round(p.x), y: Math.round(p.y) });
  const buttons = { left: 0, middle: 1, right: 2 };
  let pressed = 0;

  const does = {
    async "Runtime.evaluate"({ expression }) {
      try {
        // What a block ends with, as DevTools give.
        return { result: { value: await in_page((code) => (0, eval)(code), expression) } };
      } catch (e) {
        return { exceptionDetails: { text: e.message } };
      }
    },
    "Page.navigate": ({ url }) => ask("browsingContext.navigate", { context, url, wait: "none" }),
    "Page.setInterceptFileChooserDialog": () => {},
    async "Page.captureScreenshot"({ clip: { x, y, width, height } }) {
      return ask("browsingContext.captureScreenshot", { context, origin: "document", clip: { type: "box", x, y, width, height } });
    },
    "Emulation.setDeviceMetricsOverride": ({ width, height, deviceScaleFactor }) => ask("browsingContext.setViewport", { context, viewport: { width, height }, devicePixelRatio: deviceScaleFactor }),
    "Emulation.setEmulatedMedia": ({ features }) => inside((dark, still) => {
      Services.prefs.setIntPref("layout.css.prefers-color-scheme.content-override", dark ? 0 : 1);
      Services.prefs.setIntPref("ui.prefersReducedMotion", still ? 1 : 0);
    }, features[0].value === "dark", features[1].value === "reduce"),
    async "Emulation.setUserAgentOverride"({ userAgent, platform }) {
      await ask("emulation.setUserAgentOverride", { contexts: [context], userAgent });
      await ask("script.addPreloadScript", { contexts: [context], functionDeclaration: `() => Object.defineProperty(Navigator.prototype, "platform", { get: () => ${JSON.stringify(platform)} })` });
    },
    // The profile allows it.
    "Browser.grantPermissions": () => {},
    async "Browser.setDownloadBehavior"({ downloadPath }) {
      const folder = await inside(() => {
        const to = Services.dirsvc.get("ProfD", Ci.nsIFile);
        to.append("saved");
        return to.path;
      });
      await ask("browser.setDownloadBehavior", { downloadBehavior: { type: "allowed", destinationFolder: folder } });
      (async () => {
        while (saved.length === 0) await sleep(50);
        const [path] = saved.splice(0);
        await writeFile(join(downloadPath, basename(path.replaceAll("\\", "/"))), await inside((path) => IOUtils.readUTF8(path), path));
        await inside((path) => IOUtils.remove(path), path);
      })();
    },

    async "Input.dispatchMouseEvent"({ type, x, y, button, clickCount, deltaX, deltaY, modifiers }) {
      if (type === "mouseWheel" && modifiers) {
        // Control that no key holds is a pinch.
        return in_page((x, y, deltaY) => void document.elementFromPoint(x, y).dispatchEvent(
          new WheelEvent("wheel", { clientX: x, clientY: y, deltaY, ctrlKey: true, bubbles: true, cancelable: true })), x, y, deltaY);
      }
      if (type === "mouseWheel") return act({ type: "wheel", id: "wheel", actions: [{ type: "scroll", x: Math.round(x), y: Math.round(y), deltaX, deltaY }] });
      if (type === "mouseMoved") return mouse(spot({ x, y }));
      const [down, up] = ["pointerDown", "pointerUp"].map((type) => ({ type, button: buttons[button] }));
      if (type === "mouseReleased") return mouse(spot({ x, y }), up);
      // Firefox counts clicks by itself, and only those asked for at once: the ones before come again.
      if (clickCount === 1) await sleep(Math.max(0, pressed + 550 - Date.now()));
      pressed = Date.now();
      return mouse(spot({ x, y }), ...Array(clickCount - 1).fill([down, up]).flat(), down);
    },
    "Input.dispatchTouchEvent": ({ type, touchPoints: [p] }) => finger(...(p ? [spot(p)] : []), ...{ touchStart: [{ type: "pointerDown", button: 0 }], touchEnd: [{ type: "pointerUp", button: 0 }], touchMove: [] }[type]),
    async "Input.dispatchKeyEvent"({ type, key, code, modifiers }) {
      const down = type !== "keyUp";
      // A shortcut on one that a keyboard of the United States lacks.
      if (modifiers && key.length === 1 && key > "~") {
        return in_page((type, how) => void document.activeElement.dispatchEvent(new KeyboardEvent(type, { ...how, bubbles: true, cancelable: true })),
          down ? "keydown" : "keyup", { key, code, ctrlKey: true });
      }
      return act({ type: "key", id: "keys", actions: [{ type: down ? "keyDown" : "keyUp", value: keys[key] ?? key }] });
    },
    "Input.imeSetComposition": ({ text, selectionStart }) => inside((text, caret) => {
      const processor = globalThis.zui_typing;
      const browser = Services.wm.getMostRecentWindow("navigator:browser");
      browser.gBrowser.selectedBrowser.focus();
      if (!processor.beginInputTransactionForTests(browser)) throw new Error("no input method");
      if (text === "") return void processor.cancelComposition();
      processor.setPendingCompositionString(text);
      processor.appendClauseToPendingComposition(text.length, processor.ATTR_RAW_CLAUSE);
      processor.setCaretInPendingComposition(caret);
      processor.flushPendingComposition();
    }, text, selectionStart),
    "Input.insertText": ({ text }) => inside((text) => globalThis.zui_typing.commitCompositionWith(text), text),
    async "Input.dispatchDragEvent"({ type, x, y, data }) {
      const files = await Promise.all((data.files ?? []).map(async (f) => [basename(f), await readFile(f, "utf8")]));
      return in_page((type, x, y, files, items) => {
        const dataTransfer = new DataTransfer();
        for (const [name, text] of files) dataTransfer.items.add(new File([text], name));
        for (const { mimeType, data } of items) dataTransfer.setData(mimeType, data);
        document.elementFromPoint(x, y).dispatchEvent(new DragEvent(type, { dataTransfer, clientX: x, clientY: y, bubbles: true, cancelable: true }));
      }, type.toLowerCase(), x, y, files, data.items);
    },

    async "DOM.setFileInputFiles"({ files }) {
      const given = await Promise.all(files.map(async (f) => [basename(f), await readFile(f, "utf8")]));
      await inside(async (given) => {
        const picker = globalThis.zui_picker;
        picker.picked = [];
        for (const [name, text] of given) {
          const file = Services.dirsvc.get("ProfD", Ci.nsIFile);
          file.append(name);
          await IOUtils.writeUTF8(file.path, text);
          picker.picked.push(file);
        }
        picker.done.done(Ci.nsIFilePicker.returnOK);
      }, given);
    },
    "DOM.resolveNode": ({ backendNodeId }) => ({ object: { objectId: backendNodeId } }),
    "Runtime.callFunctionOn": async ({ objectId, functionDeclaration }) => ({ result: { value: await run(context, `(input) => (${functionDeclaration}).call(input)`, [{ sharedId: objectId }]) } }),
  };

  // What Firefox tells screen readers of an app, in the lines of `tree.mjs`.
  async function given(app, unseen) {
    const [first, placed, holder, current] = await in_page((app) => {
      const area = document.getElementById(app).nextElementSibling;
      return [area.firstElementChild.children[0]?.id ?? "", [...area.querySelectorAll("[aria-posinset]")].map((el) => el.id), document.activeElement?.id, document.activeElement?.getAttribute("aria-activedescendant")];
    }, app);
    return settle(await inside(look, first, unseen, placed, holder, current));
  }

  return {
    given,
    send: async (method, params = {}) => (await does[method](params)) ?? {},
    async close() {
      socket.onclose = null;
      await ask("browser.removeUserContext", { userContext }).catch(() => {});
      await ask("session.end").catch(() => {});
      socket.close();
    },
  };
}

// Runs in Firefox itself. `first` is the id of an element at the top of the app's.
function look(first, unseen, placed, holder, current) {
  const service = globalThis.zui_reader;
  const { gBrowser } = Services.wm.getMostRecentWindow("navigator:browser");
  const known = (n) => (n instanceof Ci.nsIAccessible, n);
  const kids = (n) => Array.from({ length: n.childCount }, (_, i) => known(n.getChildAt(i)));
  const find = (n) => {
    if (n.id === first) return n;
    for (const c of kids(n)) {
      const found = find(c);
      if (found) return found;
    }
    return null;
  };
  const outer = service.getAccessibleFor(gBrowser.selectedBrowser);
  const top = outer && find(outer);
  if (!top) return [];
  const flags = (n) => {
    const [state, extra] = [{}, {}];
    n.getState(state, extra);
    const list = service.getStringStates(state.value, extra.value);
    return new Set(Array.from({ length: list.length }, (_, i) => list.item(i)));
  };
  const names = { "text leaf": "text", entry: "textbox", section: "generic", paragraph: "generic" };
  const out = [];
  const text = (n) => n.childCount === 0 ? (service.getStringRole(n.role) === "text leaf" ? n.name : "") : kids(n).map(text).join("");
  let [at, has_current] = [-1, false];
  const visit = (n, depth) => {
    if (unseen.includes(n.id)) return;
    const said = service.getStringRole(n.role);
    if (said === "text leaf" || said === "statictext") return;
    const has = {};
    for (const a of n.attributes?.enumerate() ?? []) has[a.key] = a.value;
    const is = flags(n);
    let role = has["xml-roles"]?.split(" ")[0] ?? names[said] ?? said;
    if (role === "generic" && kids(n).some((c) => service.getStringRole(c.role) === "text leaf" && c.name.trim())) role = "label";
    const value = n.QueryInterface(Ci.nsIAccessible).value ?? "";
    let range = null;
    try {
      const r = n.QueryInterface(Ci.nsIAccessibleValue);
      if (["slider", "spinbutton", "progressbar", "separator"].includes(role) && !Number.isNaN(r.currentValue)) range = [r.currentValue, r.minimumValue, r.maximumValue];
    } catch {}
    // How far is not known.
    const unknown = role === "progressbar" && is.has("mixed");
    if (unknown) range = null;
    const checks = ["checkbox", "switch", "radio", "menuitemcheckbox", "menuitemradio", "option"].includes(role) && is.has("checkable");
    const number = (name) => Number(has[name] ?? 0);
    if (n.id === holder) at = out.length;
    if (is.has("focused") && n.id === current) has_current = true;
    out.push({
      depth,
      role: { rowgroup: "group", gridcell: "cell" }[role] ?? role,
      // Firefox names a list's items by what is in them.
      name: role === "label" ? text(n) : role === "listitem" && !has["explicit-name"] ? "" : (n.name ?? ""),
      value: ["textbox", "searchbox", "combobox", "spinbutton"].includes(role) ? value || text(n) : range && Number(value) !== range[0] ? value : "",
      description: n.description === has.placeholder ? "" : (n.description ?? ""),
      range,
      toggled: unknown ? null : is.has("mixed") ? "mixed" : checks ? (is.has("checked") ? "on" : "off") : has["toggle-button"] || said === "toggle button" ? (is.has("pressed") ? "on" : "off") : null,
      selected: is.has("selected"),
      expanded: is.has("expanded") ? true : is.has("collapsed") ? false : null,
      sorted: { ascending: "up", descending: "down" }[has.sort] ?? null,
      level: number("level"),
      // Firefox counts by itself where it is not told.
      position: placed.includes(n.id) ? number("posinset") : 0,
      count: placed.includes(n.id) ? number("setsize") : 0,
      disabled: is.has("unavailable"),
      read_only: is.has("readonly") && has.readonly === "true",
      required: is.has("required"),
      invalid: is.has("invalid"),
      modal: is.has("modal"),
      // Firefox gives the focus to what is current in the list that has it.
      focused: is.has("focused") && n.id !== current,
      active: is.has("focused") && n.id === current,
    });
    for (const c of kids(n)) visit(c, depth + 1);
  };
  for (const c of kids(top.parent)) visit(known(c), 0);
  if (has_current && at >= 0) out[at].focused = true;
  return out;
}
