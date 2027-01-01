<script lang="ts">
  import { useMachine } from '@xstate/svelte';
  import { onMount, untrack } from 'svelte';
  import { page } from '$app/state';
  import { AGENT_PLEASE_PUBLIC_API_URL } from '$app/env/public';
  import type { PageProps } from './$types';
  import { devicesMachine } from '../_components/DevicesMachine.js';

  let { data }: PageProps = $props();

  const deviceId = page.params.deviceId ?? '';
  const deviceName = page.url.searchParams.get('name') || 'this device';
  const hostname = page.url.searchParams.get('hostname') || deviceName;
  const { snapshot, send } = useMachine(devicesMachine, {
    input: untrack(() => ({
      apiBaseUrl: AGENT_PLEASE_PUBLIC_API_URL,
      userId: data.user.id,
      deviceId
    }))
  });

  const isConnected = $derived(
    $snapshot.matches({ active: { ready: { remote: 'active' } } })
  );
  const selectedSnapshot = $derived(
    $snapshot.context.selectedTaskId
      ? ($snapshot.context.snapshots[$snapshot.context.selectedTaskId] ?? null)
      : null
  );
  const activeTask = $derived(
    selectedSnapshot !== null &&
      selectedSnapshot.state !== 'stopping' &&
      selectedSnapshot.state !== 'stopped' &&
      selectedSnapshot.state !== 'succeeded' &&
      selectedSnapshot.state !== 'failed'
      ? selectedSnapshot
      : null
  );
  const canStartTask = $derived(
    isConnected && $snapshot.context.goal.trim().length > 0
  );

  onMount(() => {
    send({ type: 'start' });
  });
</script>

<svelte:head>
  <title>Agent Please · {deviceName}</title>
  <meta name="robots" content="noindex" />
</svelte:head>

