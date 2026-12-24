// Looks through `search.json`, fetched when the box is first used.
const box = document.querySelector(".search input");
const list = document.querySelector(".search ul");
let pages;

async function find() {
  pages ??= fetch("search.json").then((r) => r.json());
  const all = await pages;
  const words = box.value.toLowerCase().split(/\s+/).filter(Boolean);
  if (!words.length) return hide();
  const has = (s) => words.every((w) => s.toLowerCase().includes(w));
  const found = [];
  for (const p of all) {
    if (has(p.t)) found.push([0, p.u + ".html", p.t, p.g]);
    for (const [id, text] of p.h) {
      if (!has(text)) continue;
      const last = text.toLowerCase().split(".").pop();
      found.push([last === words[0] ? 1 : last.startsWith(words[0]) ? 2 : 3, p.u + ".html#" + id, text, p.t]);
    }
    if (p.x && has(p.x)) found.push([4, p.u + ".html", p.t, "In the text"]);
  }
  found.sort((a, b) => a[0] - b[0]);
  const seen = new Set();
  list.replaceChildren(
    ...found.filter((f) => !seen.has(f[1]) && seen.add(f[1])).slice(0, 12).map(([, href, text, where]) => {
      const a = Object.assign(document.createElement("a"), { href, textContent: text });
      a.append(Object.assign(document.createElement("span"), { textContent: where }));
      const li = document.createElement("li");
      li.append(a);
      return li;
    }),
  );
  if (!found.length) list.replaceChildren(Object.assign(document.createElement("li"), { textContent: "Nothing found" }));
  list.hidden = false;
}

function hide() {
  list.hidden = true;
}

box.addEventListener("input", find);
box.addEventListener("focus", () => box.value && find());
document.querySelector(".search").addEventListener("keydown", (e) => {
  const links = [...list.querySelectorAll("a")];
  const at = links.indexOf(document.activeElement);
  if (e.key === "ArrowDown") links[Math.min(at + 1, links.length - 1)]?.focus();
  else if (e.key === "ArrowUp") (at > 0 ? links[at - 1] : box).focus();
  else if (e.key === "Enter" && at < 0) links[0]?.click();
  else if (e.key === "Escape") hide(), box.focus();
  else return;
  e.preventDefault();
});
document.addEventListener("click", (e) => e.target.closest(".search") || hide());
document.addEventListener("keydown", (e) => {
  if (e.key === "/" && !e.target.closest("input, textarea")) e.preventDefault(), box.focus();
});
