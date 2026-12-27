// Runs Chromium without a window.
import { spawn, spawnSync } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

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
    if (!id) return;
    const { resolve, reject } = asked.get(id);
    asked.delete(id);
    error ? reject(new Error(error.message)) : resolve(result);
  });
  function send(method, params = {}) {
    browser.tell(JSON.stringify({ id: ++id, method, params, sessionId: session }));
    return new Promise((resolve, reject) => asked.set(id, { resolve, reject }));
  }
  const { targetInfos } = await send("Target.getTargets");
  ({ sessionId: session } = await send("Target.attachToTarget", { targetId: targetInfos.find((t) => t.type === "page").targetId, flatten: true }));
  for (const part of ["Runtime", "Page", "Accessibility"]) await send(`${part}.enable`);
  return { send, close: browser.close };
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