<section class="remote-page" aria-labelledby="device-heading">
  <a class="back-link" href="/devices">← Devices</a>

  <header class="remote-header">
    <div>
      <p class="eyebrow">Remote device</p>
      <h1 id="device-heading">{deviceName}</h1>
      {#if hostname !== deviceName}
        <p class="hostname">{hostname}</p>
      {/if}
    </div>
    <span class:connected={isConnected} class="connection-badge">
      {isConnected ? 'Connected' : 'Connecting'}
    </span>
  </header>

  {#if $snapshot.context.availableUpdate}
    <section class="panel update-panel" aria-live="polite">
      <div>
        <p class="eyebrow">Update available</p>
        <h2>Version {$snapshot.context.availableUpdate.version}</h2>
        <p>
          Updating stops any active task, downloads and verifies the release,
          then restarts the daemon. You can start or resume work afterwards.
        </p>
        {#if $snapshot.context.updateError}
          <p class="error-text">{$snapshot.context.updateError}</p>
        {/if}
      </div>
      <div class="update-actions">
        {#if $snapshot.context.updateStatus === 'installing'}
          <button class="primary-button" type="button" disabled>
            Installing…
          </button>
        {:else if $snapshot.context.updateStatus === 'installed'}
          <span class="update-complete">Update installed. Reconnecting…</span>
        {:else}
          <button
            class="primary-button"
            type="button"
            onclick={() => send({ type: 'update.installRequested' })}
          >
            Update now
          </button>
          <button
            class="secondary-button"
            type="button"
            onclick={() => send({ type: 'update.dismissed' })}
          >
            Later
          </button>
        {/if}
      </div>
    </section>
  {/if}

  {#if $snapshot.matches('failed')}
    <section class="panel failure-panel" aria-live="polite">
      <h2>Connection unavailable</h2>
      <p class="error-text">
        {$snapshot.context.errorMessage ?? 'The device connection closed.'}
      </p>
      <button
        class="primary-button"
        type="button"
        onclick={() => send({ type: 'retry' })}
      >
        Try again
      </button>
    </section>
  {:else if !isConnected}
    <section class="panel status-panel" role="status">
      <span class="status-dot" aria-hidden="true"></span>
      <p>Connecting to {deviceName}…</p>
    </section>
  {/if}

  <div class="remote-grid">
    <div class="primary-column">
      <section class="panel task-panel" aria-labelledby="current-task-heading">
        <div class="section-heading">
          <h2 id="current-task-heading">Current task</h2>
          {#if activeTask}
            <button
              class="danger-button"
              type="button"
              onclick={() => send({ type: 'task.stopRequested' })}
            >
              Stop task
            </button>
          {/if}
        </div>

        {#if selectedSnapshot}
          <div class="task-summary">
            <h3>{selectedSnapshot.goal}</h3>
            <p class="task-state" data-state={selectedSnapshot.state}>
              {selectedSnapshot.state}
            </p>
            <dl>
              <div>
                <dt>Provider</dt>
                <dd>{selectedSnapshot.provider ?? 'Starting…'}</dd>
              </div>
              <div>
                <dt>Steps</dt>
                <dd>{selectedSnapshot.stepCount}</dd>
              </div>
              <div>
                <dt>Tools</dt>
                <dd>{selectedSnapshot.toolCount}</dd>
              </div>
            </dl>
            {#if selectedSnapshot.message}
              <p class="task-message">{selectedSnapshot.message}</p>
            {/if}
          </div>
        {:else if $snapshot.context.selectedTaskId}
          <p class="muted" role="status">Starting task…</p>
        {:else}
          <p class="muted">No task has been started from this device yet.</p>
        {/if}
      </section>

      {#if $snapshot.context.taskOrder.length > 1}
        <section class="panel tasks-panel" aria-labelledby="tasks-heading">
          <h2 id="tasks-heading">Tasks</h2>
          <ul>
            {#each $snapshot.context.taskOrder as taskId (taskId)}
              {@const task = $snapshot.context.snapshots[taskId]}
              {#if task}
                <li>
                  <button
                    type="button"
                    class:selected={taskId === $snapshot.context.selectedTaskId}
                    onclick={() => send({ type: 'task.selected', taskId })}
                  >
                    <span>{task.goal}</span>
                    <small>{task.state}</small>
                  </button>
                </li>
              {/if}
            {/each}
          </ul>
        </section>
      {/if}

      <section class="panel activity-panel" aria-labelledby="activity-heading">
        <h2 id="activity-heading">Activity</h2>
        {#if $snapshot.context.activities.length === 0}
          <p class="muted">No activity yet.</p>
        {:else}
          <ol class="activity-list" aria-live="polite">
            {#each $snapshot.context.activities as activity (activity.id)}
              <li class:error={activity.isError}>{activity.text}</li>
            {/each}
          </ol>
        {/if}
      </section>
    </div>

    <aside class="panel new-task-panel" aria-labelledby="new-task-heading">
      <h2 id="new-task-heading">New task</h2>
      <p class="muted">
        Describe what this device should do. The daemon will start a new task
        using its desktop capabilities.
      </p>
      <form
        onsubmit={(event) => {
          event.preventDefault();
          send({ type: 'task.startRequested' });
        }}
      >
        <label for="task-goal">Task goal</label>
        <textarea
          id="task-goal"
          rows="5"
          placeholder="What should this device do?"
          value={$snapshot.context.goal}
          oninput={(event) =>
            send({
              type: 'goal.changed',
              goal: event.currentTarget.value
            })}
        ></textarea>
        <button class="primary-button" type="submit" disabled={!canStartTask}>
          Run task
        </button>
      </form>
    </aside>
  </div>
</section>

<style>
  .remote-page {
    display: grid;
    gap: 1.25rem;
  }

  .back-link {
    width: fit-content;
    color: var(--muted-text-color);
    font-weight: 650;
    text-decoration: none;
  }

  .back-link:hover {
    color: var(--accent-color);
  }

  .remote-header {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 1rem;
  }

  .eyebrow {
    margin: 0 0 0.35rem;
    color: var(--accent-color);
    font-size: 0.75rem;
    font-weight: 800;
    letter-spacing: 0.14em;
    text-transform: uppercase;
  }

  h1,
  h2,
  h3,
  p {
    margin-top: 0;
  }

  h1 {
    margin-bottom: 0;
    overflow-wrap: anywhere;
    font-size: clamp(1.75rem, 4vw, 2.5rem);
    letter-spacing: -0.04em;
  }

  .hostname {
    margin: 0.3rem 0 0;
    color: var(--muted-text-color);
    font-size: 0.875rem;
    overflow-wrap: anywhere;
  }

  h2 {
    margin-bottom: 0;
    font-size: 1.1rem;
  }

  h3 {
    margin-bottom: 0.75rem;
    overflow-wrap: anywhere;
    font-size: 1.1rem;
    line-height: 1.45;
  }

  .connection-badge {
    flex: 0 0 auto;
    padding: 0.4rem 0.7rem;
    border-radius: 999px;
    background: var(--page-background);
    color: var(--muted-text-color);
    font-size: 0.8rem;
    font-weight: 750;
  }

  .connection-badge.connected {
    background: color-mix(in srgb, #12805c 12%, transparent);
    color: #087443;
  }

  .remote-grid {
    display: grid;
    gap: 1.25rem;
    align-items: start;
  }

  .primary-column {
    display: grid;
    gap: 1.25rem;
    min-width: 0;
  }

  .panel {
    padding: 1.25rem;
    border: 1px solid var(--border-color);
    border-radius: 1.1rem;
    background: var(--card-background);
  }

  .update-panel {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 1.25rem;
    border-color: var(--accent-color);
  }

  .update-panel h2 {
    margin-bottom: 0.4rem;
  }

  .update-panel p {
    margin-bottom: 0;
    color: var(--muted-text-color);
    line-height: 1.55;
  }

  .update-panel .error-text {
    margin-top: 0.5rem;
  }

  .update-actions {
    display: flex;
    flex: 0 0 auto;
    gap: 0.6rem;
  }

  .secondary-button {
    min-height: 2.75rem;
    padding: 0.65rem 1rem;
    border: 1px solid var(--border-color);
    border-radius: 0.75rem;
    background: transparent;
    color: inherit;
    font: inherit;
    font-weight: 700;
    cursor: pointer;
  }

  .update-complete {
    color: #087443;
    font-weight: 700;
  }

  .status-panel {
    display: flex;
    align-items: center;
    gap: 0.75rem;
  }

  .status-panel p {
    margin: 0;
    color: var(--muted-text-color);
  }

  .status-dot {
    width: 0.75rem;
    height: 0.75rem;
    border-radius: 50%;
    background: var(--accent-color);
    animation: pulse 1.2s ease-in-out infinite alternate;
  }

  .section-heading {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 1rem;
    margin-bottom: 1rem;
  }

  .task-state {
    display: inline-flex;
    margin-bottom: 1rem;
    padding: 0.25rem 0.55rem;
    border-radius: 999px;
    background: var(--page-background);
    color: var(--muted-text-color);
    font-size: 0.78rem;
    font-weight: 750;
    text-transform: capitalize;
  }

  .task-state[data-state='succeeded'] {
    color: #087443;
  }

  .task-state[data-state='failed'] {
    color: #b42318;
  }

  .task-state[data-state='running'],
  .task-state[data-state='preparing'] {
    color: var(--accent-color);
  }

  dl {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 0.75rem;
    margin: 0;
  }

  dl div {
    min-width: 0;
  }

  dt {
    color: var(--muted-text-color);
    font-size: 0.75rem;
  }

  dd {
    margin: 0.2rem 0 0;
    overflow-wrap: anywhere;
    font-weight: 700;
  }

  .task-message {
    margin: 1rem 0 0;
    padding-top: 1rem;
    border-top: 1px solid var(--border-color);
    line-height: 1.55;
  }

  .tasks-panel ul {
    display: grid;
    gap: 0.5rem;
    margin: 1rem 0 0;
    padding: 0;
    list-style: none;
  }

  .tasks-panel button {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 1rem;
    width: 100%;
    padding: 0.75rem;
    border: 1px solid var(--border-color);
    border-radius: 0.75rem;
    background: transparent;
    color: inherit;
    font: inherit;
    text-align: left;
    cursor: pointer;
  }

  .tasks-panel button.selected {
    border-color: var(--accent-color);
  }

  .tasks-panel button span {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .tasks-panel small {
    flex: 0 0 auto;
    color: var(--muted-text-color);
    text-transform: capitalize;
  }

  .activity-panel h2 {
    margin-bottom: 1rem;
  }

  .activity-list {
    display: grid;
    gap: 0.65rem;
    max-height: 28rem;
    margin: 0;
    padding: 0;
    overflow-y: auto;
    list-style: none;
  }

  .activity-list li {
    padding: 0.75rem;
    border-radius: 0.75rem;
    background: var(--page-background);
    line-height: 1.5;
    overflow-wrap: anywhere;
    white-space: pre-wrap;
  }

  .activity-list li.error {
    color: #b42318;
  }

  .new-task-panel p {
    line-height: 1.55;
  }

  .new-task-panel form {
    display: grid;
    gap: 0.75rem;
    margin-top: 1rem;
  }

  .new-task-panel label {
    font-size: 0.85rem;
    font-weight: 700;
  }

  .new-task-panel textarea {
    width: 100%;
    min-height: 8rem;
    resize: vertical;
    padding: 0.8rem;
    border: 1px solid var(--border-color);
    border-radius: 0.75rem;
    background: var(--page-background);
    color: inherit;
    font: inherit;
    line-height: 1.5;
  }

  .new-task-panel textarea:focus-visible,
  .tasks-panel button:focus-visible,
  .primary-button:focus-visible,
  .secondary-button:focus-visible,
  .danger-button:focus-visible,
  .back-link:focus-visible {
    outline: 3px solid var(--focus-color);
    outline-offset: 3px;
  }

  .primary-button,
  .danger-button {
    min-height: 2.75rem;
    padding: 0.65rem 1rem;
    border: 0;
    border-radius: 0.75rem;
    font: inherit;
    font-weight: 750;
    cursor: pointer;
  }

  .primary-button {
    background: var(--accent-color);
    color: var(--accent-text-color);
  }

  .primary-button:disabled {
    cursor: not-allowed;
    opacity: 0.5;
  }

  .danger-button {
    background: color-mix(in srgb, #b42318 10%, transparent);
    color: #b42318;
  }

  .failure-panel {
    border-color: color-mix(in srgb, #b42318 35%, var(--border-color));
  }

  .error-text,
  .activity-list li.error {
    color: #b42318;
  }

  .muted {
    margin-bottom: 0;
    color: var(--muted-text-color);
    line-height: 1.55;
  }

  @keyframes pulse {
    from {
      opacity: 0.35;
    }
    to {
      opacity: 1;
    }
  }

  @media (min-width: 56rem) {
    .remote-grid {
      grid-template-columns: minmax(0, 1fr) minmax(17rem, 22rem);
    }
  }

  @media (max-width: 40rem) {
    .update-panel {
      align-items: stretch;
      flex-direction: column;
    }

    .update-actions {
      flex-wrap: wrap;
    }
  }

  @media (prefers-reduced-motion: reduce) {
    .status-dot {
      animation: none;
    }
  }
</style>