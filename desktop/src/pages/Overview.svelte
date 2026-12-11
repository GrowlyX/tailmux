<script lang="ts">
  import { store } from "../lib/store.svelte";
  import { manager } from "../lib/manager.svelte";
  import { exitLabel } from "../lib/exit";
  import { color } from "../lib/format";
  import PageHeader from "../ui/PageHeader.svelte";
  import UpdateBanner from "../ui/UpdateBanner.svelte";
  import ThroughputChart from "../ui/ThroughputChart.svelte";
  import TailnetRow from "../ui/TailnetRow.svelte";
  import Icon from "../ui/Icon.svelte";
  import Meter from "../ui/Meter.svelte";
  import RateTile from "../ui/RateTile.svelte";
  import LogLine from "../ui/LogLine.svelte";

  let tun = $derived(store.status?.tun);
  let online = $derived(manager.peers.filter(p => p.online).length);
  let enabled = $derived(store.tailnets.filter(t => t.enabled));
</script>

<div class="scroll">
  <PageHeader title="Overview" subtitle={tun ? `TUN on ${tun.interface} · All apps` : "Proxy mode · SOCKS5 and HTTP"}>
    <button class="btn exit" class:warn={store.exit && !store.exit.active} onclick={() => manager.page = "exit-node"}>
      <Icon name={store.exit && !store.exit.active ? "warning" : "globe"} />
      <span class="truncate">{store.exit ? (store.exit.active ? exitLabel(store.exit) : "Exit node blocked") : "No exit node"}</span>
      <Icon name="chevron-right" size={11} />
    </button>
    <button class="btn prominent" onclick={() => { manager.page = "tailnets"; manager.showAdd = true; }}>
      <Icon name="plus" />Add tailnet
    </button>
  </PageHeader>
  {#if store.update}<UpdateBanner info={store.update} />{/if}
  <div class="metrics">
    <section class="card chart">
      <h2>Throughput <small><span class="indicator"></span>Live · 2 min</small></h2>
      <ThroughputChart height={150} embedded />
      <div class="legend">
        {#each enabled.slice(0, 4) as t}
          <span class="truncate" title={t.name}><i style:background={color(store.colorIndex(t.name))}></i>{t.name}</span>
        {:else}
          No enabled tailnets
        {/each}
        {#if enabled.length > 4}<span title={enabled.slice(4).map(t => t.name).join(", ")}>+{enabled.length - 4}</span>{/if}
      </div>
    </section>
    <Meter label="Tailnets online" count={store.runningCount} total={store.tailnets.length} color="var(--green)" onclick={() => manager.page = "tailnets"} />
    <Meter label="Devices online" count={online} total={manager.peers.length} color="var(--accent)" onclick={() => manager.page = "devices"} />
    <RateTile direction="rx" />
    <RateTile direction="tx" />
  </div>
  <div class="lower">
    <section class="card">
      <h2>Tailnets <button onclick={() => manager.page = "tailnets"}>Manage <Icon name="chevron-right" size={11} /></button></h2>
      {#each store.tailnets as t, i (t.name)}
        <div class="network"><TailnetRow tailnet={t} index={i} /></div>
      {:else}
        <div class="empty-state">Add your first tailnet to connect this device.</div>
      {/each}
    </section>
    <section class="console">
      <h2><span><Icon name="terminal" size={16} /></span>Recent activity <button onclick={() => manager.page = "logs"}>All logs <Icon name="chevron-right" size={11} /></button></h2>
      {#each manager.logs.slice(-8) as line}
        <LogLine {line} compact />
      {:else}
        <div class="waiting">Waiting for service activity…</div>
      {/each}
    </section>
  </div>
</div>

<style>
  .scroll, section { display: flex; flex-direction: column; gap: var(--gap); min-width: 0; }
  .scroll { flex: 1; overflow-y: auto; }
  .exit { max-width: 34%; }
  .warn { color: var(--orange); }
  .metrics, .lower { display: grid; gap: var(--gap); }
  .metrics { grid-template-columns: minmax(0, 1fr) repeat(2, 19%); grid-template-rows: 111px 111px; }
  .chart { grid-row: span 2; justify-content: space-between; }
  .lower { flex: 1; grid-template-columns: minmax(0, 1.15fr) minmax(0, 1fr); }
  section { padding: 14px; }
  h2 { margin: 0 0 5px; font-size: 14px; font-weight: 600; display: flex; align-items: center; gap: 7px; }
  h2 button, small { margin-left: auto; display: flex; gap: 4px; align-items: center; font-size: 11px; color: var(--fg-2); font-weight: 400; }
  h2 button { border: 0; padding: 3px 0 3px 8px; background: none; }
  h2 button:hover { text-decoration: underline; }
  .indicator { color: var(--green); }
  .legend { display: flex; gap: 14px; color: var(--fg-2); font-size: 11px; }
  i { display: inline-block; width: 10px; height: 3px; margin-right: 5px; vertical-align: middle; border-radius: 2px; }
  .network { background: var(--surface); border-radius: 9px; padding: 3px 2px; }
  .console h2 span { color: #4ddba0; display: flex; }
  .console button, .waiting { color: #a9abb1; }
  .waiting { font-size: 12px; }
</style>
