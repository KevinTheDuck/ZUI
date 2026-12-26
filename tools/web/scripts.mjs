// The scripts a page needs to run an app.
import { readdir } from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const src = fileURLToPath(new URL("../../src", import.meta.url));

export async function scripts() {
  const files = await readdir(src, { recursive: true });
  return files.filter((f) => /backend[\\/]web[\\/][^\\/]+\.js$/.test(f)).map((f) => join(src, f));
}
