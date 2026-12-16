<script lang="ts">
  import { useMachine } from '@xstate/svelte';
  import { untrack } from 'svelte';
  import { agentPArt } from '#lib/agentPArt.js';
  import type { PageProps } from './$types';
  import { billingMachine } from './BillingMachine.js';

  let { data }: PageProps = $props();

  const { snapshot, send } = useMachine(billingMachine, {
    input: untrack(() => ({ user: data.user }))
  });
</script>

<svelte:head>
  <title>Agent Please · Credits and billing</title>
  <meta name="robots" content="noindex" />
</svelte:head>

<section class="billing-page" aria-labelledby="billing-heading">
  <div class="billing-hero">
    <div>
      <p class="eyebrow">Account</p>
      <h1 id="billing-heading">Credits and billing</h1>
      <p>
        Your balance and recent usage. Top up with the native iOS or Android
        app; purchases are verified before credits are added.
      </p>
    </div>
    <img
      class="billing-art"
      src={agentPArt.billing.src}
      width="192"
      height="192"
      alt={agentPArt.billing.alt}
    />
  </div>

  {#if $snapshot.matches('loading')}
    <p role="status">Loading your balance…</p>
  {:else if $snapshot.matches('failed')}
    <section class="panel" aria-live="polite">
      <h2>Billing is unavailable</h2>
      <p class="error-message">{$snapshot.context.errorMessage}</p>
      <button class="primary-button" type="button" onclick={() => send({ type: 'refresh' })}>
        Try again
      </button>
    </section>
  {:else if $snapshot.context.wallet}
    <section class="balance-card" aria-labelledby="balance-heading">
      <p class="eyebrow">Available balance</p>
      <p class="balance" id="balance-heading">
        {$snapshot.context.wallet.availableCredits}
        <span>credits</span>
      </p>
      <p>
        Starter credit: {$snapshot.context.wallet.starterCredits} credits.
        Purchased credits do not expire. Starting a conversation uses 1 credit;
        stopping and resuming it uses another credit.
      </p>
      <button class="secondary-button" type="button" onclick={() => send({ type: 'refresh' })}>
        Refresh
      </button>
    </section>

    <section class="panel" aria-labelledby="purchases-heading">
      <h2 id="purchases-heading">Purchases</h2>
      {#if $snapshot.context.purchases.length === 0}
        <p>No credit purchases yet.</p>
      {:else}
        <div class="table-wrap">
          <table>
            <thead>
              <tr>
                <th scope="col">Date</th>
                <th scope="col">Pack</th>
                <th scope="col">Credits</th>
                <th scope="col">Status</th>
              </tr>
            </thead>
            <tbody>
              {#each $snapshot.context.purchases as purchase (purchase.id)}
                <tr>
                  <td>{new Date(purchase.purchasedAt).toLocaleString()}</td>
                  <td>{purchase.productId}</td>
                  <td>{purchase.credits}</td>
                  <td>{purchase.status}</td>
                </tr>
              {/each}
            </tbody>
          </table>
        </div>
      {/if}
    </section>

    <section class="panel" aria-labelledby="usage-heading">
      <h2 id="usage-heading">Recent sessions</h2>
      {#if $snapshot.context.sessions.length === 0}
        <p>No metered sessions yet.</p>
      {:else}
        <div class="table-wrap">
          <table>
            <thead>
              <tr>
                <th scope="col">Date</th>
                <th scope="col">Type</th>
                <th scope="col">Credits</th>
                <th scope="col">Status</th>
              </tr>
            </thead>
            <tbody>
              {#each $snapshot.context.sessions as session (session.id)}
                <tr>
                  <td>{new Date(session.createdAt).toLocaleString()}</td>
                  <td>{session.operation === 'live' ? 'Conversation' : session.operation}</td>
                  <td>{session.credits}</td>
                  <td>{session.status}</td>
                </tr>
              {/each}
            </tbody>
          </table>
        </div>
      {/if}
    </section>
  {/if}
</section>

<style>
  .billing-page {
    display: grid;
    gap: 1.5rem;
    max-width: 64rem;
  }

  .billing-hero {
    display: grid;
    gap: 1.25rem;
    align-items: center;
  }

  .billing-hero p {
    max-width: 42rem;
    color: var(--muted-text-color);
    line-height: 1.6;
  }

  .billing-art {
    width: min(12rem, 55vw);
    height: auto;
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
  h2,
  p {
    margin-top: 0;
  }

  h1 {
    margin-bottom: 0.75rem;
    font-size: clamp(2rem, 4vw, 3rem);
  }

  .balance-card,
  .panel {
    display: grid;
    gap: 1rem;
    padding: 1.5rem;
    border: 1px solid var(--border-color);
    border-radius: 1.25rem;
    background: var(--card-background);
  }

  .balance {
    display: flex;
    gap: 0.6rem;
    align-items: baseline;
    margin: 0;
    font-size: clamp(2.5rem, 8vw, 4rem);
    font-weight: 800;
  }

  .balance span {
    color: var(--muted-text-color);
    font-size: 1rem;
    font-weight: 600;
  }

  .table-wrap {
    overflow-x: auto;
  }

  table {
    width: 100%;
    border-collapse: collapse;
  }

  th,
  td {
    padding: 0.75rem;
    border-bottom: 1px solid var(--border-color);
    text-align: left;
    white-space: nowrap;
  }

  .primary-button,
  .secondary-button {
    justify-self: start;
  }

  @media (min-width: 48rem) {
    .billing-hero {
      grid-template-columns: minmax(0, 1fr) 12rem;
    }
  }
</style>