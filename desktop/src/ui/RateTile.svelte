<script lang="ts">
  import { store } from "../lib/store.svelte";
  import { formatRate } from "../lib/format";
  import Icon from "./Icon.svelte";

  let { direction }: { direction: "rx" | "tx" } = $props();
  const id = $props.id();
  let down = $derived(direction === "rx");
  let points = $derived.by(() => {
    // Align the newest samples even when a tailnet has just joined.
    const values = new Array<number>(40).fill(0);
    for (const t of store.tailnets) {
      const samples = store.stats[t.name]?.[direction]?.slice(-values.length) ?? [];
      samples.forEach((v, i) => values[values.length - samples.length + i] += v);
    }
    const max = Math.max(1, ...values);
    return values.map((v, i) => `${i * 4},${30 - v / max * 27}`).join(" ");
  });
</script>

<div class="card" style:color={down ? "var(--accent)" : "var(--green)"}>
  <div class="label secondary"><Icon name={down ? "arrow-down" : "arrow-up"} size={13} />{down ? "Download" : "Upload"}</div>
  <strong class="num">{formatRate(store.totalRate[direction])}</strong>
  <svg viewBox="0 0 156 32" preserveAspectRatio="none" aria-hidden="true">
    <defs><linearGradient id={id} x2="0" y2="1">
      <stop stop-color="currentColor" stop-opacity=".3" />
      <stop offset="1" stop-color="currentColor" stop-opacity=".03" />
    </linearGradient></defs>
    <polygon points="0,32 {points} 156,32" fill="url(#{id})" />
    <polyline {points} stroke="currentColor" stroke-width="1.6" vector-effect="non-scaling-stroke" stroke-linejoin="round" fill="none" />
  </svg>
</div>

<style>
  .card { overflow: hidden; display: flex; flex-direction: column; }
  .label { padding: 11px 10px 0; display: flex; gap: 4px; align-items: center; font-size: 12px; font-weight: 500; }
  strong { margin: auto; font-size: clamp(16px, 2vw, 21px); letter-spacing: -.4px; font-weight: 600; white-space: nowrap; }
  svg { width: 100%; height: 32px; }
</style>
