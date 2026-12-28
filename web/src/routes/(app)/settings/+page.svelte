<script lang="ts">
  import { afterNavigate, goto, invalidateAll } from '$app/navigation';
  import { page } from '$app/state';
  import { useMachine, useSelector } from '@xstate/svelte';
  import { getContext, untrack } from 'svelte';
  import { agentPArt } from '#lib/agentPArt.js';
  import type { PageProps } from './$types';
  import { accountSettingsMachine } from './AccountSettingsMachine.js';
  import { homeSessionMachine } from '#lib/HomeSessionMachine.js';
  import {
    conversationStorageContextKey,
    type ConversationStorageController
  } from '#lib/ConversationStorageMachine.js';
  import { conversationHandoffMachine } from './ConversationHandoffMachine.js';

  let { data }: PageProps = $props();
  afterNavigate(() => {
    window.scrollTo(0, 0);
  });
  const settingsSections = [
    'account',
    'conversations',
    'devices',
    'support',
    'danger'
  ] as const;
  const requestedSection = $derived.by(() => {
    const requested = page.url.searchParams.get('section');
    return settingsSections.find((section) => section === requested);
  });
  const { snapshot: sessionSnapshot, send: sendSession } = useMachine(homeSessionMachine, {
    input: untrack(() => ({ user: data.user }))
  });

  $effect(() => {
    if ($sessionSnapshot.matches('signedOut')) {
      void goto('/login', { invalidateAll: true, replaceState: true });
    }
  });

  const storage =
    getContext<ConversationStorageController>(
      conversationStorageContextKey
    );
  const storageSnapshot = useSelector(storage.actor, (state) => state);
  const {
    snapshot: handoffSnapshot,
    send: sendHandoff
  } = useMachine(conversationHandoffMachine, {
    input: untrack(() => ({ storageActor: storage.actor }))
  });
  const { snapshot, send } = useMachine(accountSettingsMachine, {
    input: untrack(() => ({
      user: data.user,
      storageActor: storage.actor
    }))
  });
  let accountName = $state(untrack(() => data.user.name));
  const isSaving = $derived(
    $snapshot.matches('saving') || $snapshot.matches('notifyingProvider')
  );
  const errorMessage = $derived($snapshot.context.errorMessage);
  const isSaved = $derived($snapshot.matches('saved'));
  const isDeleting = $derived($snapshot.matches('deleting'));
  const deletionErrorMessage = $derived(
    $snapshot.context.deletionErrorMessage
  );
  const localDataCleanupFailed = $derived(
    $snapshot.context.localDataCleanupFailed
  );
  const activeSection = $derived(
    $snapshot.matches('deleted')
      ? 'account'
      : requestedSection ?? 'account'
  );
  const showsSection = $derived(requestedSection !== undefined || $snapshot.matches('deleted'));

  $effect(() => {
    if ($snapshot.matches('saved')) {
      accountName = $snapshot.context.user.name;
      void invalidateAll();
    }
  });
</script>

<svelte:head>
  <title>Agent Please · Settings</title>
</svelte:head>

