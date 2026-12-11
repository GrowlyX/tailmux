<script lang="ts">
  import { manager } from "../lib/manager.svelte";
  import { color } from "../lib/format";
  import { store } from "../lib/store.svelte";
  import Icon from "../ui/Icon.svelte";
  import PageHeader from "../ui/PageHeader.svelte";
  let online = $derived(manager.peers.filter(p => p.online).length);
</script>

<PageHeader title="Devices" subtitle="{online} of {manager.peers.length} online · Click a name or IP to copy">
  <input class="field search" bind:value={manager.query} placeholder="Search names and IPs" aria-label="Search names and IPs" type="search" autocomplete="off" />
</PageHeader>
<div class="scroll card">
  <div class="list">
    <div class="row header"><span>Device</span><span>Tailnet</span><span>IP address</span><span>Status</span></div>
    {#each manager.filteredPeers as p (p.tailnet + "/" + p.name)}
      <div class="row">
        <button title="Copy {p.alias}" onclick={() => manager.copy(p.alias)}>
          <Icon name="computer" size={15} />
          <span class="truncate">{p.alias}
            {#if p.routes?.length}<small class="secondary truncate" title={p.routes.join(", ")}>{p.routes.join(", ")}</small>{/if}
          </span>
          <span class="copy"><Icon name="copy" size={12} /></span>
        </button>
        <span class="net truncate"><i class="indicator" style:color={color(store.colorIndex(p.tailnet))}></i>{p.tailnet}</span>
        <button class="mono" disabled={!p.ips?.[0]} title="Copy {p.ips?.[0] ?? ''}" onclick={() => manager.copy(p.ips![0])}>
          <span class="truncate">{p.ips?.[0] || "—"}</span>
          <span class="copy"><Icon name="copy" size={12} /></span>
        </button>
        <span class="status" class:online={p.online}><i class="indicator"></i>{p.online ? "Online" : "Offline"}</span>
      </div>
    {:else}
      <div class="empty-state">{manager.peers.length ? "No matching devices" : "No devices yet"}</div>
    {/each}
  </div>
</div>

<style>
  .search { width: 225px; }
  .scroll { overflow: auto; flex: 1; padding: 10px; }
  .list { background: var(--surface); border-radius: 10px; }
  .row { display: grid; grid-template-columns: minmax(0, 2fr) minmax(0, 1fr) minmax(146px, 1.3fr) 72px; align-items: center; gap: 12px; padding: 0 14px; min-height: 43px; }
  .row + .row { border-top: 1px solid var(--wash); }
  .row:hover { background: var(--wash); }
  .header, .header:hover { position: sticky; top: -10px; background: var(--surface); border-radius: 10px 10px 0 0; font-size: 11px; color: var(--fg-2); font-weight: 550; min-height: 36px; }
  button { display: flex; align-items: center; gap: 8px; padding: 7px 0; border: none; background: none; text-align: left; }
  button:hover { color: var(--accent); }
  .copy { display: flex; visibility: hidden; }
  button:hover .copy, button:focus-visible .copy { visibility: visible; }
  small { display: block; margin-top: 2px; }
  .mono, .net, .status { font-size: 12px; color: var(--fg-2); }
  .indicator { display: inline-block; margin-right: 7px; vertical-align: 1px; }
  .online { color: var(--green); }
</style>
