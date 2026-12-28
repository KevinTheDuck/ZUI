// Runs an example in the place of its picture.
const says = {
  browser: "This browser cannot run the example. It needs WebGPU or WebGL 2.",
  download: "The example could not be loaded.",
  app: "The example has stopped.",
};
const frame = () => new Promise((resolve) => requestAnimationFrame(resolve));

async function run(figure, button, say) {
  const { start } = await import("./zui.js");
  const image = figure.querySelector("img");
  const canvas = document.createElement("canvas");
  canvas.autofocus = true;
  canvas.style.setProperty("--width", `${image.getAttribute("width")}px`);
  canvas.style.height = `${Math.max(image.getAttribute("height"), image.offsetHeight)}px`;
  // Under the picture until it has drawn.
  figure.prepend(canvas);
  try {
    const app = await start("examples.wasm", {
      canvas,
      args: [figure.dataset.example],
      progress: (come, all) => say(`Loading ${all ? `${Math.round((come / all) * 100)}%` : `${(come / 1e6).toFixed(1)} MB`}`),
    });
    for (let i = 0; i < 2; i++) await frame();
    figure.classList.add("runs");
    say("");
    button.textContent = "Stop";
    button.disabled = false;
    button.onclick = () => app.close();
    await app.ended;
  } finally {
    canvas.remove();
    figure.classList.remove("runs");
  }
}

for (const figure of document.querySelectorAll("figure[data-example]")) {
  const button = figure.querySelector("button");
  const status = figure.querySelector("[role=status]");
  const say = (text) => (status.textContent = text);
  const ready = () => {
    button.textContent = "Run";
    button.disabled = false;
    button.onclick = () => {
      button.disabled = true;
      run(figure, button, say).then(() => say(""), (e) => {
        say(says[e.reason] ?? says.download);
        console.error(e);
      }).finally(ready);
    };
  };
  ready();
}
