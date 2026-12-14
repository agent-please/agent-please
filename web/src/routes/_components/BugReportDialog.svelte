<script lang="ts">
  import type { SnapshotFrom } from 'xstate';
  import {
    bugReportMachine,
    type BugReportEvent
  } from './BugReportMachine.js';

  type BugReportDialogProps = {
    snapshot: SnapshotFrom<typeof bugReportMachine>;
    send: (event: BugReportEvent) => void;
  };

  let { snapshot, send }: BugReportDialogProps = $props();
</script>

{#if !snapshot.matches('closed')}
  <div class="bug-report-backdrop">
    <div
      class="bug-report-dialog"
      role="dialog"
      aria-modal="true"
      aria-labelledby="bug-report-title"
    >
      {#if snapshot.matches('submitted')}
        <h2 id="bug-report-title">Bug report submitted</h2>
        <p>
          Thanks — Agent P sent the report to the team.
        </p>
        {#if snapshot.context.issueUrl}
          <a
            href={snapshot.context.issueUrl}
            target="_blank"
            rel="noreferrer"
          >
            View issue #{snapshot.context.issueNumber}
          </a>
        {/if}
        <div class="bug-report-actions">
          <button
            type="button"
            class="primary-button"
            onclick={() => send({ type: 'closed' })}
          >
            Done
          </button>
        </div>
      {:else}
        <h2 id="bug-report-title">Report a bug</h2>
        <p class="bug-report-hint">
          Review the details Agent P collected, then send them to the
          team. This will be posted as a public GitHub issue, so do not
          include sensitive information.
        </p>
        {#if snapshot.context.errorMessage}
          <p class="bug-report-error" role="alert">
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
              data-testid="bug-report-title"
            />
          </label>
          <label>
            <span>What happened?</span>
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
              data-testid="bug-report-description"
            ></textarea>
          </label>
          <div class="bug-report-actions">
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
              data-testid="bug-report-submit"
            >
              {snapshot.matches('submitting')
                ? 'Submitting…'
                : 'Submit report'}
            </button>
          </div>
        </form>
      {/if}
    </div>
  </div>
{/if}

<style>
  .bug-report-backdrop {
    position: fixed;
    inset: 0;
    z-index: 20;
    display: grid;
    place-items: center;
    padding: 1rem;
    background: rgb(0 0 0 / 45%);
  }

  .bug-report-dialog {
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

  .bug-report-dialog h2 {
    margin-top: 0;
  }

  .bug-report-hint {
    color: var(--color-muted, #52615b);
  }

  .bug-report-dialog form {
    display: grid;
    gap: 0.875rem;
  }

  .bug-report-dialog label {
    display: grid;
    gap: 0.375rem;
    font-weight: 600;
  }

  .bug-report-dialog input,
  .bug-report-dialog textarea {
    width: 100%;
    box-sizing: border-box;
    padding: 0.625rem;
    border: 1px solid var(--color-border, #b8c5bf);
    border-radius: 0.5rem;
    font: inherit;
  }

  .bug-report-error {
    color: var(--color-error, #a32121);
  }

  .bug-report-actions {
    display: flex;
    justify-content: flex-end;
    gap: 0.75rem;
    margin-top: 1rem;
  }
</style>