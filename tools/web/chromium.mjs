// Runs Chromium without a window.
import { spawn, spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

const browser =
  process.env.BROWSER ??
  ["chromium", "google-chrome", "chromium-browser", "chrome"].find((name) => spawnSync(name, ["--version"]).status === 0);

// Opens a page to be driven by the DevTools protocol, which `send` asks and `heard` is told by: in the
// browser that listens at `at`, else in one of its own.
export async function drive({ software, webgpu, at, gone }, heard) {
  const browser = at ? await join_in(at, gone) : await start({ software, webgpu, gone });
  const asked = new Map();
  let id = 0;
  let session;
  browser.hear((message) => {
    const { id, method, params: p, result, error } = JSON.parse(message);
    if (method === "Runtime.exceptionThrown") heard.problem(p.exceptionDetails.exception?.description ?? p.exceptionDetails.text);
    if (method === "Runtime.consoleAPICalled" && p.type === "error") heard.problem(p.args.map((a) => a.value ?? a.description).join(" "));
    if (method === "Runtime.consoleAPICalled" && p.type === "log") heard.line(p.args.map((a) => a.value).join(" "));
    if (method === "Page.fileChooserOpened") heard.chooser(p);
    if (method === "Browser.downloadWillBegin") heard.download = p.suggestedFilename;
    if (!id) return;
    const { resolve, reject } = asked.get(id);
    asked.delete(id);
    error ? reject(new Error(error.message)) : resolve(result);
  });
  function ask(method, params = {}) {
    browser.tell(JSON.stringify({ id: ++id, method, params, sessionId: session }));
    return new Promise((resolve, reject) => asked.set(id, { resolve, reject }));
  }
  const send = at ? elsewhere(ask, heard) : ask;
  const { targetInfos } = await ask("Target.getTargets");
  ({ sessionId: session } = await ask("Target.attachToTarget", { targetId: targetInfos.find((t) => t.type === "page").targetId, flatten: true }));
  for (const part of ["Runtime", "Page", "Accessibility"]) await send(`${part}.enable`);
  return { send, close: browser.close };
}

// The files are on this machine, and the browser may be on another: the page gets their contents.
function elsewhere(ask, heard) {
  const read = (paths) => Promise.all(paths.map(async (p) => [basename(p), await readFile(p, "utf8")]));
  const filled = "const held = new DataTransfer(); for (const [name, text] of files) held.items.add(new File([text], name));";
  const does = {
    async "DOM.setFileInputFiles"({ files, backendNodeId }) {
      const { object } = await ask("DOM.resolveNode", { backendNodeId });
      return ask("Runtime.callFunctionOn", { objectId: object.objectId, arguments: [{ value: await read(files) }],
        functionDeclaration: `function (files) { ${filled} this.files = held.files; this.dispatchEvent(new Event("change", { bubbles: true })); }` });
    },
    async "Input.dispatchDragEvent"(how) {
      if (!how.data.files) return ask("Input.dispatchDragEvent", how);
      const given = JSON.stringify([how.type.toLowerCase(), how.x, how.y, await read(how.data.files)]);
      return ask("Runtime.evaluate", { expression: `(([type, x, y, files]) => { ${filled}
        document.elementFromPoint(x, y).dispatchEvent(new DragEvent(type, { dataTransfer: held, clientX: x, clientY: y, bubbles: true, cancelable: true })); })(${given})` });
    },
    async "Browser.setDownloadBehavior"({ downloadPath }) {
      heard.download = null;
      await ask("Runtime.evaluate", { expression: "{ const make = URL.createObjectURL; URL.createObjectURL = (blob) => make.call(URL, (globalThis.made = blob)); }" });
      await ask("Browser.setDownloadBehavior", { behavior: "deny", eventsEnabled: true });
      (async () => {
        while (!heard.download) await sleep(5);
        const { result } = await ask("Runtime.evaluate", { expression: "made.text()", awaitPromise: true, returnByValue: true });
        await writeFile(join(downloadPath, basename(heard.download)), result.value);
      })();
    },
  };
  return (method, params) => (does[method] ?? ((p) => ask(method, p)))(params);
}

async function start(how) {
  const browser = await open("about:blank", { ...how, driven: true });
  // Each message is ended by a zero.
  const [to, from] = browser.pipes;
  return {
    tell: (message) => to.write(message + "\0"),
    hear(told) {
      let rest = "";
      from.setEncoding("utf8").on("data", (data) => {
        const parts = (rest + data).split("\0");
        rest = parts.pop();
        parts.forEach(told);
      });
    },
    close: browser.close,
  };
}

// `at` is such as http://127.0.0.1:9223, from `--remote-debugging-port`.
async function join_in(at, gone) {
  const { webSocketDebuggerUrl } = await (await fetch(`${at}/json/version`)).json();
  const socket = new WebSocket(webSocketDebuggerUrl);
  await new Promise((resolve, reject) => ((socket.onopen = resolve), (socket.onerror = () => reject(new Error(`no browser at ${at}`)))));
  socket.onclose = gone;
  return {
    tell: (message) => socket.send(message),
    hear: (told) => (socket.onmessage = ({ data }) => told(data)),
    async close() {
      socket.onclose = null;
      socket.close();
    },
  };
}

// Opens `url`, with the GPU or without, and with WebGPU where that is still behind a flag. `gone` is called when the browser ends by itself. With
// `driven`, its file descriptors 3 and 4 take and tell what the DevTools protocol has.
export async function open(url, { software, webgpu = false, driven = false, gone }) {
  if (!browser) {
    console.error("no Chromium found: set $BROWSER to one");
    process.exit(1);
  }
  const profile = await mkdtemp(join(tmpdir(), "zui-browser-"));
  const drawing = software
    ? ["--use-angle=swiftshader", "--enable-unsafe-swiftshader", ...(webgpu ? ["--use-webgpu-adapter=swiftshader", "--use-vulkan=swiftshader", "--enable-features=Vulkan"] : [])]
    : ["--ignore-gpu-blocklist", "--use-angle=gl-egl", ...(webgpu ? ["--enable-features=Vulkan"] : [])];
  const flags = ["--headless=new", `--user-data-dir=${profile}`, "--no-first-run", "--disable-extensions", "--window-size=1280,960"];
  if (webgpu) flags.push("--enable-unsafe-webgpu");
  if (driven) flags.push("--remote-debugging-pipe", "--force-color-profile=srgb");
  const stdio = ["ignore", "ignore", "ignore", ...(driven ? ["pipe", "pipe"] : [])];
  const child = spawn(browser, [...flags, ...drawing, url], { stdio });
  child.on("exit", gone);
  return {
    pipes: child.stdio.slice(3),
    async close() {
      child.off("exit", gone);
      if (child.exitCode === null) {
        const ended = new Promise((resolve) => child.on("exit", resolve));
        child.kill();
        await ended;
      }
      await rm(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    },
  };
}
