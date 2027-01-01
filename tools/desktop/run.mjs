// Runs the desktop tests, on Linux on a display of their own, without a screen or a GPU:
//
//   node run.mjs [--display wayland|x11] [--out <folder>] <desktop>
//
// A run that fails is repeated once in a new process on a new display. If that one passes, the tests
// pass with a warning. The reports and the screenshots of failed steps go to `--out`,
// `zig-out/desktop` by default.
// Wayland needs sway, wtype and grim; X11 needs Xvfb, openbox and ImageMagick.
import { execFile, spawn } from "node:child_process";
import { appendFile, copyFile, mkdir, mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs, promisify } from "node:util";

const { values: opts, positionals: [program] } = parseArgs({
  allowPositionals: true,
  options: { display: { type: "string", default: "wayland" }, out: { type: "string" } },
});
const here = dirname(fileURLToPath(import.meta.url));
const linux = process.platform === "linux";
const reports = resolve(opts.out ?? join("zig-out/desktop", linux ? opts.display : ""));
const title = linux ? `Desktop tests, ${opts.display}` : "Desktop tests";
const unusable = 2;
const attempts = 2;

// Starts programs that end with the display.
function starter(env) {
  const started = [];
  return {
    start(command, args, extra = {}) {
      const child = spawn(command, args, { env: { ...env, ...extra }, stdio: ["ignore", "ignore", "pipe", "pipe"] });
      const run = { child, errors: "", told: "" };
      child.stderr.on("data", (d) => (run.errors += d));
      child.stdio[3].on("data", (d) => (run.told += d));
      child.on("error", (e) => (run.errors += e.message));
      started.push(child);
      return run;
    },
    async stop() {
      for (const child of started.reverse()) {
        if (child.exitCode !== null || child.signalCode !== null || !child.pid) continue;
        const ended = new Promise((resolve) => child.once("exit", resolve));
        child.kill();
        if ((await Promise.race([ended, sleep(3000, "late")])) === "late") child.kill("SIGKILL");
      }
    },
  };
}

async function until(what, run, look) {
  for (let i = 0; i < 100; i++) {
    const found = await look();
    if (found) return found;
    if (run.child.exitCode !== null) break;
    await sleep(100);
  }
  throw new Error(`${what} did not start: ${run.errors.trim()}`);
}

const displays = {
  async wayland(env, folder) {
    env.XDG_RUNTIME_DIR = folder;
    env.SDL_VIDEODRIVER = "wayland";
    const display = starter(env);
    try {
      const run = display.start("sway", ["-c", join(here, "sway.conf")], { WLR_BACKENDS: "headless", WLR_LIBINPUT_NO_DEVICES: "1", WLR_RENDERER: "pixman" });
      env.WAYLAND_DISPLAY = await until("sway", run, async () => (await readdir(folder)).find((n) => /^wayland-\d+$/.test(n)));
      // Windows have the focus only while there is a keyboard.
      display.start("wtype", ["-s", "2000000000"]);
      return display;
    } catch (e) {
      await display.stop();
      throw e;
    }
  },
  async x11(env) {
    const display = starter(env);
    try {
      const run = display.start("Xvfb", ["-displayfd", "3", "-screen", "0", "1280x800x24", "-nolisten", "tcp"]);
      env.DISPLAY = `:${await until("Xvfb", run, () => run.told.trim())}`;
      env.SDL_VIDEODRIVER = "x11";
      display.start("openbox", []);
      return display;
    } catch (e) {
      await display.stop();
      throw e;
    }
  },
};

const exec = promisify(execFile);

// Takes the screenshots the app asks for, until `done`.
async function capture(folder, done) {
  let ended = false;
  done.catch(() => {}).then(() => (ended = true));
  while (!ended) {
    for (const name of (await readdir(folder)).filter((n) => n.endsWith(".wanted"))) {
      const wanted = join(folder, name);
      await exec("screencapture", ["-x", wanted.slice(0, -".wanted".length)]).catch((e) => console.log(e.message.trim()));
      await rm(wanted);
    }
    await sleep(50);
  }
}

