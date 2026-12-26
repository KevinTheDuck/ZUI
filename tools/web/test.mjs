// Runs a feature's tests built as WebAssembly: node test.mjs <file.wasm>
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { WASI } from "node:wasi";

const file = process.argv[2];
// All the tests see of the disk.
const dir = await mkdtemp(join(tmpdir(), "zui-web-test-"));
try {
  const wasi = new WASI({ version: "preview1", args: [file], preopens: { ".": dir }, returnOnExit: true });
  const { instance } = await WebAssembly.instantiate(await readFile(file), wasi.getImportObject());
  process.exitCode = wasi.start(instance);
} finally {
  await rm(dir, { recursive: true, force: true });
}
