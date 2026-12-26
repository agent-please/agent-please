<script lang="ts">
  import type { SnapshotFrom } from 'xstate';
  import {
    feedbackMachine,
    type FeedbackEvent
  } from './FeedbackMachine.js';
  import {
    FEEDBACK_KIND_LABELS,
    type FeedbackKind
  } from '#lib/feedbackTool.js';

  type FeedbackDialogProps = {
    snapshot: SnapshotFrom<typeof feedbackMachine>;
    send: (event: FeedbackEvent) => void;
  };

  let { snapshot, send }: FeedbackDialogProps = $props();
</script>

{#if !snapshot.matches('closed')}
  <div class="feedback-backdrop">
    <div
      class="feedback-dialog"
      role="dialog"
      aria-modal="true"
      aria-labelledby="feedback-title"
    >
      {#if snapshot.matches('submitted')}
        <h2 id="feedback-title">Feedback submitted</h2>
        <p>
          Thanks — Agent P sent your feedback to the team.
        </p>
        {#if snapshot.context.supportId}
          <p>Support reference: {snapshot.context.supportId}</p>
        {/if}
        {#if snapshot.context.issueUrl}
          <a
            href={snapshot.context.issueUrl}
            target="_blank"
            rel="noreferrer"
          >
            View issue #{snapshot.context.issueNumber}
          </a>
        {/if}
        <div class="feedback-actions">
          <button
            type="button"
            class="primary-button"
            onclick={() => send({ type: 'closed' })}
          >
            Done
          </button>
        </div>
      {:else}
        <h2 id="feedback-title">Send feedback</h2>
        <p class="feedback-hint">
          Review the details Agent P collected, then send them to the
          team. This will be posted as a public GitHub issue, so do not
          include sensitive information.
        </p>
        {#if snapshot.context.errorMessage}
          <p class="feedback-error" role="alert">
            {snapshot.context.errorMessage}
          </p>
        {/if}
        <form
          onsubmit={(event) => {
            event.preventDefault();
            send({ type: 'submit.requested' });
          }}
        >
          <label>
            <span>Feedback type</span>
            <select
              value={snapshot.context.kind}
              onchange={(event) =>
                send({
                  type: 'kind.changed',
                  value: event.currentTarget.value as FeedbackKind
                })}
              data-testid="feedback-kind"
            >
              {#each Object.entries(FEEDBACK_KIND_LABELS) as [kind, label] (kind)}
                <option value={kind}>{label}</option>
              {/each}
            </select>
          </label>
          <label>
            <span>Title</span>
            <input
              type="text"
              maxlength="200"
              required
              value={snapshot.context.title}
              oninput={(event) =>
                send({
                  type: 'title.changed',
                  value: event.currentTarget.value
                })}
              data-testid="feedback-title"
            />
          </label>
          <label>
            <span>Description</span>
            <textarea
              rows="7"
              maxlength="20000"
              required
              value={snapshot.context.description}
              oninput={(event) =>
                send({
                  type: 'description.changed',
                  value: event.currentTarget.value
                })}
              data-testid="feedback-description"
            ></textarea>
          </label>
          <div class="feedback-actions">
            <button
              type="button"
              class="secondary-button"
              onclick={() => send({ type: 'cancelled' })}
            >
              Cancel
            </button>
            <button
              type="submit"
              class="primary-button"
              disabled={snapshot.matches('submitting')}
              data-testid="feedback-submit"
            >
              {snapshot.matches('submitting')
                ? 'Submitting…'
                : 'Submit feedback'}
            </button>
          </div>
        </form>
      {/if}
    </div>
  </div>
{/if}

<style>
  .feedback-backdrop {
    position: fixed;
    inset: 0;
    z-index: 20;
    display: grid;
    place-items: center;
    padding: 1rem;
    background: rgb(0 0 0 / 45%);
  }

  .feedback-dialog {
    width: min(100%, 32rem);
    max-height: min(90vh, 42rem);
    overflow: auto;
    padding: 1.25rem;
    border-radius: 1rem;
    background: var(--color-surface, #fff);
    color: var(--color-text, #16211d);
    text-align: left;
    box-shadow: 0 1rem 3rem rgb(0 0 0 / 25%);
  }

  .feedback-dialog h2 {
    margin-top: 0;
  }

  .feedback-hint {
    color: var(--color-muted, #52615b);
  }

  .feedback-dialog form {
    display: grid;
    gap: 0.875rem;
  }

  .feedback-dialog label {
    display: grid;
    gap: 0.375rem;
    font-weight: 600;
  }

  .feedback-dialog input,
  .feedback-dialog select,
  .feedback-dialog textarea {
    width: 100%;
    box-sizing: border-box;
    padding: 0.625rem;
    border: 1px solid var(--color-border, #b8c5bf);
    border-radius: 0.5rem;
    background: var(--color-surface, #fff);
    color: inherit;
    font: inherit;
  }

  .feedback-error {
    color: var(--color-error, #a32121);
  }

  .feedback-actions {
    display: flex;
    justify-content: flex-end;
    gap: 0.75rem;
    margin-top: 1rem;
  }
</style>