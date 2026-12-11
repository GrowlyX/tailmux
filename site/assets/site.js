// Keep the documentation and install commands usable without JavaScript.
const menu = document.querySelector(".side details");
if (menu && matchMedia("(max-width: 760px)").matches) menu.open = false;

const preview = document.querySelector("#preview");
const views = document.querySelectorAll("[data-view]");
for (const button of views) {
  button.addEventListener("click", () => {
    const page = button.dataset.view;
    const img = preview.querySelector("img");
    const base = img.src.slice(0, img.src.lastIndexOf("/") + 1);
    preview.querySelector("source").srcset = base + page + "-dark.png";
    img.src = base + page + "-light.png";
    img.alt = button.querySelector("b").textContent + " in the tailmux app";
    for (const view of views) view.setAttribute("aria-pressed", String(button === view));
  });
}

if (navigator.clipboard) {
  for (const code of document.querySelectorAll("pre > code")) {
    const button = document.createElement("button");
    button.className = "copy";
    button.textContent = "Copy";
    button.setAttribute("aria-live", "polite");
    const block = document.createElement("div");
    block.className = "snippet";
    const pre = code.parentNode;
    pre.replaceWith(block);
    block.append(pre, button);
    let timer;
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(code.textContent.trimEnd());
        button.textContent = "Copied";
      } catch {
        button.textContent = "Select text";
        getSelection()?.selectAllChildren(code);
      }
      clearTimeout(timer);
      timer = setTimeout(() => button.textContent = "Copy", 2000);
    });
  }
}
