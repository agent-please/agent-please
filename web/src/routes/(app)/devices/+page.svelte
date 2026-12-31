<script lang="ts">
  import { useMachine } from '@xstate/svelte';
  import { onMount, untrack } from 'svelte';
  import { AGENT_PLEASE_PUBLIC_API_URL } from '$app/env/public';
  import type { PageProps } from './$types';
  import { devicesMachine } from './_components/DevicesMachine.js';

  let { data }: PageProps = $props();

  const { snapshot, send } = useMachine(devicesMachine, {
    input: untrack(() => ({
      apiBaseUrl: AGENT_PLEASE_PUBLIC_API_URL,
      userId: data.user.id,
      deviceId: null
    }))
  });

  const connectionState = $derived(
    $snapshot.matches({ active: { ready: 'list' } })
      ? 'online'
      : $snapshot.matches('failed')
        ? 'failed'
        : 'connecting'
  );

  onMount(() => {
    send({ type: 'start' });
  });
</script>

<svelte:head>
  <title>Agent Please · Devices</title>
  <meta name="robots" content="noindex" />
</svelte:head>

<section class="devices-page" aria-labelledby="devices-heading">
  <div class="devices-hero">
    <p class="eyebrow">Remote control</p>
    <h1 id="devices-heading">Devices</h1>
    <p class="description">
      Connect to an online Agent Please Daemon and continue its task from this
      browser.
    </p>
  </div>

  {#if $snapshot.context.errorMessage}
    <p class="error-message" role="alert">{$snapshot.context.errorMessage}</p>
  {/if}

  {#if connectionState === 'connecting'}
    <div class="panel status-panel" role="status">
      <span class="status-dot connecting" aria-hidden="true"></span>
      <p>Looking for your connected devices…</p>
    </div>
  {:else if connectionState === 'failed'}
    <div class="panel status-panel">
      <h2>Devices are unavailable</h2>
      <p>Check your connection and try again.</p>
      <button
        class="primary-button"
        type="button"
        onclick={() => send({ type: 'retry' })}
      >
        Try again
      </button>
    </div>
  {:else if $snapshot.context.devices.length === 0}
    <div class="panel empty-panel">
      <h2>No connected devices</h2>
      <p>
        Install Agent Please Daemon on a Mac, Windows, or Linux computer and sign
        in with this account. Online daemons appear here automatically.
      </p>
      <a class="secondary-link" href="/install/macos">Install the daemon</a>
    </div>
  {:else}
    <section class="device-list" aria-label="Connected devices">
      <h2>Connected devices</h2>
      <ul>
        {#each $snapshot.context.devices as device (device.id)}
          <li>
            <a
              class="device-card"
              href={`/devices/${encodeURIComponent(device.id)}?name=${encodeURIComponent(device.name)}&hostname=${encodeURIComponent(device.hostname)}`}
            >
              <span class="device-icon" aria-hidden="true">▣</span>
              <span class="device-copy">
                <strong>{device.name}</strong>
                <span>
                  {device.hostname !== device.name
                    ? `${device.hostname} · Online · Agent Please Daemon`
                    : 'Online · Agent Please Daemon'}
                </span>
              </span>
              <span class="connect-label">Connect</span>
            </a>
          </li>
        {/each}
      </ul>
    </section>
  {/if}
</section>

<style>
  .devices-page {
    display: grid;
    gap: 1.5rem;
  }

  .devices-hero {
    max-width: 42rem;
  }

  .eyebrow {
    margin: 0 0 0.5rem;
    color: var(--accent-color);
    font-size: 0.75rem;
    font-weight: 800;
    letter-spacing: 0.14em;
    text-transform: uppercase;
  }

  h1,
  h2,
  p {
    margin-top: 0;
  }

  h1 {
    margin-bottom: 0.75rem;
    font-size: clamp(2rem, 5vw, 3rem);
    letter-spacing: -0.04em;
  }

  h2 {
    margin-bottom: 0.5rem;
    font-size: 1.15rem;
  }

  .description,
  .panel p {
    color: var(--muted-text-color);
    line-height: 1.65;
  }

  .panel,
  .device-list {
    padding: 1.5rem;
    border: 1px solid var(--border-color);
    border-radius: 1.25rem;
    background: var(--card-background);
  }

  .status-panel {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.75rem;
  }

  .status-panel p {
    margin: 0;
  }

  .status-panel h2 {
    width: 100%;
  }

  .status-panel .primary-button {
    margin-top: 0.5rem;
  }

  .status-dot {
    width: 0.75rem;
    height: 0.75rem;
    border-radius: 50%;
    background: var(--accent-color);
  }

  .status-dot.connecting {
    animation: pulse 1.2s ease-in-out infinite alternate;
  }

  .empty-panel p {
    max-width: 40rem;
  }

  .device-list h2 {
    margin-bottom: 1rem;
  }

  .device-list ul {
    display: grid;
    gap: 0.75rem;
    margin: 0;
    padding: 0;
    list-style: none;
  }

  .device-card {
    display: flex;
    align-items: center;
    gap: 1rem;
    padding: 1rem;
    border: 1px solid var(--border-color);
    border-radius: 1rem;
    color: inherit;
    text-decoration: none;
    transition:
      border-color 120ms ease,
      transform 120ms ease;
  }

  .device-card:hover {
    border-color: var(--accent-color);
    transform: translateY(-1px);
  }

  .device-card:focus-visible,
  .primary-button:focus-visible,
  .secondary-link:focus-visible {
    outline: 3px solid var(--focus-color);
    outline-offset: 3px;
  }

  .device-icon {
    display: grid;
    flex: 0 0 auto;
    width: 2.75rem;
    height: 2.75rem;
    place-items: center;
    border-radius: 0.85rem;
    background: var(--page-background);
    color: var(--accent-color);
    font-size: 1.25rem;
  }

  .device-copy {
    display: grid;
    flex: 1;
    gap: 0.2rem;
    min-width: 0;
  }

  .device-copy strong {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .device-copy span {
    color: var(--muted-text-color);
    font-size: 0.875rem;
  }

  .connect-label {
    flex: 0 0 auto;
    padding: 0.55rem 0.9rem;
    border-radius: 0.7rem;
    background: var(--accent-color);
    color: var(--accent-text-color);
    font-weight: 700;
  }

  .primary-button,
  .secondary-link {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    min-height: 2.75rem;
    padding: 0.65rem 1rem;
    border: 0;
    border-radius: 0.75rem;
    font: inherit;
    font-weight: 700;
    text-decoration: none;
    cursor: pointer;
  }

  .primary-button {
    background: var(--accent-color);
    color: var(--accent-text-color);
  }

  .secondary-link {
    margin-top: 0.5rem;
    background: var(--page-background);
    color: var(--accent-color);
  }

  .error-message {
    margin: 0;
    padding: 0.875rem 1rem;
    border: 1px solid color-mix(in srgb, var(--accent-color) 35%, transparent);
    border-radius: 0.75rem;
    color: #b42318;
    background: color-mix(in srgb, #b42318 8%, transparent);
  }

  @keyframes pulse {
    from {
      opacity: 0.35;
    }
    to {
      opacity: 1;
    }
  }

  @media (prefers-reduced-motion: reduce) {
    .status-dot.connecting {
      animation: none;
    }

    .device-card {
      transition: none;
    }
  }
</style>