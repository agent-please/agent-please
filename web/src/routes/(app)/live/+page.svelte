<script lang="ts">
  import LiveConversationScreen from './_components/LiveConversationScreen.svelte';
  import type { PageProps } from './$types';

  let { data }: PageProps = $props();

</script>

<svelte:head>
  <title>Agent Please · Live conversation</title>
</svelte:head>

<div class="live-layout">
  <h1 class="visually-hidden">Live conversation</h1>
  <section class="live-card" aria-label="Live conversation">
    <LiveConversationScreen
      userId={data.user.id}
    />
  </section>
</div>

<style>
  .live-layout {
    display: flex;
    flex-direction: column;
    gap: 0.75rem;
    height: calc(100dvh - 4rem);
    min-height: 0;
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

  .live-card {
    display: flex;
    flex: 1;
    flex-direction: column;
    min-width: 0;
    min-height: 0;
    padding: clamp(1rem, 2vw, 1.5rem);
    overflow: hidden;
    border: 1px solid var(--border-color);
    border-radius: 1.25rem;
    background: var(--card-background);
    box-shadow: 0 1rem 3rem var(--shadow-color);
  }
</style>