// Files the user gives an app and takes from it. What they choose or drop is read into the app's
// files, where it has a path as on any system; what the app writes to where they chose to save is
// downloaded.

// `files` is the app's `disk`; `tell` calls a function of the app. Until `signal`.
export function files(canvas, { disk, tell, place, mods, signal }) {
  const saves = new Set();
  let count = 0;

  const clean = (name) => name.replaceAll(/[/\0]/g, "_") || "untitled";
  async function take(given) {
    const paths = [];
    for (const file of given) {
      const path = `/chosen/${++count}/${clean(file.name)}`;
      disk().put(path, new Uint8Array(await file.arrayBuffer()));
      paths.push(path);
    }
    return paths.join("\0");
  }

  const on = (type, f) => canvas.addEventListener(type, f, { signal });
  const move = 0, leave = 1;
  const over = (e) => {
    e.preventDefault();
    e.dataTransfer.dropEffect = tell("zui_drag", move, ...place(e), mods(e)) ? "copy" : "none";
  };
  on("dragenter", over);
  on("dragover", over);
  on("dragleave", () => tell("zui_drag", leave, 0, 0, 0));
  on("drop", async (e) => {
    e.preventDefault();
    const [at, held] = [place(e), mods(e)];
    const text = e.dataTransfer.getData("text/plain");
    try {
      tell("zui_drop", ...at, held, await take([...e.dataTransfer.files]), text);
    } catch (error) {
      console.error(`ZUI: what was dropped cannot be read (${error.message})`);
      tell("zui_drag", leave, 0, 0, 0);
    }
  });

  return {
    // Answers `id` with the paths, none when the user chose nothing.
    open(id, accept, many) {
      const input = document.createElement("input");
      Object.assign(input, { type: "file", accept, multiple: many });
      const answer = (paths, failed) => {
        input.remove();
        tell("zui_chosen", id, paths, failed);
      };
      input.addEventListener("cancel", () => answer("", false));
      input.addEventListener("change", () => {
        take(input.files).then((paths) => answer(paths, false), (e) => {
          console.error(`ZUI: the file cannot be read (${e.message})`);
          answer("", true);
        });
      });
      if (navigator.userActivation?.isActive === false) {
        console.warn("ZUI: files can only be chosen after a click or a key");
        return answer("", true);
      }
      // Safari forgets one that is not in the page, and what is chosen with it.
      input.style.display = "none";
      document.body.append(input);
      input.click();
    },
    // The path that is downloaded once written.
    save(name) {
      const folder = `/saved/${++count}`;
      disk().make_folder(folder);
      const path = `${folder}/${clean(name)}`;
      saves.add(path);
      return path;
    },
    closed(path, data) {
      if (!saves.has(path)) return;
      const link = document.createElement("a");
      link.href = URL.createObjectURL(new Blob([data]));
      link.download = path.slice(path.lastIndexOf("/") + 1);
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 60_000);
    },
  };
}