// macOS brings a program to the front only when it is opened as an app, which hides its exit code.
async function opened(out, folder) {
  const app = join(folder, "ZUI desktop tests.app");
  await mkdir(join(app, "Contents/MacOS"), { recursive: true });
  await copyFile(program, join(app, "Contents/MacOS/desktop"));
  const keys = { CFBundleExecutable: "desktop", CFBundleIdentifier: "zui.desktop-tests", CFBundleName: "ZUI desktop tests", CFBundlePackageType: "APPL" };
  await writeFile(join(app, "Contents/Info.plist"), `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>${Object.entries(keys).map(([k, v]) => `<key>${k}</key><string>${v}</string>`).join("")}<key>NSHighResolutionCapable</key><true/></dict></plist>
`);
  const said = join(out, "report.txt");
  const done = exec("open", ["-n", "-W", "--stderr", said, app, "--args", out]);
  await Promise.all([done, capture(out, done)]);
  const report = await readFile(said, "utf8");
  console.log(report.trim());
  const code = /^\d+ passed, 0 failed/m.test(report) ? 0 : /^ok /m.test(report) ? 1 : unusable;
  return { code, report };
}

async function attempt(out) {
  await mkdir(out, { recursive: true });
  const env = { ...process.env };
  const folder = await mkdtemp(join(tmpdir(), "zui-desktop-"));
  let display;
  try {
    if (linux) {
      for (const name of ["WAYLAND_DISPLAY", "DISPLAY", "SWAYSOCK"]) delete env[name];
      // These displays take pictures only from Mesa's software driver.
      env.VK_LOADER_DRIVERS_SELECT = "*lvp_icd*";
      display = await displays[opts.display](env, folder);
    }
    if (process.platform === "darwin") return await opened(out, folder);
    const child = spawn(program, [out], { env, stdio: ["ignore", "ignore", "pipe"] });
    let report = "";
    child.stderr.on("data", (d) => {
      report += d;
      process.stdout.write(d);
    });
    const code = await new Promise((resolve, reject) => {
      child.on("error", reject);
      child.on("close", (code, signal) => resolve(code ?? signal));
    });
    if (typeof code !== "number") report += `FAIL  ended by ${code}\n`;
    await writeFile(join(out, "report.txt"), report);
    return { code, report };
  } catch (e) {
    console.log(e.message);
    return { code: unusable, report: `FAIL  ${e.message}\n` };
  } finally {
    await display?.stop();
    await rm(folder, { recursive: true, force: true, maxRetries: 5 });
  }
}

// Each with the line after it, which has the state of the window.
const failures = ({ report }) => [...report.matchAll(/^FAIL  (.*)(?:\r?\n {6}(.*))?/gm)].map(([, what, state]) => (state ? `${what} (${state})` : what)).join("; ") || "the process ended early";

async function tell(kind, text) {
  if (!process.env.GITHUB_ACTIONS) return console.log(`${kind}: ${text}`);
  console.log(`::${kind} title=${title}::${text.replaceAll("%", "%25").replaceAll("\n", "%0A")}`);
}

const runs = [];
while (runs.length < attempts && runs.at(-1)?.code !== 0) {
  if (runs.length) console.log("\nRepeating the tests in a new process\n");
  runs.push(await attempt(join(reports, `attempt-${runs.length + 1}`)));
}
const last = runs.at(-1);
if (last.code === unusable) await tell("error", `This machine does not provide a usable window: ${failures(last)}`);
else if (last.code !== 0) await tell("error", `Failed ${attempts} times: ${failures(last)}`);
else if (runs.length > 1) await tell("warning", `Passed when repeated. First failure: ${failures(runs[0])}`);
if (process.env.GITHUB_STEP_SUMMARY) await appendFile(process.env.GITHUB_STEP_SUMMARY, `### ${title}\n\n\`\`\`\n${runs.map((r) => r.report.trim()).join("\n\n")}\n\`\`\`\n`);
process.exit(last.code === 0 ? 0 : 1);
