<script lang="ts">
  import { goto } from '$app/navigation';
  import { page } from '$app/state';
  import { useMachine } from '@xstate/svelte';
  import { getContext, untrack } from 'svelte';
  import ActionButton from '#lib/shared-components/atoms/ActionButton.svelte';
  import {
    conversationContextText,
    liveConversationContextKey,
    unlockSharedAudioContext,
    type LiveConversationCoordinatorController
  } from '../../../_components/LiveConversationMachine.js';
  import {
    continuationContextStorageKey,
    continuationConversationIDStorageKey,
    conversationHistoryMachine
  } from '../ConversationHistoryMachine.js';
  import {
    conversationStorageContextKey,
    type ConversationStorageController
  } from '../../../_components/ConversationStorageMachine.js';
  import type { PageProps } from './$types';

  let { data }: PageProps = $props();

  const storage =
    getContext<ConversationStorageController>(
      conversationStorageContextKey
    );
  const conversationId = $derived(page.params.conversationId);
  const { snapshot, send } = useMachine(conversationHistoryMachine, {
    input: untrack(() => ({
      userId: data.user.id,
      conversationId: page.params.conversationId,
      storageActor: storage.actor
    }))
  });
  const conversation = $derived($snapshot.context.selected);
  const errorMessage = $derived($snapshot.context.errorMessage);
  const liveConversation = getContext<
    LiveConversationCoordinatorController | undefined
  >(liveConversationContextKey);

  function continueConversation() {
    if (!conversation) return;
    unlockSharedAudioContext();
    liveConversation?.actor.send({
      type: 'continue',
      conversationID: conversation.id,
      context: conversationContextText(conversation)
    });
    sessionStorage.setItem(
      continuationContextStorageKey,
      conversationContextText(conversation)
    );
    sessionStorage.setItem(
      continuationConversationIDStorageKey,
      conversation.id
    );
    void goto('/live');
  }
</script>

<svelte:head>
  <title>Agent Please · Conversation</title>
</svelte:head>

<section class="conversation-page" aria-labelledby="conversation-heading">
  <a class="back-link" href="/conversations">← All conversations</a>

  {#if errorMessage}
    <p class="error-message" role="alert">{errorMessage}</p>
  {/if}

  {#if $snapshot.matches('loading') || $snapshot.matches('loadingDetail')}
    <p class="status-message">Loading conversation…</p>
  {:else if ($snapshot.matches('detail') || $snapshot.matches('deleting')) && conversation}
    <header class="conversation-header">
      <p class="eyebrow">Conversation</p>
      <h1 id="conversation-heading">{conversation.title}</h1>
      <p>
        {new Date(conversation.createdAt).toLocaleString()} ·
        {conversation.messageCount} messages
      </p>
    </header>

    <ol class="transcript">
      {#each conversation.messages as message (message.id)}
        <li class:user={message.role === 'user'}>
          <span class="message-role">
            {message.role === 'user' ? 'You' : 'Agent P'}
          </span>
          <span>{message.text}</span>
        </li>
      {/each}
    </ol>

    <div class="actions">
      <ActionButton
        text="Continue"
        icon="play"
        label="Continue conversation"
        variant="primary"
        onclick={continueConversation}
      />
      <ActionButton
        text="Delete"
        icon="trash"
        label="Delete conversation"
        variant="danger"
        onclick={() => {
          if (confirm('Delete this conversation from this device?')) {
            send({ type: 'delete', conversationId: conversation.id });
            void goto('/conversations');
          }
        }}
      />
    </div>
  {:else if $snapshot.matches('missing')}
    <p class="status-message">This conversation could not be found.</p>
  {/if}
</section>

<style>
  .conversation-page {
    display: flex;
    flex-direction: column;
    gap: 1.25rem;
    max-width: 52rem;
    height: calc(100dvh - 8rem);
    min-height: 28rem;
  }

  .back-link {
    justify-self: start;
    color: var(--muted-text-color);
    font-weight: 700;
    text-decoration: none;
  }

  .conversation-header {
    display: grid;
    gap: 0.5rem;
  }

  .eyebrow {
    margin: 0;
    color: var(--accent-color);
    font-size: 0.75rem;
    font-weight: 800;
    letter-spacing: 0.08em;
    text-transform: uppercase;
  }

  h1,
  p {
    margin: 0;
  }

  h1 {
    font-size: clamp(1.75rem, 4vw, 2.5rem);
  }

  .conversation-header p:last-child,
  .status-message {
    color: var(--muted-text-color);
    line-height: 1.6;
  }

  .transcript {
    display: grid;
    flex: 1;
    align-content: start;
    gap: 0.75rem;
    min-height: 0;
    margin: 0;
    padding: 0 0.25rem 0.75rem;
    overflow-y: auto;
    list-style: none;
  }

  .transcript li {
    display: grid;
    gap: 0.25rem;
    padding: 0.875rem 1rem;
    border-radius: 0.875rem;
    background: var(--page-background);
    line-height: 1.5;
  }

  .transcript li.user {
    border: 1px solid var(--border-color);
  }

  .message-role {
    color: var(--muted-text-color);
    font-size: 0.75rem;
    font-weight: 800;
  }

  .actions {
    display: flex;
    flex-shrink: 0;
    flex-wrap: wrap;
    gap: 0.75rem;
    padding-top: 0.875rem;
    border-top: 1px solid var(--border-color);
    background: var(--page-background);
  }

  .error-message {
    margin: 0;
    padding: 0.875rem 1rem;
    border-radius: 0.75rem;
    background: var(--error-background);
    color: var(--error-color);
  }
</style>