// Light or dark: as the system is, until the button in the bar chooses.
const root = document.documentElement;
const dark = matchMedia("(prefers-color-scheme: dark)");

function chosen() {
  try { return localStorage.getItem("zui-theme"); } catch { return null; }
}

function show(theme = chosen() ?? (dark.matches ? "dark" : "light")) {
  root.dataset.theme = theme;
  for (const s of document.querySelectorAll("picture source")) s.media = theme === "dark" ? "all" : "not all";
  document.querySelector(".theme")?.setAttribute("aria-label", theme === "dark" ? "Switch to light theme" : "Switch to dark theme");
}

show();
dark.addEventListener("change", () => show());
addEventListener("storage", () => show());
addEventListener("pageshow", () => show());
document.addEventListener("DOMContentLoaded", () => {
  show();
  document.querySelector(".theme").addEventListener("click", () => {
    const theme = root.dataset.theme === "dark" ? "light" : "dark";
    try { localStorage.setItem("zui-theme", theme); } catch {}
    show(theme);
  });
});
