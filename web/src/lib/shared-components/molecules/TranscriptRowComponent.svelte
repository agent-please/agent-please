<script module lang="ts">
  import type { ConversationRole } from '#lib/ConversationStorageMachine.js';

  export const preview = [
    { role: 'user', text: 'Plan my week.' },
    { role: 'tool', text: 'save artifact — completed' },
    { role: 'assistant', text: 'Your plan is ready.' }
  ] satisfies { role: ConversationRole; text: string }[];
</script>

<script lang="ts">
  let { role, text }: { role: ConversationRole; text: string } = $props();
</script>

<li class:user={role === 'user'} class:activity={role === 'tool'}>
  <span class="speaker">{role === 'user' ? 'You' : role === 'tool' ? 'Tool activity' : 'Agent P'}</span>
  <span class="message">{text}</span>
</li>

<style>
  li {
    display: grid;
    gap: 0.25rem;
    padding: 0.75rem 0.875rem;
    border-radius: 0.875rem;
    background: var(--page-background);
  }

  .user { border: 1px solid var(--border-color); }

  .activity {
    background: transparent;
    color: var(--muted-text-color);
    font-size: 0.875rem;
    padding-block: 0.25rem;
  }

  .speaker {
    color: var(--muted-text-color);
    font-size: 0.75rem;
    font-weight: 700;
  }

  .message {
    line-height: 1.5;
    overflow-wrap: anywhere;
  }
</style>
