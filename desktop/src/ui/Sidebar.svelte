<script lang="ts">
  import { store } from "../lib/store.svelte";
  import { manager, pages, pageIcons, pageTitle, type Page } from "../lib/manager.svelte";
  import Icon from "./Icon.svelte";

  const groups = [
    { name: "Network", pages: pages.slice(0, 4) },
    { name: "System", pages: pages.slice(4) },
  ];
  function count(p: Page) {
    if (!store.status) return "";
    if (p === "tailnets") return store.tailnets.length;
    if (p === "devices") return manager.peers.length;
    return "";
  }
</script>

<nav class="card" aria-label="Main navigation">
  {#each groups as group}
    <section>
      <h2>{group.name}</h2>
      {#each group.pages as p}
        <button aria-current={manager.page === p ? "page" : undefined} onclick={() => manager.page = p}>
          <Icon name={pageIcons[p]} size={15} />
          {pageTitle(p)}
          <span class="num">{count(p)}</span>
          {#if p === "exit-node" && store.exit}
            <span class="indicator" style:color={store.exit.active ? "var(--green)" : "var(--orange)"}></span>
          {/if}
        </button>
      {/each}
    </section>
  {/each}
  <div class="device">
    <Icon name="computer" size={17} />
    <div class="truncate">
      <div class="truncate">{manager.config?.config.hostname || store.info?.hostname || "This device"}</div>
      <div class="version secondary">tailmux {store.status?.version ?? ""}</div>
    </div>
  </div>
</nav>

<style>
  nav { width: clamp(172px, 20vw, 225px); flex: none; padding: 17px 10px 12px; display: flex; flex-direction: column; gap: 22px; overflow-y: auto; }
  h2 { font-size: 13px; margin: 0 10px 7px; font-weight: 650; }
  button, .device { display: flex; align-items: center; gap: 10px; width: 100%; padding: 9px 11px; }
  button { background: none; border: none; border-radius: 18px; color: var(--fg-2); text-align: left; }
  button:hover { background: var(--wash); }
  button[aria-current] { color: var(--fg); background: var(--surface); font-weight: 600; }
  .num { margin-left: auto; font-size: 11px; }
  .device { margin-top: auto; font-size: 12px; font-weight: 550; }
  .version { font-size: 11px; font-weight: 400; margin-top: 3px; }
</style>
