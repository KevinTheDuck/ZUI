// Runs Chromium without a window.
import { spawn, spawnSync } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const browser =
  process.env.BROWSER ??
  ["chromium", "google-chrome", "chromium-browser", "chrome"].find((name) => spawnSync(name, ["--version"]).status === 0);
if (!browser) {
  console.error("no Chromium found: set $BROWSER to one");
  process.exit(1);
}

// Opens `url`, with the GPU or without. `gone` is called when the browser ends by itself. With
// `driven`, its file descriptors 3 and 4 take and tell what the DevTools protocol has.
export async function open(url, { software, driven = false, gone }) {
  const profile = await mkdtemp(join(tmpdir(), "zui-browser-"));
  const drawing = software ? ["--use-angle=swiftshader", "--enable-unsafe-swiftshader"] : ["--use-angle=gl-egl", "--ignore-gpu-blocklist"];
  const flags = ["--headless=new", `--user-data-dir=${profile}`, "--no-first-run", "--disable-extensions", "--window-size=1280,960"];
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