<section class="settings-page" aria-labelledby="settings-heading">
  <header class="settings-page-header">
    <p class="eyebrow">Agent Please</p>
    <h1 id="settings-heading">Settings</h1>
    <p>Manage your account, conversations, devices, and privacy.</p>
  </header>

  <div class="settings-layout" class:section-open={showsSection}>
    <nav class="settings-nav" aria-label="Settings sections">
      <a
        href="?section=account"
        aria-current={activeSection === 'account' ? 'page' : undefined}
      >Account</a>
      <a
        href="?section=conversations"
        aria-current={activeSection === 'conversations' ? 'page' : undefined}
      >Conversations and files</a>
      <a
        href="?section=devices"
        aria-current={activeSection === 'devices' ? 'page' : undefined}
      >Devices and session</a>
      <a
        href="?section=support"
        aria-current={activeSection === 'support' ? 'page' : undefined}
      >Support and legal</a>
      {#if !$snapshot.matches('deleted')}
        <a
          href="?section=danger"
          class="danger-nav-link"
          aria-current={activeSection === 'danger' ? 'page' : undefined}
        >Danger zone</a>
      {/if}
    </nav>

    <div class="settings-content">
      {#if !$snapshot.matches('deleted')}
        <a class="settings-back" href="/settings">Back to Settings</a>
      {/if}
      {#if activeSection === 'account'}
  <section class="settings-group" aria-labelledby="account-group-heading">
    <div class="settings-group-header">
      <h2 id="account-group-heading">Account</h2>
      <p>Your identity, credits, and account lifecycle.</p>
    </div>
  <div class="settings-hero">
    <div class="settings-copy">
      <p class="eyebrow">Account</p>
      <h3 class="settings-hero-title">Passkey account details</h3>
      <p>
        Set one account name used as both the WebAuthn user.name and displayName
        when you add a passkey. Supported passkey providers may also update the
        sign-in label for your existing passkeys. This changes account-wide
        metadata, not a provider-specific passkey title.
      </p>
    </div>
    <img
      class="settings-art"
      src={agentPArt.accountSettings.src}
      width="192"
      height="192"
      alt={agentPArt.accountSettings.alt}
    />
  </div>

  {#if !$snapshot.matches('deleted')}
    <form
      class="settings-form"
      onsubmit={(event) => {
        event.preventDefault();
        send({ type: 'save.requested', accountName });
      }}
    >
    <label>
      <span>Account name <code>user.name + user.displayName</code></span>
      <input
        bind:value={accountName}
        name="accountName"
        autocomplete="username"
        maxlength="200"
        required
        disabled={isSaving}
      />
      <small>
        One friendly name for this account. It is used as both the WebAuthn
        user.name and displayName and does not need to be unique.
      </small>
    </label>

    {#if errorMessage}
      <p class="error-message" role="alert">{errorMessage}</p>
    {/if}
    {#if isSaved}
      <p class="success-message" role="status">
        Account details saved. Your passkey provider may apply the updated
        sign-in name where supported.
      </p>
    {/if}

    <button class="primary-button" type="submit" disabled={isSaving}>
      {isSaving ? 'Saving…' : 'Save account details'}
    </button>
    </form>
  {/if}

  {#if $snapshot.matches('deleted')}
    <section class="settings-form" aria-live="polite">
      <h3>Account deleted</h3>
      <p>
        Your account and server-side data have been deleted, and this device
        has been signed out.
      </p>
      {#if localDataCleanupFailed}
        <p class="error-message" role="alert">
          Local conversation history could not be removed automatically.
          Clear this site's storage in your browser settings.
        </p>
      {/if}
      <a class="primary-link" href="/">Return to sign in</a>
    </section>
  {/if}

    <section class="legal-links" aria-labelledby="billing-heading">
      <h3 id="billing-heading">Credits and billing</h3>
      <a href="/billing">View balance and usage</a>
    </section>
  </section>
      {/if}

      {#if activeSection === 'conversations'}
  <section class="settings-group" aria-labelledby="conversations-group-heading">
    <div class="settings-group-header">
      <h2 id="conversations-group-heading">Conversations and files</h2>
      <p>Choose where Agent Please stores your work and move it between devices.</p>
    </div>

  <section class="settings-form" aria-labelledby="storage-heading">
    <h3 id="storage-heading">Conversation storage</h3>

    {#if $storageSnapshot.matches('restoring')}
      <p>Checking storage…</p>
    {:else if $storageSnapshot.matches('managed')}
      <p>
        Conversations are stored in this browser’s managed storage. No folder
        permission is needed. Choose a working folder when you want persistent,
        inspectable conversation and project files on this device.
      </p>
      <button
        class="primary-button"
        type="button"
        onclick={() =>
          storage.actor.send({
            type: 'workingDirectory.selectionRequested'
          })}
      >
        Choose working folder
      </button>
    {:else if $storageSnapshot.matches('choosingWorkingDirectory')}
      <p>Choose a folder for Agent Please conversations.</p>
    {:else if $storageSnapshot.matches('migratingToWorkingDirectory')}
      <p>Moving conversations into the working folder…</p>
    {:else if $storageSnapshot.matches('workingDirectory')}
      <p>
        Conversations are stored in
        <strong>
          {$storageSnapshot.context.location.kind === 'workingDirectory'
            ? $storageSnapshot.context.location.name
            : 'your working folder'}
        </strong>.
        {#if $storageSnapshot.context.migratedConversationCount > 0}
          Moved {$storageSnapshot.context.migratedConversationCount}
          conversation{$storageSnapshot.context.migratedConversationCount === 1
            ? ''
            : 's'} into this folder.
        {/if}
      </p>
      <button
        class="secondary-button"
        type="button"
        onclick={() =>
          storage.actor.send({
            type: 'workingDirectory.useManagedRequested'
          })}
      >
        Move back to managed storage
      </button>
    {:else if $storageSnapshot.matches('migratingToManaged')}
      <p>Moving conversations back to managed browser storage…</p>
    {:else if $storageSnapshot.matches('requestingPermission')}
      <p>Requesting access to the working folder…</p>
    {:else if $storageSnapshot.matches('resettingManaged')}
      <p>Switching to managed browser storage…</p>
    {:else if $storageSnapshot.matches('permissionRequired') || $storageSnapshot.matches('confirmingManagedReset')}
      <p>
        Agent Please needs access to your working folder again. Reconnect it to
        continue using the conversations stored there.
      </p>
      {#if $storageSnapshot.context.pendingWorkingDirectory}
        <button
          class="primary-button"
          type="button"
          onclick={() =>
            storage.actor.send({
              type: 'workingDirectory.permissionRequested'
            })}
        >
          Reconnect working folder
        </button>
      {/if}
      <button
        class="secondary-button"
        type="button"
        onclick={() =>
          storage.actor.send({
            type: 'workingDirectory.useManagedRequested'
          })}
      >
        Use managed storage instead
      </button>
      {#if $storageSnapshot.matches('confirmingManagedReset')}
        <p>
          This switches to managed storage without importing the conversations
          in the working folder. The folder itself is not deleted.
        </p>
        <div class="danger-actions">
          <button
            class="danger-button"
            type="button"
            onclick={() =>
              storage.actor.send({
                type: 'workingDirectory.resetConfirmed'
              })}
          >
            Switch without importing
          </button>
          <button
            class="secondary-button"
            type="button"
            onclick={() =>
              storage.actor.send({
                type: 'workingDirectory.resetCancelled'
              })}
          >
            Cancel
          </button>
        </div>
      {/if}
    {/if}

    {#if $storageSnapshot.context.errorMessage}
      <p class="error-message" role="alert">
        {$storageSnapshot.context.errorMessage}
      </p>
    {/if}
  </section>

  <section class="settings-form" aria-labelledby="handoff-heading">
    <h3 id="handoff-heading">Move conversations to another device</h3>
    <p>
      Export a versioned handoff file, then import it on the other device.
      This transfers the conversation history; it does not keep devices
      continuously synchronized.
    </p>
    <div class="danger-actions">
      <button
        class="primary-button"
        type="button"
        disabled={$handoffSnapshot.matches('exporting')}
        onclick={() => sendHandoff({ type: 'handoff.exportRequested' })}
      >
        Export conversations
      </button>
      <label class="secondary-button">
        Import handoff file
        <input
          type="file"
          accept="application/json"
          onchange={(event) => {
            const file = event.currentTarget.files?.[0];
            if (!file) return;
            void file.text().then((json) => {
              sendHandoff({ type: 'handoff.importRequested', json });
            });
          }}
        />
      </label>
    </div>
    {#if $handoffSnapshot.matches('exported') && $handoffSnapshot.context.exported}
      <button
        class="secondary-button"
        type="button"
        onclick={() => {
          const packageData = $handoffSnapshot.context.exported;
          const blob = new Blob([JSON.stringify(packageData, null, 2)], {
            type: 'application/json'
          });
          const url = URL.createObjectURL(blob);
          const anchor = document.createElement('a');
          anchor.href = url;
          anchor.download = 'agent-please-handoff.json';
          anchor.click();
          URL.revokeObjectURL(url);
        }}
      >
        Download handoff file
      </button>
    {/if}
    {#if $handoffSnapshot.matches('imported')}
      <p class="success-message" role="status">
        Imported {$handoffSnapshot.context.importedConversationCount}
        conversation{$handoffSnapshot.context.importedConversationCount === 1
          ? ''
          : 's'}.
      </p>
    {/if}
    {#if $handoffSnapshot.context.errorMessage}
      <p class="error-message" role="alert">
        {$handoffSnapshot.context.errorMessage}
      </p>
    {/if}
  </section>
  </section>
      {/if}

      {#if activeSection === 'devices'}
  <section class="settings-group" aria-labelledby="devices-group-heading">
    <div class="settings-group-header">
      <h2 id="devices-group-heading">Devices and session</h2>
      <p>Link another device or end this browser session.</p>
    </div>

    <section class="settings-form" aria-labelledby="session-heading">
      <h3 id="session-heading">Session</h3>
      <a class="secondary-button" href="/link-device">Link a device</a>
      <button
        class="secondary-button"
        type="button"
        disabled={$sessionSnapshot.matches('signingOut')}
        onclick={() => sendSession({ type: 'signout.requested' })}
      >{$sessionSnapshot.matches('signingOut') ? 'Signing out…' : 'Sign out'}</button>
      {#if $sessionSnapshot.context.errorMessage}
        <p role="alert">{$sessionSnapshot.context.errorMessage}</p>
      {/if}
    </section>
  </section>
      {/if}

      {#if activeSection === 'support'}
  <section class="settings-group" aria-labelledby="support-group-heading">
    <div class="settings-group-header">
      <h2 id="support-group-heading">Support and legal</h2>
      <p>Policies, account-deletion instructions, and ways to get help.</p>
    </div>

    <section class="legal-links" aria-labelledby="legal-heading">
      <h3 id="legal-heading">Privacy and legal</h3>
      <a href="/privacy">Privacy policy</a>
      <a href="/terms">Terms of service</a>
      <a href="/account-deletion">Account deletion instructions</a>
      <a href="/support">Support</a>
    </section>
  </section>
      {/if}

      {#if !$snapshot.matches('deleted') && activeSection === 'danger'}
    <section class="settings-group" aria-labelledby="danger-group-heading">
      <div class="settings-group-header">
        <h2 id="danger-group-heading">Danger zone</h2>
        <p>Permanent account actions.</p>
      </div>
      <section class="danger-zone" aria-labelledby="delete-heading">
        <h3 id="delete-heading">Delete account</h3>
        <p>
          Permanently delete your passkey account, sessions, device links,
          and server-side data. This cannot be undone.
        </p>
        {#if deletionErrorMessage}
          <p class="error-message" role="alert">
            {deletionErrorMessage}
          </p>
        {/if}
        {#if $snapshot.matches('confirmingDeletion')}
          <p><strong>Are you sure?</strong></p>
          <div class="danger-actions">
            <button
              class="danger-button"
              type="button"
              disabled={isDeleting}
              onclick={() => send({ type: 'delete.confirmed' })}
            >
              {isDeleting ? 'Deleting…' : 'Yes, delete my account'}
            </button>
            <button
              class="secondary-button"
              type="button"
              onclick={() => send({ type: 'delete.cancelled' })}
            >
              Cancel
            </button>
          </div>
        {:else}
          <button
            class="danger-button"
            type="button"
            disabled={isSaving}
            onclick={() => send({ type: 'delete.requested' })}
          >
            Delete account
          </button>
        {/if}
      </section>
    </section>
      {/if}
    </div>
  </div>
</section>

<style>
  .settings-page {
    display: grid;
    gap: 2rem;
    max-width: 72rem;
  }

  .settings-page-header {
    display: grid;
    gap: 0.5rem;
  }

  .settings-page-header p:last-child {
    margin: 0;
    color: var(--muted-text-color);
    line-height: 1.6;
  }

  .settings-layout {
    display: grid;
    gap: 1.5rem;
  }

  .settings-nav {
    display: grid;
    gap: 0.5rem;
  }

  .settings-nav a {
    padding: 0.7rem 0.9rem;
    border: 1px solid var(--border-color);
    border-radius: 0.75rem;
    color: var(--text-color);
    font-weight: 700;
    text-decoration: none;
  }

  .settings-nav a[aria-current='page'] {
    border-color: var(--accent-color);
    background: var(--accent-color);
    color: var(--accent-text-color);
  }

  .settings-nav .danger-nav-link {
    color: var(--error-color);
  }

  .settings-nav .danger-nav-link[aria-current='page'] {
    border-color: var(--error-color);
    background: var(--error-color);
    color: var(--page-background);
  }

  .settings-content {
    min-width: 0;
  }

  .settings-back {
    display: none;
  }

  @media (width < 48rem) {
    .settings-layout:not(.section-open) .settings-content,
    .section-open .settings-nav {
      display: none;
    }

    .settings-nav a[aria-current='page'] {
      border-color: var(--border-color);
      background: transparent;
      color: var(--text-color);
    }

    .settings-back {
      display: inline-block;
      margin-bottom: 1rem;
      color: var(--accent-color);
    }
  }

  @media (min-width: 48rem) {
    .settings-layout {
      grid-template-columns: 15rem minmax(0, 1fr);
      align-items: start;
    }

    .settings-nav {
      position: sticky;
      top: 1rem;
    }
  }

  .settings-group {
    display: grid;
    gap: 1rem;
  }

  .settings-group-header {
    display: grid;
    gap: 0.25rem;
  }

  .settings-group-header h2,
  .settings-group-header p {
    margin: 0;
  }

  .settings-group-header h2 {
    font-size: 1.35rem;
  }

  .settings-group-header p {
    color: var(--muted-text-color);
    line-height: 1.5;
  }

  .settings-hero {
    display: grid;
    gap: 1.25rem;
    align-items: center;
  }

  .settings-hero-title {
    margin: 0;
    font-size: clamp(1.5rem, 3vw, 2rem);
  }

  .settings-copy {
    display: grid;
    gap: 0.75rem;
  }

  .settings-art {
    width: min(12rem, 55vw);
    height: auto;
    justify-self: start;
  }

  @media (min-width: 48rem) {
    .settings-hero {
      grid-template-columns: minmax(0, 1fr) 12rem;
    }
  }

  .eyebrow {
    margin: 0;
    color: var(--accent-color);
    font-size: 0.75rem;
    font-weight: 800;
    letter-spacing: 0.08em;
    text-transform: uppercase;
  }

  h1 {
    margin: 0;
    font-size: clamp(2rem, 4vw, 3rem);
  }

  .settings-copy p:last-child {
    margin: 0;
    color: var(--muted-text-color);
    line-height: 1.6;
  }

  .settings-form {
    display: grid;
    gap: 1.25rem;
    padding: 1.5rem;
    border: 1px solid var(--border-color);
    border-radius: 1.25rem;
    background: var(--card-background);
  }

  label {
    display: grid;
    gap: 0.5rem;
    font-weight: 700;
  }

  label span {
    display: flex;
    flex-wrap: wrap;
    gap: 0.5rem;
    align-items: baseline;
    justify-content: space-between;
  }

  code {
    color: var(--muted-text-color);
    font-size: 0.8125rem;
    font-weight: 500;
  }

  input {
    width: 100%;
    padding: 0.8rem 0.9rem;
    border: 1px solid var(--border-color);
    border-radius: 0.75rem;
    background: var(--page-background);
    color: var(--text-color);
    font: inherit;
  }

  input:focus-visible,
  .primary-button:focus-visible {
    outline: 3px solid var(--focus-color);
    outline-offset: 3px;
  }

  small {
    color: var(--muted-text-color);
    font-weight: 500;
    line-height: 1.5;
  }

  .primary-button {
    justify-self: start;
    padding: 0.75rem 1rem;
    border: 0;
    border-radius: 999px;
    background: var(--accent-color);
    color: var(--accent-text-color);
    font: inherit;
    font-weight: 800;
    cursor: pointer;
  }

  .primary-button:disabled {
    cursor: progress;
    opacity: 0.7;
  }

  .legal-links {
    display: flex;
    flex-wrap: wrap;
    gap: 0.75rem 1.25rem;
    align-items: center;
    padding: 1.25rem 1.5rem;
    border: 1px solid var(--border-color);
    border-radius: 1.25rem;
    background: var(--card-background);
  }

  .legal-links h3 {
    width: 100%;
    margin: 0 0 0.25rem;
    font-size: 1.1rem;
  }

  .legal-links a {
    color: var(--accent-color);
    font-weight: 700;
    text-underline-offset: 0.2em;
  }

  .danger-zone {
    display: grid;
    gap: 0.9rem;
    padding: 1.5rem;
    border: 1px solid var(--error-color);
    border-radius: 1.25rem;
    background: var(--card-background);
  }

  .danger-zone h3,
  .danger-zone p {
    margin: 0;
  }

  .danger-zone p {
    color: var(--muted-text-color);
    line-height: 1.5;
  }

  .danger-actions {
    display: flex;
    flex-wrap: wrap;
    gap: 0.75rem;
  }

  .danger-button,
  .secondary-button,
  .primary-link {
    justify-self: start;
    padding: 0.75rem 1rem;
    border-radius: 999px;
    font: inherit;
    font-weight: 800;
    text-decoration: none;
    cursor: pointer;
  }

  .danger-button {
    border: 0;
    background: var(--error-color);
    color: var(--page-background);
  }

  .secondary-button {
    border: 1px solid var(--border-color);
    background: transparent;
    color: var(--text-color);
  }

  .primary-link {
    background: var(--accent-color);
    color: var(--accent-text-color);
  }

  .danger-button:disabled,
  .secondary-button:disabled {
    cursor: progress;
    opacity: 0.7;
  }

  .error-message,
  .success-message {
    margin: 0;
    padding: 0.75rem 0.9rem;
    border-radius: 0.75rem;
    line-height: 1.5;
  }

  .error-message {
    background: var(--error-background);
    color: var(--error-color);
  }

  .success-message {
    background: color-mix(in srgb, var(--accent-color) 14%, transparent);
    color: var(--text-color);
  }
</style>