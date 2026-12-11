<script lang="ts">
  import { store } from "../lib/store.svelte";
  import { manager } from "../lib/manager.svelte";
  import { needsSignature, running } from "../lib/api";
  import { color, formatBytes, stateWord } from "../lib/format";
  import PageHeader from "../ui/PageHeader.svelte";
  import PillSwitch from "../ui/PillSwitch.svelte";
  import Icon from "../ui/Icon.svelte";

  let confirm = $state<{ name: string; kind: "remove" | "logout" } | null>(null);
  let menuFor = $state<string | null>(null);
  let addDialog = $state<HTMLDialogElement>();
  let confirmDialog = $state<HTMLDialogElement>();

  $effect(() => {
    if (!addDialog) return;
    if (manager.showAdd && !addDialog.open) addDialog.showModal();
    if (!manager.showAdd && addDialog.open) addDialog.close();
  });
  $effect(() => {
    if (!confirmDialog) return;
    if (confirm && !confirmDialog.open) confirmDialog.showModal();
    if (!confirm && confirmDialog.open) confirmDialog.close();
  });

  function closeAdd() {
    manager.showAdd = false;
    manager.addedLoginURL = null;
    manager.error = null;
  }
  function stateColor(t: (typeof store.tailnets)[number]) {
    if ((t.auth_url || needsSignature(t) || t.error) && t.enabled) return "var(--orange)";
    return running(t) ? "var(--green)" : "var(--fg-2)";
  }
</script>

<svelte:window onclick={() => (menuFor = null)} onkeydown={(e) => { if (e.key === "Escape") menuFor = null; }} />

<PageHeader title="Tailnets" subtitle="{store.runningCount} of {store.tailnets.length} connected">
  <button class="btn prominent" onclick={() => (manager.showAdd = true)}><Icon name="plus" size={12} stroke={2.5} />Add tailnet</button>
