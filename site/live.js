// Runs the examples, each once it is near the view. One that cannot run is a picture.
const says = {
  browser: "This is a picture: the example needs WebGPU or WebGL 2, which this browser does not offer.",
  download: "The example could not be loaded.",
  app: "The example has stopped.",
};
const near = "300px";
// An app tells of what does not fit in its window within this.
const told_ms = 200;
const frame = () => new Promise((resolve) => requestAnimationFrame(resolve));

// Keeps the canvas as tall as what the app shows, and `least`: fonts differ from one browser to the
// next, and a narrow page wraps more. What the app has more of than its window is an element at the
// end of the window's, which is there only then.
function fit(canvas, least) {
  const shown = canvas.nextElementSibling.firstElementChild;
  const end = () => shown.querySelector(":scope > [aria-hidden]:not([id])");
  const ends = new ResizeObserver(() => {
    if (end()) canvas.style.height = `${Math.max(least, Math.ceil(end().getBoundingClientRect().height))}px`;
  });
  const comes = () => end() && ends.observe(end());
  new MutationObserver(comes).observe(shown, { childList: true });
  comes();
  let width = canvas.offsetWidth;
  new ResizeObserver(() => {
    if (canvas.offsetWidth === width) return;
    width = canvas.offsetWidth;
    canvas.style.height = `${least}px`;
  }).observe(canvas);
}

// Done once it runs, with the app.
async function run(figure, asked) {
  const { start } = await import("./zui.js");
  const loading = figure.querySelector(".loading");
  const canvas = document.createElement("canvas");
  canvas.autofocus = asked;
  const least = loading.offsetHeight;
  canvas.style.height = `${least}px`;
  // Unseen until it has drawn.
  figure.prepend(canvas);
  const stop = () => {
    canvas.remove();
    figure.classList.remove("runs");
  };
  try {
    const app = await start("examples.wasm", { canvas, args: [figure.dataset.example] });
    app.ended.catch(() => {}).then(stop);
    fit(canvas, least);
    await new Promise((resolve) => setTimeout(resolve, told_ms));
    for (let i = 0; i < 2; i++) await frame();
    figure.classList.add("runs");
    return app;
  } catch (e) {
    stop();
    throw e;
  }
}

// One after the other: the later ones find the file in the browser's cache.
let last = Promise.resolve();
function live(figure) {
  const caption = figure.querySelector("figcaption");
  const button = figure.querySelector("button");
  const status = figure.querySelector("[role=status]");
  const offer = (text, what) => {
    figure.classList.add("pictured");
    caption.hidden = false;
    status.textContent = text;
    button.hidden = !what;
    button.textContent = what;
  };
  const failed = (e) => {
    console.error(e);
    offer(says[e.reason] ?? says.download, e.reason === "browser" ? "" : "Run again");
  };
  const go = (asked) => {
    figure.classList.remove("pictured");
    caption.hidden = true;
    last = last.then(() => run(figure, asked)).then((app) => {
      app.ended.then(() => offer(says.app, "Run again"), failed);
    }).catch(failed);
  };
  button.onclick = () => go(true);
  if (navigator.connection?.saveData) return offer("", "Run");
  const comes = new IntersectionObserver((entries) => {
    if (!entries.at(-1).isIntersecting) return;
    comes.disconnect();
    go(false);
  }, { rootMargin: near });
  comes.observe(figure);
}

for (const figure of document.querySelectorAll("figure[data-example]")) live(figure);
