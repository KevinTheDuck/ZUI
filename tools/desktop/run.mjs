// Runs the desktop tests, on Linux on a display of their own, without a screen or a GPU:
//
//   node run.mjs [--display wayland|x11] [--out <folder>] <desktop>
//
// A run that fails is repeated once in a new process on a new display. If that one passes, the tests
// pass with a warning. The reports and the screenshots of failed steps go to `--out`,
// `zig-out/desktop` by default.
// Wayland needs sway, wtype and grim; X11 needs Xvfb, openbox and ImageMagick.
import { spawn } from "node:child_process";
import { appendFile, mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs } from "node:util";

const { values: opts, positionals: [program] } = parseArgs({
  allowPositionals: true,
  options: { display: { type: "string", default: "wayland" }, out: { type: "string" } },
});
const here = dirname(fileURLToPath(import.meta.url));
const linux = process.platform === "linux";
const reports = opts.out ?? join("zig-out/desktop", linux ? opts.display : "");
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

const failures = ({ report }) => report.split("\n").filter((l) => l.startsWith("FAIL")).map((l) => l.slice(6)).join("; ") || "the process ended early";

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
