// Render the repository banners and social card with the same assets as
// the website. Run after pnpm screenshot with scripts/demo-daemon.py.
import { chromium } from "playwright";
import { dirname, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const url = (path) => pathToFileURL(resolve(root, path)).href;
const browser = await chromium.launch();
try {
  for (const mode of ["light", "dark"]) {
    const page = await browser.newPage({ viewport: { width: 1200, height: 630 }, colorScheme: mode });
    // Load local resources in a file origin, without an HTTP server.
    await page.goto(url("desktop/index.html"));
    await page.setContent(`<!doctype html><meta charset="utf-8">
      <link rel="stylesheet" href="${url("site/style.css")}">
      <style>
        body { display: grid; grid-template-columns: 515px 1fr; gap: 10px; padding: 10px; }
        section { border-radius: 24px; height: 610px; display: flex; flex-direction: column; justify-content: center; }
        .intro { padding: 40px; background: var(--pane); }
        .brand { font-size: 52px; gap: 14px; margin-bottom: 50px; }
        h1 { font-size: 58px; line-height: 1.04; letter-spacing: -.047em; }
        h1 span { color: var(--blue); }
        p { margin-top: 26px; font-size: 22px; line-height: 1.4; letter-spacing: -.035em; }
        .art { background: var(--sky); overflow: hidden; padding: 28px; }
        .window { width: 100%; }
      </style>
      <section class="intro">
        <div class="brand"><img src="${url("site/assets/mark.svg")}" width="49" alt=""><span>tail<b>mux</b></span></div>
        <h1>All your tailnets,<br><span>all at once.</span></h1>
        <p>Connect to multiple Tailscale networks<br>on macOS, Windows, and Linux.</p>
      </section>
      <section class="art"><img class="window" src="${url("desktop/screenshots/overview-" + mode + ".png")}" alt=""></section>`);
    await page.evaluate(async () => {
      await document.fonts.ready;
      await Promise.all([...document.images].map(image => image.decode()));
    });
    await page.screenshot({ path: resolve(root, "docs/banner-" + mode + ".png") });
    await page.close();
  }
} finally {
  await browser.close();
}
