<script lang="ts">
  import { useActorRef } from '@xstate/svelte';
  import { setContext } from 'svelte';
  import '../../style/app.css';
  import {
    conversationStorageContextKey,
    conversationStorageMachine
  } from './_components/ConversationStorageMachine.js';
  import type { LayoutProps } from './$types';

  let { children }: LayoutProps = $props();

  const storageActor = useActorRef(conversationStorageMachine, {
    input: {}
  });
  setContext(conversationStorageContextKey, { actor: storageActor });
</script>

<svelte:head>
  <meta name="color-scheme" content="light dark" />
  <meta name="theme-color" content="#eaf2ec" media="(prefers-color-scheme: light)" />
  <meta name="theme-color" content="#141414" media="(prefers-color-scheme: dark)" />
</svelte:head>

{@render children()}
