<script lang="ts">
  let { line, compact = false }: { line: string; compact?: boolean } = $props();
  let timestamp = $derived(line.match(/^\d\d:\d\d:\d\d /)?.[0] ?? "");
</script>

<div class="line mono" class:compact class:bad={/error|fail|warn/i.test(line)} title={compact ? line : undefined}>
  {#if timestamp}<time>{timestamp}</time>{/if}
  <span>{line.slice(timestamp.length)}</span>
</div>

<style>
  .line { display: flex; gap: 10px; font-size: 11px; white-space: pre-wrap; word-break: break-all; line-height: 1.65; padding: 1px 0; }
  time { flex: none; color: #9ca1aa; }
  .compact span { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
</style>
