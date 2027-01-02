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
  const selectedConversationId = $derived(
    $snapshot.context.selectedConversationId
  );
  const selectedConversation = $derived(
    selectedConversationId
      ? ($snapshot.context.conversations[selectedConversationId] ?? null)
      : null
  );
  const messages = $derived(
    selectedConversationId
      ? ($snapshot.context.conversationMessages[selectedConversationId] ?? [])
      : []
  );
  const conversationTasks = $derived(
    selectedConversationId
      ? ($snapshot.context.conversationTasks[selectedConversationId] ?? [])
          .map((taskId) => $snapshot.context.snapshots[taskId])
          .filter((task) => task !== undefined)
      : []
  );
  const activeTask = $derived(
    conversationTasks.find(
      (task) =>
        task.state !== 'stopping' &&
        task.state !== 'stopped' &&
        task.state !== 'succeeded' &&
        task.state !== 'failed'
    ) ?? null
  );
  const canSendMessage = $derived(
    isConnected && $snapshot.context.composer.trim().length > 0
  );
  const recentActivities = $derived(
    $snapshot.context.activities.slice(-12).reverse()
  );
  const legacySelectedSnapshot = $derived(
    $snapshot.context.selectedTaskId
      ? ($snapshot.context.snapshots[$snapshot.context.selectedTaskId] ?? null)
      : null
  );
  const legacyActiveTask = $derived(
    legacySelectedSnapshot !== null &&
      legacySelectedSnapshot.state !== 'stopping' &&
      legacySelectedSnapshot.state !== 'stopped' &&
      legacySelectedSnapshot.state !== 'succeeded' &&
      legacySelectedSnapshot.state !== 'failed'
      ? legacySelectedSnapshot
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

  {#if $snapshot.context.errorMessage && isConnected}
    <p class="error-text" role="alert">{$snapshot.context.errorMessage}</p>
  {/if}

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

  {#if $snapshot.context.conversationsLoaded}
    <div class="remote-grid">
      <aside class="panel conversations-panel" aria-labelledby="conversations-heading">
      <div class="section-heading">
        <h2 id="conversations-heading">Conversations</h2>
        <button
          class="secondary-button"
          type="button"
          disabled={!isConnected}
          onclick={() => send({ type: 'conversation.newRequested' })}
        >
          New
        </button>
      </div>
      {#if $snapshot.context.conversationOrder.length === 0}
        <p class="muted">No conversations on this device yet.</p>
      {:else}
        <ul class="conversation-list">
          {#each $snapshot.context.conversationOrder as conversationId (conversationId)}
            {@const conversation = $snapshot.context.conversations[conversationId]}
            {#if conversation}
              <li>
                <button
                  type="button"
                  class:selected={conversationId === selectedConversationId}
                  onclick={() =>
                    send({ type: 'conversation.selected', conversationId })}
                >
                  <span>{conversation.title}</span>
                  <small>
                    {conversation.messageCount}
                    {conversation.messageCount === 1 ? 'message' : 'messages'}
                    {#if conversation.activeTaskId}
                      · Running
                    {/if}
                  </small>
                </button>
              </li>
            {/if}
          {/each}
        </ul>
      {/if}
    </aside>

    <section class="panel conversation-panel" aria-labelledby="conversation-heading">
      {#if selectedConversation}
        <div class="section-heading conversation-heading">
          <div>
            <h2 id="conversation-heading">{selectedConversation.title}</h2>
            {#if activeTask}
              <p class="task-state" data-state={activeTask.state}>
                {activeTask.state}
              </p>
            {/if}
          </div>
          {#if activeTask}
            <button
              class="danger-button"
              type="button"
              onclick={() => send({ type: 'conversation.stopRequested' })}
            >
              Stop
            </button>
          {/if}
        </div>

        <ol class="transcript" aria-live="polite">
          {#each messages as message (message.messageId)}
            <li class:user={message.role === 'user'} data-role={message.role}>
              <span class="message-role">
                {message.role === 'user'
                  ? 'You'
                  : message.role === 'assistant'
                    ? 'Agent P'
                    : message.role === 'tool'
                      ? 'Tool'
                      : 'System'}
              </span>
              <p>{message.text}</p>
            </li>
          {:else}
            <li class="empty-transcript">No messages yet.</li>
          {/each}
        </ol>

        {#if recentActivities.length > 0}
          <details class="activity-details">
            <summary>Recent activity</summary>
            <ol class="activity-list">
              {#each recentActivities as activity (activity.id)}
                <li class:error={activity.isError}>{activity.text}</li>
              {/each}
            </ol>
          </details>
        {/if}
      {:else}
        <div class="conversation-empty">
          <p class="eyebrow">Remote conversation</p>
          <h2 id="conversation-heading">Start a conversation</h2>
          <p class="muted">
            Ask this device to do something, then keep following up in the same
            conversation. The transcript is stored on the device and can be
            resumed after reconnecting.
          </p>
        </div>
      {/if}

      <form
        class="composer"
        onsubmit={(event) => {
          event.preventDefault();
          send({ type: 'conversation.sendRequested' });
        }}
      >
        <label class="visually-hidden" for="conversation-message">
          Message
        </label>
        <textarea
          id="conversation-message"
          rows="3"
          placeholder="Message this device…"
          value={$snapshot.context.composer}
          oninput={(event) =>
            send({
              type: 'composer.changed',
              text: event.currentTarget.value
            })}
        ></textarea>
        <button class="primary-button" type="submit" disabled={!canSendMessage}>
          {selectedConversation ? 'Send' : 'Start conversation'}
        </button>
      </form>
    </section>
    </div>
  {:else}
    <div class="remote-grid">
      <div class="primary-column">
        <section class="panel">
          <div class="section-heading">
            <h2>Current task</h2>
            {#if legacyActiveTask}
              <button
                class="danger-button"
                type="button"
                onclick={() => send({ type: 'task.stopRequested' })}
              >
                Stop task
              </button>
            {/if}
          </div>
          {#if legacySelectedSnapshot}
            <h3>{legacySelectedSnapshot.goal}</h3>
            <p class="task-state" data-state={legacySelectedSnapshot.state}>
              {legacySelectedSnapshot.state}
            </p>
            <p class="muted">
              {legacySelectedSnapshot.provider ?? 'Starting…'} ·
              {legacySelectedSnapshot.stepCount} steps ·
              {legacySelectedSnapshot.toolCount} tools
            </p>
            {#if legacySelectedSnapshot.message}
              <p>{legacySelectedSnapshot.message}</p>
            {/if}
          {:else if $snapshot.context.selectedTaskId}
            <p class="muted" role="status">Starting task…</p>
          {:else}
            <p class="muted">No task has been started from this device yet.</p>
          {/if}
        </section>

        {#if $snapshot.context.taskOrder.length > 1}
          <section class="panel">
            <h2>Tasks</h2>
            <ul class="conversation-list">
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

        <section class="panel">
          <h2>Activity</h2>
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

      <aside class="panel">
        <h2>New task</h2>
        <p class="muted">
          Describe what this device should do. The daemon will start a new task
          using its desktop capabilities.
        </p>
        <form
          class="composer"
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
  {/if}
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

  .conversations-panel {
    align-self: start;
  }

  .conversation-list {
    display: grid;
    gap: 0.5rem;
    margin: 0;
    padding: 0;
    list-style: none;
  }

  .conversation-list button {
    display: grid;
    gap: 0.25rem;
    width: 100%;
    padding: 0.75rem;
    border: 1px solid transparent;
    border-radius: 0.75rem;
    background: var(--page-background);
    color: inherit;
    font: inherit;
    text-align: left;
    cursor: pointer;
  }

  .conversation-list button.selected {
    border-color: var(--accent-color);
  }

  .conversation-list button span {
    overflow: hidden;
    font-weight: 700;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .conversation-list button small {
    color: var(--muted-text-color);
  }

  .conversation-panel {
    display: flex;
    flex-direction: column;
    gap: 1rem;
    min-height: 32rem;
  }

  .conversation-heading {
    align-items: flex-start;
    margin-bottom: 0;
  }

  .conversation-empty {
    display: grid;
    gap: 0.6rem;
    padding: 1rem 0;
  }

  .conversation-empty h2,
  .conversation-empty p {
    margin-bottom: 0;
  }

  .transcript {
    display: grid;
    flex: 1;
    align-content: start;
    gap: 0.75rem;
    min-height: 12rem;
    max-height: 32rem;
    margin: 0;
    padding: 0;
    overflow-y: auto;
    list-style: none;
  }

  .transcript li {
    padding: 0.8rem 0.9rem;
    border-radius: 0.85rem;
    background: var(--page-background);
  }

  .transcript li.user {
    background: color-mix(in srgb, var(--accent-color) 12%, transparent);
  }

  .transcript li[data-role='system'] {
    color: var(--muted-text-color);
    font-style: italic;
  }

  .transcript .empty-transcript {
    color: var(--muted-text-color);
    background: transparent;
  }

  .message-role {
    display: block;
    margin-bottom: 0.3rem;
    color: var(--muted-text-color);
    font-size: 0.75rem;
    font-weight: 800;
    letter-spacing: 0.04em;
    text-transform: uppercase;
  }

  .transcript p {
    margin: 0;
    line-height: 1.55;
    overflow-wrap: anywhere;
    white-space: pre-wrap;
  }

  .composer {
    display: grid;
    gap: 0.75rem;
    margin-top: auto;
    padding-top: 1rem;
    border-top: 1px solid var(--border-color);
  }

  .composer textarea {
    width: 100%;
    min-height: 6rem;
    resize: vertical;
    padding: 0.8rem;
    border: 1px solid var(--border-color);
    border-radius: 0.75rem;
    background: var(--page-background);
    color: inherit;
    font: inherit;
    line-height: 1.5;
  }

  .composer textarea:focus-visible,
  .conversation-list button:focus-visible {
    outline: 3px solid var(--focus-color);
    outline-offset: 3px;
  }

  .activity-details {
    color: var(--muted-text-color);
  }

  .activity-details summary {
    font-weight: 700;
    cursor: pointer;
  }

  .visually-hidden {
    position: absolute;
    width: 1px;
    height: 1px;
    padding: 0;
    margin: -1px;
    overflow: hidden;
    clip: rect(0, 0, 0, 0);
    white-space: nowrap;
    border: 0;
  }

  @media (min-width: 56rem) {
    .remote-grid {
      grid-template-columns: minmax(14rem, 20rem) minmax(0, 1fr);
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