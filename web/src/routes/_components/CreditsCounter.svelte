<script lang="ts">
  import { useMachine } from "@xstate/svelte";
  import { untrack } from "svelte";
  import type { PasskeyUser } from "#lib/authTypes.js";
  import { billingMachine } from "../(app)/billing/BillingMachine.js";

  let { user }: { user: PasskeyUser } = $props();
  const { snapshot } = useMachine(billingMachine, {
    input: untrack(() => ({ user })),
  });
  const balance = $derived(
    $snapshot.context.wallet?.availableCredits ?? null,
  );
</script>

<a
  class="credits-counter"
  href="/billing"
  aria-label={balance === null
    ? "Credits and billing"
    : `${balance} credits available. Open credits and billing`}
>
  <span>Credits</span>
  <strong>{balance ?? "—"}</strong>
</a>

<style>
  .credits-counter {
    display: inline-flex;
    gap: 0.4rem;
    align-items: baseline;
    padding: 0.4rem 0.75rem;
    border: 1px solid var(--border-color);
    border-radius: 999px;
    color: var(--text-color);
    background: var(--card-background);
    font-size: 0.875rem;
    font-weight: 600;
    text-decoration: none;
  }

  .credits-counter strong {
    color: var(--accent-color);
    font-size: 1rem;
  }

  .credits-counter:focus-visible {
    outline: 3px solid var(--accent-color);
    outline-offset: 3px;
  }
</style>