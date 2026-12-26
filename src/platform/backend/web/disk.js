// The files an app has in a page, which it reaches as on any system, by `std.Io` or C's: the calls of
// WASI for them. They are in memory, but those in `/data` the browser keeps between visits.

const ok = 0, bad_file = 8, exists = 20, is_folder = 31, not_found = 44, no_space = 51, not_folder = 54, not_empty = 55;
const folder_type = 3, file_type = 4;
const create = 1, directory = 2, exclusive = 4, truncate = 8;
const append = 1;
const root = 3;

const kept = "/data/";
const key_of = (path) => `zui:${path}`;

// Text of a character for each byte, as browsers keep only text.
function to_text(bytes) {
  let text = "";
  for (let i = 0; i < bytes.length; i += 8192) text += String.fromCharCode(...bytes.subarray(i, i + 8192));
  return text;
}
const to_bytes = (text) => Uint8Array.from(text, (c) => c.charCodeAt(0));

// `closed` is told of a file that was written, once it is whole.
export function disk(memory, { closed = () => {} } = {}) {
  const files = new Map();
  const folders = new Set(["/", "/data", "/tmp"]);
  const open = new Map([[root, { path: "/", folder: true }]]);
  let next = root + 1;

  const view = () => new DataView(memory().buffer);
  const bytes = (ptr, len) => new Uint8Array(memory().buffer, ptr, len);
  const now = () => BigInt(Date.now()) * 1000000n;

  let storage = null;
  try {
    storage = window.localStorage;
  } catch {
    // Not given to this page: what is kept lasts as long as it.
  }
  const lasts = (path) => storage !== null && path.startsWith(kept);

  function find(path) {
    if (!lasts(path)) return files.get(path);
    // One that is open is as whoever has it open sees it.
    for (const f of open.values()) if (f.file && f.path === path) return f.file;
    const text = storage.getItem(key_of(path));
    if (text === null) return undefined;
    const data = to_bytes(text);
    return { data, size: data.length, at: now() };
  }
  // False when the browser keeps no more.
  function keep(path, file) {
    file.at = now();
    if (!lasts(path)) return files.set(path, file), true;
    try {
      storage.setItem(key_of(path), to_text(file.data.subarray(0, file.size)));
      return true;
    } catch {
      return false;
    }
  }
  const drop = (path) => (lasts(path) ? storage.removeItem(key_of(path)) : files.delete(path));
  function* paths() {
    yield* files.keys();
    for (let i = 0; storage && i < storage.length; i++) if (storage.key(i).startsWith(key_of(kept))) yield storage.key(i).slice(4);
  }
  const inside = (folder) => (folder === "/" ? "/" : folder + "/");
  // The names in a folder; null when there is none.
  function list(folder) {
    const names = new Map();
    const start = inside(folder);
    for (const [all, type] of [[paths(), file_type], [folders, folder_type]]) {
      for (const p of all) {
        if (!p.startsWith(start) || p === folder) continue;
        const [name, ...more] = p.slice(start.length).split("/");
        names.set(name, more.length > 0 ? folder_type : type);
      }
    }
    return names.size > 0 || folders.has(folder) ? names : null;
  }

  function resolve(fd, ptr, len) {
    const base = open.get(fd);
    if (!base?.folder) return null;
    const path = new TextDecoder().decode(bytes(ptr, len));
    const parts = [];
    for (const part of (path.startsWith("/") ? path : `${base.path}/${path}`).split("/")) {
      if (part === "..") parts.pop();
      else if (part !== "" && part !== ".") parts.push(part);
    }
    return "/" + parts.join("/");
  }
  function stat(to, type, size, at) {
    bytes(to, 64).fill(0);
    view().setUint8(to + 16, type);
    view().setBigUint64(to + 24, 1n, true);
    view().setBigUint64(to + 32, BigInt(size), true);
    for (const i of [40, 48, 56]) view().setBigUint64(to + i, at, true);
    return ok;
  }
  function* buffers(list, count) {
    for (let i = 0; i < count; i++) yield bytes(view().getUint32(list + i * 8, true), view().getUint32(list + i * 8 + 4, true));
  }
  function read(fd, list, count, from, got) {
    // Nothing is typed into a page's console.
    if (fd === 0) return view().setUint32(got, 0, true), ok;
    const f = open.get(fd);
    if (!f) return bad_file;
    if (f.folder) return is_folder;
    let at = from ?? f.at;
    let total = 0;
    for (const to of buffers(list, count)) {
      const part = f.file.data.subarray(Math.min(at, f.file.size), Math.min(at + to.length, f.file.size));
      to.set(part);
      at += part.length;
      total += part.length;
    }
    if (from === undefined) f.at = at;
    view().setUint32(got, total, true);
    return ok;
  }
  function room(file, size) {
    if (size <= file.data.length) return;
    const grown = new Uint8Array(Math.max(file.data.length * 2, size));
    grown.set(file.data.subarray(0, file.size));
    file.data = grown;
  }
  function write(fd, list, count, from, written) {
    const f = open.get(fd);
    if (!f?.file) return bad_file;
    const { file } = f;
    let at = from ?? (f.append ? file.size : f.at);
    let total = 0;
    for (const part of buffers(list, count)) {
      room(file, at + part.length);
      file.data.set(part, at);
      at += part.length;
      total += part.length;
      file.size = Math.max(file.size, at);
    }
    if (from === undefined) f.at = at;
    f.written = true;
    if (!keep(f.path, file)) return no_space;
    view().setUint32(written, total, true);
    return ok;
  }

  const calls = {
    fd_prestat_get(fd, to) {
      if (fd !== root) return bad_file;
      view().setUint32(to, 0, true);
      view().setUint32(to + 4, 1, true);
      return ok;
    },
    fd_prestat_dir_name(_, ptr) {
      bytes(ptr, 1)[0] = "/".charCodeAt(0);
      return ok;
    },
    fd_fdstat_get(fd, to) {
      const f = open.get(fd);
      if (!f && fd > 2) return bad_file;
      bytes(to, 24).fill(0);
      // A console is a device of characters.
      view().setUint8(to, f ? (f.folder ? folder_type : file_type) : 2);
      view().setUint16(to + 2, f?.append ? append : 0, true);
      view().setBigUint64(to + 8, ~0n, true);
      view().setBigUint64(to + 16, ~0n, true);
      return ok;
    },
    path_open(dir, _, ptr, len, how, __, ___, flags, to) {
      const path = resolve(dir, ptr, len);
      if (path === null) return bad_file;
      let file = find(path);
      const f = { path, at: 0, append: (flags & append) !== 0, written: false };
      if (file) {
        if (how & directory) return not_folder;
        if (how & create && how & exclusive) return exists;
      } else if (list(path)) {
        if (how & create) return is_folder;
        f.folder = true;
      } else {
        if (!(how & create)) return not_found;
        if (!list(path.slice(0, path.lastIndexOf("/")) || "/")) return not_found;
        file = { data: new Uint8Array(0), size: 0 };
        f.written = true;
      }
      if (how & truncate && file.size > 0) {
        file.size = 0;
        f.written = true;
      }
      f.file = file;
      if (f.written && !keep(path, file)) return no_space;
      open.set(next, f);
      view().setUint32(to, next++, true);
      return ok;
    },
    fd_close(fd) {
      const f = open.get(fd);
      if (!f) return fd > 2 ? bad_file : ok;
      if (fd !== root) open.delete(fd);
      if (f.written) closed(f.path, f.file.data.subarray(0, f.file.size));
      return ok;
    },
    fd_read: (fd, list, count, got) => read(fd, list, count, undefined, got),
    fd_pread: (fd, list, count, at, got) => read(fd, list, count, Number(at), got),
    fd_write: (fd, list, count, written) => write(fd, list, count, undefined, written),
    fd_pwrite: (fd, list, count, at, written) => write(fd, list, count, Number(at), written),
    fd_seek(fd, by, from, to) {
      const f = open.get(fd);
      if (!f?.file) return bad_file;
      f.at = Math.max(0, [0, f.at, f.file.size][from] + Number(by));
      view().setBigUint64(to, BigInt(f.at), true);
      return ok;
    },
    fd_tell: (fd, to) => calls.fd_seek(fd, 0n, 1, to),
    fd_sync: () => ok,
    fd_datasync: () => ok,
    fd_filestat_get(fd, to) {
      const f = open.get(fd);
      if (!f) return fd > 2 ? bad_file : stat(to, 2, 0, 0n);
      return f.folder ? stat(to, folder_type, 0, 0n) : stat(to, file_type, f.file.size, f.file.at ?? 0n);
    },
    fd_filestat_set_size(fd, size) {
      const f = open.get(fd);
      if (!f?.file) return bad_file;
      room(f.file, Number(size));
      f.file.data.fill(0, f.file.size);
      f.file.size = Number(size);
      f.written = true;
      return keep(f.path, f.file) ? ok : no_space;
    },
    fd_filestat_set_times: () => ok,
    path_filestat_set_times: () => ok,
    path_filestat_get(dir, _, ptr, len, to) {
      const path = resolve(dir, ptr, len);
      if (path === null) return bad_file;
      const file = find(path);
      if (file) return stat(to, file_type, file.size, file.at ?? 0n);
      return list(path) ? stat(to, folder_type, 0, 0n) : not_found;
    },
    path_create_directory(dir, ptr, len) {
      const path = resolve(dir, ptr, len);
      if (path === null) return bad_file;
      if (find(path) || list(path)) return exists;
      if (!list(path.slice(0, path.lastIndexOf("/")) || "/")) return not_found;
      folders.add(path);
      return ok;
    },
    path_remove_directory(dir, ptr, len) {
      const path = resolve(dir, ptr, len);
      const names = path && list(path);
      if (!names) return not_found;
      if (names.size > 0) return not_empty;
      folders.delete(path);
      return ok;
    },
    path_unlink_file(dir, ptr, len) {
      const path = resolve(dir, ptr, len);
      if (path === null || !find(path)) return path && list(path) ? is_folder : not_found;
      drop(path);
      return ok;
    },
    path_rename(dir, ptr, len, to_dir, to_ptr, to_len) {
      const [from, to] = [resolve(dir, ptr, len), resolve(to_dir, to_ptr, to_len)];
      const file = from && find(from);
      // Folders stay where they are.
      if (!file || to === null) return not_found;
      if (from === to) return ok;
      if (!keep(to, file)) return no_space;
      drop(from);
      for (const f of open.values()) if (f.path === from) f.path = to;
      closed(to, file.data.subarray(0, file.size));
      return ok;
    },
    fd_readdir(fd, ptr, len, cookie, used) {
      const f = open.get(fd);
      if (!f) return bad_file;
      if (!f.folder) return not_folder;
      const out = bytes(ptr, len);
      let at = 0;
      for (const [i, [name, type]] of [...list(f.path)].entries()) {
        if (i < cookie) continue;
        if (at >= len) break;
        const text = new TextEncoder().encode(name);
        const entry = new Uint8Array(24 + text.length);
        const v = new DataView(entry.buffer);
        v.setBigUint64(0, BigInt(i + 1), true);
        v.setBigUint64(8, BigInt(i + 1), true);
        v.setUint32(16, text.length, true);
        v.setUint8(20, type);
        entry.set(text, 24);
        out.set(entry.subarray(0, len - at), at);
        at += entry.length;
      }
      view().setUint32(used, Math.min(at, len), true);
      return ok;
    },
  };
  return {
    calls,
    put(path, data) {
      files.set(path, { data, size: data.length, at: now() });
    },
    // Its folder is there to write in.
    make_folder: (path) => folders.add(path),
  };
}