</PageHeader>
<div class="scroll">
  <div class="list">
    {#each store.tailnets as t, i (t.name)}
      {@const c = color(i)}
      {@const s = store.stats[t.name]}
      <div class="tcard card">
        <div class="top">
          <span class="dot" style:background={running(t) ? c : "rgb(var(--fg-rgb) / 0.2)"}></span>
          <span class="name">{t.name}</span>
          <span class="state" style:color={stateColor(t)}>{stateWord(t)}</span>
          <span class="spacer"></span>
          {#if t.auth_url}
            <button class="btn prominent" onclick={() => manager.openLogin(t.auth_url!)}>Log in…</button>
          {/if}
          <PillSwitch label={t.name} disabled={store.pending.has(t.name)} on={t.enabled} tint={c} onchange={(on) => store.setEnabled(t.name, on)} />
          <span class="menu-wrap">
            <button class="more" title="More actions for {t.name}" aria-expanded={menuFor === t.name} onclick={(e) => { e.stopPropagation(); menuFor = menuFor === t.name ? null : t.name; }}>
              <Icon name="ellipsis" size={16} stroke={1.6} />
            </button>
            {#if menuFor === t.name}
              <div class="menu" role="group" aria-label="Tailnet actions">
                {#if t.suffix}<button onclick={() => manager.copy(t.suffix!)}>Copy MagicDNS suffix</button>{/if}
                {#if t.self_ips?.[0]}<button onclick={() => manager.copy(t.self_ips![0])}>Copy this device's IP</button>{/if}
                <hr />
                {#if !t.auth_url}<button onclick={() => (confirm = { name: t.name, kind: "logout" })}>Log out…</button>{/if}
                <button class="danger" onclick={() => (confirm = { name: t.name, kind: "remove" })}>Remove…</button>
              </div>
            {/if}
          </span>
        </div>
        <div class="details">
          {#each [
            ["MagicDNS", t.suffix ?? "–"],
            ["This device", t.self_ips?.[0] ?? "–"],
            ["Devices", `${t.online}/${t.peers} online`],
            ["Routes", String(t.routes?.length ?? 0)],
            ...(s ? [["Transferred", formatBytes(s.rx_total + s.tx_total)]] : []),
          ] as [label, value]}
            <div class="detail">
              <div class="dl secondary">{label}</div>
              <div class="dv num selectable">{value}</div>
            </div>
          {/each}
        </div>
        {#if needsSignature(t) && t.lock?.sign_command}
          <div class="lock">
            <div class="lock-note">This tailnet uses Tailnet Lock, and its devices ignore this one until it's signed. Run this on a signing device:</div>
            <div class="lock-cmd">
              <span class="mono selectable">{t.lock.sign_command}</span>
              <button class="btn" onclick={() => manager.copy(t.lock!.sign_command!)}>Copy</button>
            </div>
          </div>
        {/if}
        {#if t.error && t.enabled}
          <div class="lock-note selectable">{t.error}</div>
        {/if}
        {#if t.routes?.length}
          <div class="routes mono secondary">{t.routes.join("   ")}</div>
        {/if}
      </div>
    {/each}
    {#if store.tailnets.length === 0}
      <div class="empty secondary">No tailnets yet. Add one to get started.</div>
    {/if}
  </div>
</div>

<dialog bind:this={addDialog} aria-label="Add a tailnet" onclose={closeAdd} oncancel={closeAdd}>
  <div class="sheet">
    <h2>Add a tailnet</h2>
    {#if manager.addedLoginURL}
      <p>Almost there: sign in to this tailnet with the account that owns it.</p>
      <div class="url mono secondary selectable">{manager.addedLoginURL}</div>
      <div class="actions">
        <button class="btn" onclick={closeAdd}>Done</button>
        <button class="btn prominent" onclick={() => manager.openLogin(manager.addedLoginURL!)}>Open login page</button>
      </div>
    {:else}
      <form onsubmit={(e) => { e.preventDefault(); void manager.addTailnet(); }}>
        <label><span>Name</span><input class="field" bind:value={manager.newName} placeholder="work" autocomplete="off" /></label>
        <label><span>Control server</span><input class="field" bind:value={manager.newControl} placeholder="Tailscale (leave empty) or a Headscale URL" autocomplete="off" /></label>
        <label><span>Auth key</span><input class="field" type="password" bind:value={manager.newKey} placeholder="optional; empty logs in through the browser" autocomplete="off" /></label>
        <div class="note secondary">The name is also a DNS suffix: devices become host.name.</div>
        {#if manager.error}<div class="err">{manager.error}</div>{/if}
        <div class="actions">
          <button type="button" class="btn" onclick={closeAdd}>Cancel</button>
          <button type="submit" class="btn prominent" disabled={!manager.newName.trim() || manager.busy}>Add</button>
        </div>
      </form>
    {/if}
  </div>
</dialog>

<dialog bind:this={confirmDialog} aria-label="Confirm tailnet action" onclose={() => (confirm = null)} oncancel={() => (confirm = null)}>
  <div class="sheet confirm">
    {#if confirm?.kind === "logout"}
      <h2>Log out of {confirm.name}?</h2>
      <p class="secondary">This device leaves the tailnet; you'll need to log in again.</p>
    {:else}
      <h2>Remove {confirm?.name}?</h2>
      <p class="secondary">Removes {confirm?.name} and signs this device out of it. Adding it back needs a new login.</p>
    {/if}
    <div class="actions">
      <button class="btn" onclick={() => (confirm = null)}>Cancel</button>
      <button class="btn danger" onclick={() => {
        const c = confirm!;
        confirm = null;
        void (c.kind === "logout" ? manager.logout(c.name) : manager.remove(c.name));
      }}>{confirm?.kind === "logout" ? "Log out" : "Remove"}</button>
    </div>
  </div>
</dialog>

<style>
  .scroll { flex: 1; overflow-y: auto; min-height: 0; }
  .list { display: flex; flex-direction: column; gap: 10px; padding-bottom: 8px; }
  .tcard { padding: 16px; display: flex; flex-direction: column; gap: 10px; }
  .top { display: flex; align-items: center; gap: 10px; }
  .dot { width: 10px; height: 10px; border-radius: 50%; flex: none; }
  .name { font-size: 15px; font-weight: 600; overflow-wrap: anywhere; }
  .state { font-size: 11px; background: var(--surface); border-radius: 14px; padding: 4px 8px; white-space: nowrap; }
  .lock { display: flex; flex-direction: column; gap: 6px; margin-top: 10px; }
  .lock-note { font-size: 12px; color: var(--orange); }
  .lock-cmd { display: flex; align-items: center; gap: 8px; font-size: 11px; }
  .lock-cmd span { flex: 1; word-break: break-all; }
  .spacer { flex: 1; }
  .menu-wrap { position: relative; display: flex; }
  .more { border: none; background: none; padding: 2px; color: var(--fg-2); display: flex; border-radius: 6px; }
  .more:hover { color: var(--fg); background: rgb(var(--fg-rgb) / 0.08); }
  .menu { position: absolute; right: 0; top: 24px; z-index: 5; min-width: 200px; padding: 4px; border-radius: 8px; background: var(--bg); border: 1px solid var(--field-border); box-shadow: 0 8px 24px rgb(0 0 0 / 0.2); display: flex; flex-direction: column; }
  .menu button { text-align: left; border: none; background: none; padding: 5px 10px; border-radius: 5px; font-size: 13px; }
  .menu button:hover { background: var(--accent); color: #fff; }
  .menu button.danger { color: var(--red); }
  .menu button.danger:hover { color: #fff; }
  .menu hr { border: none; border-top: 1px solid var(--field-border); margin: 4px 6px; }
  .details { display: grid; grid-template-columns: 1.5fr 1.25fr 1fr .65fr 1fr; gap: 10px; background: var(--surface); padding: 12px; border-radius: 9px; overflow-wrap: anywhere; }
  .detail { display: flex; flex-direction: column; gap: 2px; }
  .dl { font-size: 11px; }
  .dv { font-size: 12px; }
  .routes { font-size: 11px; white-space: pre-wrap; display: -webkit-box; -webkit-line-clamp: 2; line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; }
  .empty { padding: 40px; text-align: center; }

  .sheet { width: 460px; padding: 24px; border-radius: 12px; background: var(--pane); display: flex; flex-direction: column; gap: 16px; }
  .sheet.confirm { width: 380px; }
  h2 { margin: 0; font-size: 18px; font-weight: 700; }
  p { margin: 0; }
  form { display: flex; flex-direction: column; gap: 10px; }
  label { display: grid; grid-template-columns: 110px 1fr; align-items: center; gap: 10px; font-size: 13px; }
  .note { font-size: 11px; }
  .err { font-size: 12px; color: var(--orange); }
  .url { font-size: 11px; word-break: break-all; }
  .actions { display: flex; justify-content: flex-end; gap: 8px; }
</style>
