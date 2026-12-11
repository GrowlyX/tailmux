<script lang="ts">
  import type { TailnetStatus } from "../lib/api";
  import { needsSignature, running } from "../lib/api";
  import { color as paletteColor, detail, formatBytes, formatRate } from "../lib/format";
  import { store } from "../lib/store.svelte";
  import { invoke } from "../lib/bridge";
  import PillSwitch from "./PillSwitch.svelte";
  import Sparkline from "./Sparkline.svelte";

  let { tailnet, index }: { tailnet: TailnetStatus; index: number } = $props();
  let color = $derived(paletteColor(index));
  let isRunning = $derived(running(tailnet));
  let series = $derived(store.series(tailnet.name).slice(-40));
  let rate = $derived.by(() => { const r = store.rate(tailnet.name); return r.rx + r.tx; });
  let needsLogin = $derived((Boolean(tailnet.auth_url) || needsSignature(tailnet)) && tailnet.enabled);

  let help = $derived.by(() => {
    const lines = [tailnet.name + (tailnet.suffix ? ` (${tailnet.suffix})` : "")];
    if (needsSignature(tailnet) && tailnet.lock?.sign_command) {
      lines.push("This tailnet uses Tailnet Lock. Its devices ignore this one until a signing device runs:", tailnet.lock.sign_command);
    }
    if (tailnet.error) lines.push(tailnet.error);
    if (tailnet.self_ips?.length) lines.push("this device: " + tailnet.self_ips.join(", "));
    lines.push(...(tailnet.routes ?? []));
    const s = store.stats[tailnet.name];
    if (s) lines.push(`${formatBytes(s.rx_total)} in, ${formatBytes(s.tx_total)} out, ${s.conns} open`);
    return lines.join("\n");
  });

  function click() {
    if (tailnet.auth_url) void invoke("open_url", { url: tailnet.auth_url });
    else if (needsSignature(tailnet) && tailnet.lock?.sign_command) void invoke("copy_text", { text: tailnet.lock.sign_command });
  }
</script>

<div class="row" title={help}>
  <span class="dot" style:background={isRunning ? color : "rgb(var(--fg-rgb) / 0.2)"}></span>
  {#if needsLogin}
    <button class="text" onclick={click}>{@render rowText()}</button>
  {:else}
    <div class="text">{@render rowText()}</div>
  {/if}
  {#snippet rowText()}
    <span class="name">{tailnet.name}</span>
    <span class="detail" class:login={needsLogin || (tailnet.enabled && tailnet.error)}>{detail(tailnet)}</span>
  {/snippet}
  {#if isRunning}
    <Sparkline values={series} {color} />
    <span class="rate num secondary">{formatRate(rate)}</span>
  {/if}
  <span style:opacity={store.pending.has(tailnet.name) ? 0.5 : 1}>
    <PillSwitch label={tailnet.name} disabled={store.pending.has(tailnet.name)} on={tailnet.enabled} tint={color} onchange={(on) => store.setEnabled(tailnet.name, on)} />
  </span>
</div>

<style>
  .row { display: flex; align-items: center; gap: 10px; padding: 6px 8px; border-radius: 7px; }
  .row:hover { background: rgb(var(--fg-rgb) / 0.06); }
  .dot { width: 8px; height: 8px; border-radius: 50%; flex: none; }
  .text { background: none; border: none; text-align: left; padding: 0; min-width: 0; display: flex; flex-direction: column; gap: 1px; }
  .name { font-size: 13px; font-weight: 500; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .detail { font-size: 11px; color: var(--fg-2); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .detail.login { color: var(--orange); }
  .text { flex: 1; }
  .rate { font-size: 10px; width: 52px; text-align: right; flex: none; }
</style>
