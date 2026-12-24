<script lang="ts">
  import Camera from '@lucide/svelte/icons/camera';
  import CameraOff from '@lucide/svelte/icons/camera-off';
  import Check from '@lucide/svelte/icons/check';
  import Folder from '@lucide/svelte/icons/folder';
  import MessageSquareText from '@lucide/svelte/icons/message-square-text';
  import Mic from '@lucide/svelte/icons/mic';
  import MicOff from '@lucide/svelte/icons/mic-off';
  import Monitor from '@lucide/svelte/icons/monitor';
  import MonitorOff from '@lucide/svelte/icons/monitor-off';
  import Play from '@lucide/svelte/icons/play';
  import RefreshCw from '@lucide/svelte/icons/refresh-cw';
  import Send from '@lucide/svelte/icons/send';
  import Square from '@lucide/svelte/icons/square';
  import SwitchCamera from '@lucide/svelte/icons/switch-camera';
  import Trash2 from '@lucide/svelte/icons/trash-2';
  import X from '@lucide/svelte/icons/x';

  export type ActionButtonIcon =
    | 'camera'
    | 'camera-off'
    | 'check'
    | 'close'
    | 'feedback'
    | 'folder'
    | 'mic'
    | 'mic-off'
    | 'play'
    | 'refresh'
    | 'screen'
    | 'screen-off'
    | 'send'
    | 'stop'
    | 'switch'
    | 'trash';

  type ActionButtonProps = {
    text: string;
    icon: ActionButtonIcon;
    label?: string;
    variant?: 'primary' | 'secondary' | 'danger';
    disabled?: boolean;
    testid?: string;
    type?: 'button' | 'submit';
    onclick?: () => void;
  };

  let {
    text,
    icon,
    label,
    variant = 'secondary',
    disabled = false,
    testid,
    type = 'button',
    onclick
  }: ActionButtonProps = $props();

  const iconComponents: Record<ActionButtonIcon, typeof Camera> = {
    camera: Camera,
    'camera-off': CameraOff,
    check: Check,
    close: X,
    feedback: MessageSquareText,
    folder: Folder,
    mic: Mic,
    'mic-off': MicOff,
    play: Play,
    refresh: RefreshCw,
    screen: Monitor,
    'screen-off': MonitorOff,
    send: Send,
    stop: Square,
    switch: SwitchCamera,
    trash: Trash2
  };
</script>

{#snippet iconView()}
  {@const IconComponent = iconComponents[icon]}
  <IconComponent size={24} aria-hidden="true" />
{/snippet}

<button
  {type}
  class={`action-button ${variant}`}
  aria-label={label ?? text}
  title={label ?? text}
  {disabled}
  data-testid={testid}
  {onclick}
>
  {@render iconView()}
  <span>{text}</span>
</button>

<style>
  .action-button {
    display: inline-flex;
    flex: 0 0 5rem;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 0.35rem;
    width: 5rem;
    height: 5rem;
    padding: 0.5rem;
    border: 1px solid
      color-mix(in srgb, var(--border-color) 75%, transparent);
    border-radius: 1rem;
    background: color-mix(in srgb, var(--card-background) 62%, transparent);
    box-shadow: 0 0.5rem 1.5rem var(--shadow-color);
    backdrop-filter: blur(16px) saturate(150%);
    -webkit-backdrop-filter: blur(16px) saturate(150%);
    color: var(--accent-color);
    font: inherit;
    font-size: 0.75rem;
    font-weight: 700;
    line-height: 1.1;
    cursor: pointer;
  }

  .action-button :global(svg) {
    flex-shrink: 0;
  }

  .action-button span {
    max-width: 100%;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .action-button.primary {
    border-color: transparent;
    background: var(--accent-color);
    color: var(--accent-text-color);
  }

  .action-button.danger {
    border-color: var(--error-border-color);
    color: var(--error-color);
  }

  .action-button:disabled {
    cursor: not-allowed;
    opacity: 0.55;
  }

  .action-button:focus-visible {
    outline: 3px solid var(--focus-color);
    outline-offset: 3px;
  }

  @media (prefers-reduced-transparency: reduce) {
    .action-button {
      background: var(--card-background);
      backdrop-filter: none;
      -webkit-backdrop-filter: none;
    }
  }
</style>