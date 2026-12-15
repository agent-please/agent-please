<script lang="ts">
  import { setContext, untrack } from 'svelte';
  import { useActorRef, useSelector } from '@xstate/svelte';
  import AppShell from '#lib/shared-components/organisms/AppShell.svelte';
  import {
    browserLiveConversationPorts,
    liveConversationContextKey,
    liveConversationCoordinatorMachine
  } from '../_components/LiveConversationMachine.js';
  import type { LayoutProps } from './$types';

  let { data, children }: LayoutProps = $props();

  const liveConversationActor = useActorRef(
    liveConversationCoordinatorMachine,
    {
      input: untrack(() => ({
        userId: data.user.id,
        ports: browserLiveConversationPorts
      }))
    }
  );
  setContext(liveConversationContextKey, {
    actor: liveConversationActor,
    snapshot: useSelector(liveConversationActor, (snapshot) => snapshot)
  });
</script>

<AppShell user={data.user}>
  {@render children()}
</AppShell>