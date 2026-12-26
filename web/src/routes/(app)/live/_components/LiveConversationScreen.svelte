<script lang="ts">
  import {
    useActorRef,
    useMachine,
    useSelector
  } from '@xstate/svelte';
  import { getContext, tick, untrack } from 'svelte';
  import { derived, get } from 'svelte/store';
  import type { SnapshotFrom } from 'xstate';
  import ActionButton from '#lib/shared-components/atoms/ActionButton.svelte';
  import AgentPFace from '#lib/shared-components/atoms/AgentPFace.svelte';
  import {
    browserLiveConversationPorts,
    conversationRecordFromContext,
    liveConversationContextKey,
    liveConversationMachine,
    unlockSharedAudioContext,
    type LiveConversationCoordinatorController,
    type LiveConversationEvent,
    type LiveConversationPorts
  } from '#lib/LiveConversationMachine.js';
  import { FEEDBACK_TOOL_NAME } from '#lib/feedbackTool.js';
  import { feedbackMachine } from './FeedbackMachine.js';
  import FeedbackDialog from './FeedbackDialog.svelte';
  import {
    folderSharingContextKey,
    folderSharingMachine,
    type FolderSharingController
  } from '#lib/FolderSharingMachine.js';
  import { isFileToolName } from '#lib/fileTools.js';
  import { artifactSavingMachine } from './ArtifactSavingMachine.js';
  import { conversationStorageContextKey, type ConversationStorageController } from '#lib/ConversationStorageMachine.js';

  type LiveConversationScreenProps = {
    userId: string;
    initialContext?: string;
    continuationConversationID?: string;
    initialSnapshot?: SnapshotFrom<typeof liveConversationMachine>;
    interactive?: boolean;
    ports?: LiveConversationPorts;
    folderSharingController?: FolderSharingController;
  };

  let {
    userId,
    initialContext = '',
    continuationConversationID = '',
    initialSnapshot,
    interactive = true,
    ports = browserLiveConversationPorts,
    folderSharingController
  }: LiveConversationScreenProps = $props();

  const contextFolderSharing =
    getContext<FolderSharingController | undefined>(
      folderSharingContextKey
    );
  const localFolderSharing = useActorRef(folderSharingMachine, {
    input: {
      onFolderShared: (shareIdentifier) => {
        send({ type: 'folder.shared', shareIdentifier });
      },
      onToolResponse: (response) => {
        $snapshot.context.conversationActor?.send({
          type: 'sendToolResponse',
          response
        });
      }
    }
  });
  const folderSharing = $derived(
    folderSharingController?.actor ??
      contextFolderSharing?.actor ??
      localFolderSharing
  );
  const folderSharingSnapshot = $derived(
    useSelector(
      folderSharingController?.actor ??
        contextFolderSharing?.actor ??
        localFolderSharing,
      (state) => state
    )
  );
  const sharedFolders = $derived(
    $folderSharingSnapshot.context.grants.map((grant) => ({
      id: grant.id,
      name: grant.name
    }))
  );

  const providedConversation =
    getContext<LiveConversationCoordinatorController | undefined>(
      liveConversationContextKey
    );
  const fallbackActor = useActorRef(liveConversationMachine, {
    input: untrack(() => ({ userId, ports, initialContext })),
    snapshot: untrack(() => initialSnapshot)
  });
  const fallbackSnapshot = useSelector(
    fallbackActor,
    (state) => state
  );
  const idleSnapshot = fallbackActor.getSnapshot();
  const snapshot = providedConversation
    ? derived(
        providedConversation.snapshot,
        (coordinatorSnapshot) =>
          coordinatorSnapshot.context.liveSnapshot ?? idleSnapshot
      )
    : fallbackSnapshot;
  const send = (event: LiveConversationEvent) => {
    if (providedConversation) {
      const actor = get(providedConversation.snapshot).context.actor;
      actor?.send(event);
    } else {
      fallbackActor.send(event);
    }
  };
  let startContext = $state(untrack(() => initialContext));
  const storage = getContext<ConversationStorageController | undefined>(conversationStorageContextKey);
  const supportsWorkingFolder = typeof Reflect.get(globalThis, 'showDirectoryPicker') === 'function';
  const { snapshot: artifactSnapshot, send: sendArtifact } = useMachine(artifactSavingMachine, {
    input: {
      storage: storage?.actor,
      respond: (response) => send({ type: 'tool.responseSubmitted', response })
    }
  });

  $effect(() => {
    if ($snapshot.matches('ended') || $snapshot.matches('failed') || $snapshot.matches('idle')) {
      sendArtifact({ type: 'ended' });
    }
  });

  function startConversation() {
    unlockSharedAudioContext();
    if ($snapshot.matches('ended')) {
      send({ type: 'conversation.resume' });
      return;
    }
    if (providedConversation) {
      const coordinatorSnapshot = get(
        providedConversation.snapshot
      );
      if (coordinatorSnapshot.context.actor) {
        providedConversation.actor.send({ type: 'open' });
      } else if (continuationConversationID) {
        providedConversation.actor.send({
          type: 'continue',
          conversationID: continuationConversationID,
          context: startContext
        });
      } else {
        providedConversation.actor.send({ type: 'open' });
      }
    } else {
      fallbackActor.send({
        type: 'conversation.start',
        context: startContext || undefined
      });
    }
    startContext = '';
  }

  const {
    snapshot: feedbackSnapshot,
    send: sendFeedback
  } = useMachine(feedbackMachine, {
    input: untrack(() => ({
      userId,
      onToolResponse: (response) => {
        $snapshot.context.conversationActor?.send({
          type: 'sendToolResponse',
          response
        });
      }
    }))
  });

  $effect(() => {
    const call = $snapshot.context.pendingToolCall;
    if (!call) return;
    if (call.name === FEEDBACK_TOOL_NAME) {
      sendFeedback({
        type: 'opened',
        kind:
          typeof call.arguments.kind === 'string'
            ? (call.arguments.kind as 'bug' | 'feature' | 'feedback')
            : 'feedback',
        title:
          typeof call.arguments.title === 'string'
            ? call.arguments.title
            : '',
        description:
          typeof call.arguments.description === 'string'
            ? call.arguments.description
            : '',
        toolCall: {
          name: call.name,
          callId: call.callId,
          contentId: call.contentId,
          arguments: {
            kind:
              call.arguments.kind === 'bug' ||
              call.arguments.kind === 'feature' ||
              call.arguments.kind === 'feedback'
                ? call.arguments.kind
                : 'feedback',
            title:
              typeof call.arguments.title === 'string'
                ? call.arguments.title
                : '',
            description:
              typeof call.arguments.description === 'string'
                ? call.arguments.description
                : ''
          }
        }
      });
    } else if (call.name === 'save_artifact') {
      sendArtifact({ type: 'requested', call, record: conversationRecordFromContext($snapshot.context, $snapshot.context.transcripts) });
    } else if (isFileToolName(call.name)) {
      folderSharing.send({
        type: 'tool.callReceived',
        call: {
          name: call.name,
          callId: call.callId,
          contentId: call.contentId,
          arguments: call.arguments
        }
      });
    } else {
      $snapshot.context.conversationActor?.send({
        type: 'sendToolResponse',
        response: {
          name: call.name,
          callId: call.callId,
          contentId: call.contentId,
          response: {
            status: 'error',
            error: `The ${call.name} tool is not available in the browser app.`
          }
        }
      });
    }
    send({ type: 'tool.callHandled' });
  });

  let transcriptElement = $state<HTMLOListElement>();

  // ! A snapshot-wide effect would reassign srcObject on every transcript
  // update and reload the video. Only attach when the stream identity changes.
  function visualStreamPreview(
    node: HTMLVideoElement,
    stream: MediaStream | null
  ) {
    const attach = (nextStream: MediaStream | null) => {
      if (node.srcObject === nextStream) return;
      node.srcObject = nextStream;
      if (nextStream) {
        void node.play().catch(() => undefined);
      }
    };
    attach(stream);
    return {
      update: attach,
      destroy() {
        node.srcObject = null;
      }
    };
  }

  $effect(() => {
    const transcripts = $snapshot.context.transcripts;
    if (!transcriptElement || transcripts.length === 0) return;
    const lastText = transcripts[transcripts.length - 1]?.text;
    if (lastText === undefined) return;
    void tick().then(() => {
      if (transcriptElement) {
        transcriptElement.scrollTop = transcriptElement.scrollHeight;
      }
    });
  });

