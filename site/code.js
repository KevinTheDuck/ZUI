// A button on each block of code that copies it.
const icon = (d) => `<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${d}"/></svg>`;
const copy = icon("M10 8h9a1 1 0 0 1 1 1v10a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1zM15 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h4");
const done = icon("M5 13l4 4L19 7");

for (const box of document.querySelectorAll(".code")) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "copy";
  const show = (what, label) => {
    button.innerHTML = what;
    button.ariaLabel = button.title = label;
  };
  show(copy, "Copy");
  let back;
  button.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(box.querySelector("code").textContent);
      show(done, "Copied");
    } catch {
      show(copy, "Could not copy");
    }
    clearTimeout(back);
    back = setTimeout(show, 1500, copy, "Copy");
  });
  box.append(button);
}
