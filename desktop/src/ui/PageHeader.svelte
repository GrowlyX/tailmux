<script lang="ts">
  import type { Snippet } from "svelte";
  let { title, subtitle, children }: { title: string; subtitle: string; children?: Snippet } = $props();
</script>

<div class="header card">
  <div class="titles">
    <h1>{title}</h1>
    <div class="sub secondary">{subtitle}</div>
  </div>
  <span class="spacer"></span>
  {@render children?.()}
</div>

<style>
  .header { display: flex; align-items: center; gap: 10px; padding: 14px 17px; min-height: 72px; flex: none; }
  .titles { display: flex; flex-direction: column; gap: 4px; min-width: 0; }
  h1 { margin: 0; font-size: 21px; font-weight: 650; letter-spacing: -.55px; line-height: 1.2; }
  .sub { font-size: 12px; overflow-wrap: anywhere; }
  .spacer { flex: 1; }
</style>