</script>

<section
  class="live-conversation"
  aria-labelledby="live-conversation-heading"
  aria-busy={$snapshot.hasTag('busy')}
>
  <h2 id="live-conversation-heading" class="visually-hidden">
    Talk with Agent P
  </h2>

  <div class="conversation-header">
    <AgentPFace speaking={$snapshot.matches('speaking')} size={56} />
    <p
      class="status"
      data-testid="live-conversation-state"
      data-state={$snapshot.value}
      aria-live="polite"
    >
      <span class="status-dot" aria-hidden="true"></span>
      {$snapshot.matches('idle')
        ? 'Ready when you are'
        : $snapshot.matches('requestingPermission')
          ? 'Requesting microphone access…'
          : $snapshot.matches('creatingSession')
            ? 'Choosing a live provider…'
            : $snapshot.matches('connecting')
              ? 'Connecting…'
              : $snapshot.matches('listening')
                ? 'Listening'
                : $snapshot.matches('thinking')
                  ? 'Agent P is thinking…'
                  : $snapshot.matches('speaking')
                    ? 'Agent P is speaking'
                    : $snapshot.matches('reconnecting')
                      ? 'Trying another provider…'
                      : $snapshot.matches('failed')
                        ? 'Conversation unavailable'
                        : 'Conversation ended'}
    </p>
  </div>

  {#if $snapshot.context.error || $snapshot.context.visualError}
    <div class="error-stack">
      {#if $snapshot.context.error}
        <p class="error-message" role="alert">
          {$snapshot.context.error.message}
        </p>
      {/if}
      {#if $snapshot.context.visualError}
        <p class="error-message" role="alert">
          {$snapshot.context.visualError}
        </p>
      {/if}
    </div>
  {/if}

  <div class="conversation-body">
    {#if $snapshot.context.visualStream}
      <video
        class="visual-preview"
        use:visualStreamPreview={$snapshot.context.visualStream}
        autoplay
        playsinline
        muted
        aria-label={$snapshot.context.visualSource === 'screen'
          ? 'Shared screen preview'
          : 'Camera preview'}
      ></video>
    {/if}

    {#if $snapshot.context.transcripts.length > 0}
      <ol
        class="transcript"
        aria-label="Conversation transcript"
        aria-live="polite"
        bind:this={transcriptElement}
      >
        {#each $snapshot.context.transcripts as entry (entry.id)}
          <li class:user={entry.role === 'user'} class:assistant={entry.role === 'assistant'}>
            <span class="transcript-role">
              {entry.role === 'user' ? 'You' : 'Agent P'}
            </span>
            <span class="transcript-text">{entry.text}</span>
          </li>
        {/each}
      </ol>
    {:else}
      <p class="empty-transcript">
        Your conversation will appear here.
      </p>
    {/if}
  </div>

  <div class="conversation-controls">
    {#if $artifactSnapshot.matches('awaitingFolder') && $artifactSnapshot.context.request}
      <section aria-label="Working folder access">
        <p>Choose a working folder to save {$artifactSnapshot.context.request.filename}. Agent Please will also use this folder to store your conversations.</p>
        {#if storage && supportsWorkingFolder}
          <button type="button" onclick={() => sendArtifact({ type: 'chooseFolder' })}>Choose or reconnect folder</button>
        {:else}
          <a download={$artifactSnapshot.context.request.filename} href={`data:text/plain;charset=utf-8,${encodeURIComponent($artifactSnapshot.context.request.content)}`} onclick={() => sendArtifact({ type: 'declined' })}>Download instead</a>
        {/if}
        <button type="button" onclick={() => sendArtifact({ type: 'declined' })}>Not now</button>
      </section>
    {/if}
    {#if $snapshot.matches('idle') || $snapshot.matches('failed') || $snapshot.matches('ended')}
      <div class="controls">
        <ActionButton
          text={$snapshot.matches('failed') ? 'Retry' : $snapshot.matches('ended') ? 'Continue' : 'Start'}
          icon={$snapshot.matches('failed') ? 'refresh' : 'play'}
          label={$snapshot.matches('failed')
            ? 'Try again'
            : $snapshot.matches('ended')
              ? 'Continue conversation'
              : 'Start conversation'}
          variant="primary"
          disabled={!interactive}
          testid="live-start-button"
          onclick={startConversation}
        />
      </div>
    {:else}
      <div class="controls">
        <ActionButton
          text={$snapshot.context.muted ? 'Unmute' : 'Mute'}
          icon={$snapshot.context.muted ? 'mic-off' : 'mic'}
          disabled={!interactive}
          onclick={() => send({ type: 'conversation.muteToggled' })}
        />
        {#if $snapshot.context.provider === 'vertex-gemini'}
          {#if $snapshot.context.visualSource === 'screen'}
            <ActionButton
              text="Stop"
              icon="screen-off"
              label="Stop screen"
              disabled={!interactive}
              onclick={() => send({ type: 'visual.stopRequested' })}
            />
          {:else}
            <ActionButton
              text="Screen"
              icon="screen"
              label="Share screen"
              disabled={!interactive}
              onclick={() =>
                send({ type: 'visual.screenStartRequested' })}
            />
          {/if}
          {#if $snapshot.context.visualSource === 'camera'}
            <ActionButton
              text="Switch"
              icon="switch"
              label="Switch camera"
              disabled={!interactive}
              onclick={() =>
                send({ type: 'visual.switchCameraRequested' })}
            />
            <ActionButton
              text="Stop"
              icon="camera-off"
              label="Stop camera"
              disabled={!interactive}
              onclick={() => send({ type: 'visual.stopRequested' })}
            />
          {:else}
            <ActionButton
              text="Camera"
              icon="camera"
              label="Share camera"
              disabled={!interactive}
              onclick={() =>
                send({ type: 'visual.cameraStartRequested' })}
            />
          {/if}
        {/if}
        {#if sharedFolders.length > 0}
          <div class="shared-folders" aria-label="Shared folders">
            {#each sharedFolders as folder (folder.id)}
              <span class="shared-folder">
                Shared: {folder.name}
                <button
                  type="button"
                  aria-label={`Stop sharing ${folder.name}`}
                  disabled={!interactive}
                  onclick={() =>
                    folderSharing.send({
                      type: 'folder.released',
                      shareId: folder.id
                    })}
                >
                  ×
                </button>
              </span>
            {/each}
          </div>
        {/if}
        <ActionButton
          text="Folder"
          icon="folder"
          label="Share a folder for this conversation"
          disabled={!interactive}
          onclick={() =>
            folderSharing.send({ type: 'folder.shareRequested' })}
        />
        <ActionButton
          text="Feedback"
          icon="feedback"
          label="Send feedback"
          disabled={!interactive}
          onclick={() => sendFeedback({ type: 'opened' })}
        />
        <ActionButton
          text="End"
          icon="stop"
          variant="danger"
          disabled={!interactive}
          onclick={() => send({ type: 'conversation.end' })}
        />
      </div>
    {/if}
  </div>
</section>

<FeedbackDialog
  snapshot={$feedbackSnapshot}
  send={sendFeedback}
/>

<style>
  .live-conversation {
    display: flex;
    flex: 1;
    flex-direction: column;
    gap: 0.75rem;
    min-height: 0;
    height: 100%;
    text-align: center;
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

  .conversation-header {
    display: flex;
    flex-shrink: 0;
    align-items: center;
    gap: 0.75rem;
    min-height: 3.5rem;
    text-align: left;
  }

  .status {
    display: flex;
    flex: 1;
    align-items: center;
    gap: 0.5rem;
    margin: 0;
    color: var(--muted-text-color);
    line-height: 1.5;
  }

  .status-dot {
    width: 0.625rem;
    height: 0.625rem;
    border-radius: 999px;
    background: var(--accent-color);
  }

  .conversation-body {
    display: flex;
    flex: 1;
    flex-direction: column;
    gap: 0.75rem;
    min-height: 0;
  }

  .visual-preview {
    flex-shrink: 0;
    width: 100%;
    max-height: min(40vh, 18rem);
    aspect-ratio: 16 / 9;
    border-radius: 0.875rem;
    background: #000;
    object-fit: contain;
  }

  .empty-transcript {
    margin: auto;
    color: var(--muted-text-color);
    line-height: 1.5;
  }

  .transcript {
    display: grid;
    flex: 1;
    align-content: start;
    gap: 0.625rem;
    min-height: 0;
    margin: 0;
    padding: 0;
    overflow-y: auto;
    overscroll-behavior: contain;
    list-style: none;
    text-align: left;
  }

  .transcript li {
    display: grid;
    gap: 0.25rem;
    padding: 0.75rem 0.875rem;
    border-radius: 0.875rem;
    background: var(--page-background);
  }

  .transcript li.user {
    border: 1px solid var(--border-color);
  }

  .transcript-role {
    color: var(--muted-text-color);
    font-size: 0.75rem;
    font-weight: 700;
  }

  .transcript-text {
    line-height: 1.5;
    overflow-wrap: anywhere;
  }

  .error-stack {
    display: grid;
    flex-shrink: 0;
    gap: 0.5rem;
  }

  .error-message {
    margin: 0;
    padding: 0.875rem 1rem;
    border: 1px solid var(--error-border-color);
    border-radius: 0.75rem;
    background: var(--error-background);
    color: var(--error-color);
    line-height: 1.5;
    overflow-wrap: anywhere;
    text-align: left;
  }

  .conversation-controls {
    position: sticky;
    bottom: 0;
    z-index: 1;
    flex-shrink: 0;
    padding-top: 0.75rem;
    border-top: 1px solid var(--border-color);
    background: var(--card-background);
  }

  .controls {
    display: flex;
    flex-wrap: wrap;
    justify-content: center;
    gap: 0.5rem;
  }

  .shared-folders {
    display: flex;
    flex-wrap: wrap;
    justify-content: center;
    gap: 0.4rem;
    width: 100%;
  }

  .shared-folder {
    display: inline-flex;
    gap: 0.4rem;
    align-items: center;
    padding: 0.35rem 0.65rem;
    border: 1px solid var(--border-color);
    border-radius: 999px;
    color: var(--muted-text-color);
    font-size: 0.75rem;
  }

  .shared-folder button {
    padding: 0;
    border: 0;
    background: transparent;
    color: var(--error-color);
    font: inherit;
    cursor: pointer;
  }

  .shared-folder button:disabled {
    cursor: default;
    opacity: 0.5;
  }
</style>