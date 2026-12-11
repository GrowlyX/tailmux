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
    <strong class="num" class:large={total >= 100}>{count}<span class="secondary"> / {total}</span></strong>
  </div>
</button>

<style>
  button { border: 0; font-size: 12px; color: var(--fg-2); padding: 11px 12px; text-align: left; font-weight: 500; }
  button:hover { box-shadow: inset 0 0 0 1px var(--field-border); }
  .meter { position: relative; display: grid; place-items: center; margin-top: 5px; }
  svg { height: 63px; fill: none; stroke-width: 5px; stroke-linecap: round; }
  strong { position: absolute; bottom: 10px; font-size: 18px; font-weight: 650; background: var(--pane); border-radius: 5px; }
  strong.large { font-size: 14px; }
  span { font-size: 12px; font-weight: 500; }
</style>
