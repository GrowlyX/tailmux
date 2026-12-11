<script lang="ts">
  import { manager, pages, pageIcons, pageTitle, type Page } from "../lib/manager.svelte";
  import { store } from "../lib/store.svelte";
  import DotsIcon from "./DotsIcon.svelte";
  import Wordmark from "./Wordmark.svelte";
  import Icon from "./Icon.svelte";

  let dialog: HTMLDialogElement;
  let input: HTMLInputElement;
  let query = $state("");
  let selected = $state(0);
  let refreshing = $state(false);

  type Result = { icon: string; label: string; detail: string; page: Page; alias?: string };
  let results = $derived.by(() => {
    const q = query.trim().toLowerCase();
    const matches: Result[] = pages.filter(p => pageTitle(p).toLowerCase().includes(q))
      .map(page => ({ icon: pageIcons[page], label: pageTitle(page), detail: "Page", page }));
    if (q) {
      for (const p of manager.peers) {
        if ([p.alias, p.fqdn, ...(p.ips ?? [])].some(value => value.toLowerCase().includes(q))) {
          matches.push({ icon: "computer", label: p.alias, alias: p.alias, detail: p.ips?.[0] || p.tailnet, page: "devices" });
        }
        if (matches.length === 8) break;
      }
    }
    return matches;
  });

  function open() {
    query = "";
    selected = 0;
    dialog.showModal();
    input.focus();
  }
  function choose(result: Result) {
    if (result.page === "devices") manager.query = result.alias ?? "";
    manager.page = result.page;
    dialog.close();
  }
  function keydown(event: KeyboardEvent) {
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "k") {
      event.preventDefault();
      if (!document.querySelector("dialog[open]") && store.status) open();
    }
    if (!dialog.open || !results.length) return;
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      selected = (selected + (event.key === "ArrowDown" ? 1 : -1) + results.length) % results.length;
    } else if (event.key === "Enter" && event.target === input) {
      event.preventDefault();
      choose(results[selected] ?? results[0]);
    }
  }
  async function refresh() {
    refreshing = true;
    await Promise.all([store.refresh(), manager.load(false), manager.page === "exit-node" && store.loadExitNodes()]);
    refreshing = false;
  }
</script>

<svelte:window onkeydown={keydown} />
<header>
  <div class="brand"><DotsIcon lit={store.runningCount} reachable={!!store.status} size={21} /><Wordmark size={20} /></div>
  <button class="jump" onclick={open} disabled={!store.status}>
    <Icon name="search" /> Jump to a page or device… <kbd>Ctrl K</kbd>
  </button>
  <div class="service secondary">
    <span class="indicator" style:color={store.status ? "var(--green)" : "var(--orange)"}></span>
    {store.status ? "Service running" : store.loaded ? "Service offline" : "Connecting…"}
    <button class="btn plain" title="Refresh" aria-label="Refresh" disabled={refreshing} onclick={refresh}><Icon name="refresh" size={16} /></button>
  </div>
</header>
<dialog bind:this={dialog} onclose={() => query = ""} aria-label="Jump to a page or device">
  <div class="entry">
    <Icon name="search" size={17} />
    <input bind:this={input} bind:value={query} oninput={() => selected = 0} placeholder="Find a page, device or IP address" aria-label="Search" autocomplete="off" />
    <button class="btn plain" onclick={() => dialog.close()}>Esc</button>
  </div>
  <div class="results">
    {#each results as result, i}
      <button class:active={selected === i} onclick={() => choose(result)}>
        <Icon name={result.icon} /><span class="truncate">{result.label}</span><small>{result.detail}</small>
      </button>
    {:else}
      <div class="empty-state">No matching pages or devices</div>
    {/each}
  </div>
</dialog>

<style>
  header { height: 48px; display: grid; grid-template-columns: 1fr min(38%, 410px) 1fr; align-items: center; padding: 0 8px 0 20px; }
  .brand, .jump, .service, .entry, .results button { display: flex; align-items: center; gap: 8px; }
  .brand { color: var(--fg); }
  .jump { border: 0; border-radius: 20px; padding: 6px 12px; color: var(--fg-2); background: var(--pane); font-size: 12px; }
  kbd { margin-left: auto; font: 11px var(--font); padding: 2px 5px; background: var(--wash); border-radius: 5px; }
  .service { justify-self: end; font-size: 12px; }
  dialog { width: 470px; }
  .entry { padding: 10px 12px 10px 17px; border-bottom: 1px solid var(--field-border); }
  input { flex: 1; background: none; border: none; font-size: 15px; outline: none !important; }
  .results { padding: 6px; }
  .results button { background: none; width: 100%; padding: 10px 12px; border: 0; border-radius: 9px; }
  .results button.active, .results button:hover, .jump:hover { background: var(--wash); }
  small { margin-left: auto; color: var(--fg-2); }
</style>
