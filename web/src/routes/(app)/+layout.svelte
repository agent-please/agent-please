<script lang="ts">
  import { page } from '$app/state';
  import { getContext, setContext, untrack } from 'svelte';
  import { useActorRef, useSelector } from '@xstate/svelte';
  import { waitFor } from 'xstate';
  import { Mic, MicOff } from '@lucide/svelte';
  import AppShell from '#lib/shared-components/organisms/AppShell.svelte';
  import {
    createBrowserLiveConversationPorts,
    liveConversationContextKey,
    liveConversationCoordinatorMachine,
    type LiveToolResponse
  } from '#lib/LiveConversationMachine.js';
  import {
    conversationStorageContextKey,
    type ConversationStorageController
  } from '#lib/ConversationStorageMachine.js';
  import {
    folderSharingContextKey,
    folderSharingMachine
  } from '#lib/FolderSharingMachine.js';
  import type { LayoutProps } from './$types';

  let { data, children }: LayoutProps = $props();

  const storage =
    getContext<ConversationStorageController>(
      conversationStorageContextKey
    );
  const folderSharingActor = useActorRef(folderSharingMachine, {
    input: {
      onFolderShared: (shareIdentifier) => {
        liveConversationActor.send({ type: 'folder.shared', shareIdentifier });
      },
      onToolResponse: (response: LiveToolResponse) => {
        liveConversationActor.send({
          type: 'tool.response.submitted',
          response
        });
      }
    }
  });
  setContext(folderSharingContextKey, {
    actor: folderSharingActor
  });
  const liveConversationPorts = createBrowserLiveConversationPorts({
    saveConversation: async (record) => {
      let storageSnapshot = storage.actor.getSnapshot();
      if (storageSnapshot.matches('restoring')) {
        storageSnapshot = await waitFor(
          storage.actor,
          (snapshot) => !snapshot.matches('restoring')
        );
      }
      const store = storageSnapshot.context.activeStore;
      if (!store) {
        throw new Error(
          'Reconnect the working folder in Settings to save conversations.'
        );
      }
      await store.save(record);
    }
  });
  const liveConversationActor = useActorRef(
    liveConversationCoordinatorMachine,
    {
      input: untrack(() => ({
        userId: data.user.id,
        ports: liveConversationPorts
      }))
    }
  );
  liveConversationActor.subscribe((snapshot) => {
    if (snapshot.matches('idle')) {
      folderSharingActor.send({ type: 'conversation.ended' });
    }
  });
  setContext(liveConversationContextKey, {
    actor: liveConversationActor,
    snapshot: useSelector(liveConversationActor, (snapshot) => snapshot)
  });
  const liveSnapshot = useSelector(
    liveConversationActor,
    (snapshot) => snapshot.context.liveSnapshot
  );
  const showGlobalMute = $derived.by(() => {
    const snapshot = $liveSnapshot;
    if (!snapshot || page.url.pathname === '/live') return false;
    switch (snapshot.value) {
      case 'requestingPermission':
      case 'creatingSession':
      case 'connecting':
      case 'listening':
      case 'thinking':
      case 'speaking':
      case 'reconnecting':
        return true;
      default:
        return false;
    }
  });
  const isMuted = $derived($liveSnapshot?.context.muted === true);

  function toggleGlobalMute() {
    liveConversationActor
      .getSnapshot()
      .context.actor?.send({ type: 'conversation.muteToggled' });
  }
</script>

<AppShell user={data.user}>
  {@render children()}
</AppShell>

{#if showGlobalMute}
  <button
    class="global-mute"
    type="button"
    aria-label={isMuted ? 'Unmute microphone' : 'Mute microphone'}
    onclick={toggleGlobalMute}
  >
    {#if isMuted}
      <MicOff size={20} aria-hidden="true" />
    {:else}
      <Mic size={20} aria-hidden="true" />
    {/if}
    <span>{isMuted ? 'Unmute' : 'Mute'}</span>
  </button>
{/if}

<style>
  .global-mute {
    position: fixed;
    right: 1rem;
    bottom: calc(1rem + env(safe-area-inset-bottom));
    z-index: 50;
    display: inline-flex;
    gap: 0.5rem;
    align-items: center;
    min-height: 3rem;
    padding: 0.75rem 1rem;
    border: 1px solid var(--border-color);
    border-radius: 999px;
    background: var(--card-background);
    color: var(--text-color);
    box-shadow: 0 0.5rem 1.5rem rgb(0 0 0 / 18%);
    font: inherit;
    font-weight: 700;
    cursor: pointer;
  }

  .global-mute:focus-visible {
    outline: 3px solid var(--accent-color);
    outline-offset: 3px;
  }
</style>
