<script lang="ts">
  import { manager } from "../lib/manager.svelte";
  import PageHeader from "../ui/PageHeader.svelte";
  import LogLine from "../ui/LogLine.svelte";
  import Icon from "../ui/Icon.svelte";

  let box = $state<HTMLElement>();
  let query = $state("");
  let stick = true;
  let lines = $derived(manager.logs.filter(line => line.toLowerCase().includes(query.trim().toLowerCase())));
  $effect(() => {
    lines;
    if (box && stick) box.scrollTop = box.scrollHeight;
  });
  function onscroll() {
    if (box) stick = box.scrollHeight - box.scrollTop - box.clientHeight < 24;
  }
</script>

<PageHeader title="Logs" subtitle="{lines.length} entries · Newest at the bottom">
  <input class="field" type="search" bind:value={query} placeholder="Filter logs" aria-label="Filter logs" />
  <button class="btn" disabled={!lines.length} onclick={() => manager.copy(lines.join("\n"))}><Icon name="copy" />{query ? "Copy filtered" : "Copy all"}</button>
</PageHeader>
<div class="log console selectable" bind:this={box} {onscroll}>
  {#each lines as line}
    <LogLine {line} />
  {:else}
    <div>{query ? "No matching entries" : "Waiting for service activity…"}</div>
  {/each}
</div>

<style>
  input { width: 185px; }
  .log { flex: 1; overflow: auto; min-height: 0; padding: 14px 18px; }
</style>
