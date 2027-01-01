<script lang="ts">
  let { label, count, total, color, onclick }: {
    label: string; count: number; total: number; color: string; onclick: () => void;
  } = $props();
</script>

<button class="card" {onclick}>
  {label}
  <div class="meter" style:color>
    <svg viewBox="0 0 80 64" aria-hidden="true">
      <path d="M12 57a33 33 0 1 1 56 0" stroke="var(--wash)" />
      {#if count && total}
        <path d="M12 57a33 33 0 1 1 56 0" pathLength="100" stroke="currentColor" stroke-dasharray="{100 * count / total} 100" />
      {/if}
    </svg>
    <strong class="num">{count}<span class="secondary">of {total}</span></strong>
  </div>
</button>

<style>
  button { border: 0; font-size: 12px; color: var(--fg-2); padding: 11px 12px; text-align: left; font-weight: 500; }
  button:hover { box-shadow: inset 0 0 0 1px var(--field-border); }
  .meter { position: relative; display: grid; place-items: center; margin-top: 5px; }
  svg { height: 63px; fill: none; stroke-width: 5px; stroke-linecap: round; }
  strong { position: absolute; top: 15px; display: grid; justify-items: center; font-size: 19px; font-weight: 650; line-height: 1.1; }
  span { font-size: 10px; font-weight: 500; }
</style>
