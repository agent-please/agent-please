import {
  assign,
  enqueueActions,
  fromCallback,
  raise,
  setup
} from 'xstate';
import type {
  ActorRefFrom,
  EventFromLogic,
  SnapshotFrom
} from 'xstate';

export type DaemonDevice = {
  id: string;
  role: 'desktop' | 'controller';
  name: string;
  hostname: string;
};

export type DaemonTaskState =
  | 'queued'
  | 'preparing'
  | 'running'
  | 'stopping'
  | 'stopped'
  | 'succeeded'
  | 'failed';

export type DaemonTaskSnapshot = {
  taskId: string;
  goal: string;
  state: DaemonTaskState;
  provider: string | null;
  stepCount: number;
  toolCount: number;
  message: string | null;
};

export type DaemonActivity = {
  id: string;
  text: string;
  isError: boolean;
};

export type ConversationMessageRole =
  | 'user'
  | 'assistant'
  | 'tool'
  | 'system';

export type ConversationMessage = {
  messageId: string;
  conversationId: string;
  taskId: string | null;
  role: ConversationMessageRole;
  text: string;
  createdAtMs: number;
};

export type ConversationSummary = {
  conversationId: string;
  title: string;
  createdAtMs: number;
  updatedAtMs: number;
  messageCount: number;
  activeTaskId: string | null;
};

export type ConversationDetail = {
  summary: ConversationSummary;
  messages: ConversationMessage[];
  tasks: DaemonTaskSnapshot[];
};

export type DaemonEvent =
  | { type: 'conversation_created'; conversation: ConversationSummary }
  | { type: 'conversation_message'; message: ConversationMessage }
  | { type: 'conversation_list'; conversations: ConversationSummary[] }
  | { type: 'conversation_snapshot'; conversation: ConversationDetail }
  | { type: 'conversation_renamed'; conversation: ConversationSummary }
  | { type: 'conversation_deleted'; conversationId: string }
  | {
      type: 'conversation_error';
      conversationId: string | null;
      message: string;
    }
  | { type: 'task_snapshot'; snapshot: DaemonTaskSnapshot }
  | { type: 'task_output'; text: string }
  | { type: 'task_completed'; summary: string }
  | { type: 'task_failed'; message: string }
  | { type: 'task_stopped' }
  | {
      type: 'permission_requested';
      requestId: string;
      title: string;
      detail: string;
    }
  | {
      type: 'tool_started';
      callId: string;
      name: string;
      arguments: unknown;
    }
  | {
      type: 'tool_completed';
      callId: string;
      name: string;
      output: string;
      isError: boolean;
    }
  | {
      type: 'update_available';
      version: string;
      tag: string;
      releaseUrl: string;
    }
  | { type: 'update_installing'; version: string }
  | { type: 'update_installed'; version: string }
  | { type: 'update_failed'; message: string }
  | { type: 'command_rejected'; commandId: string; message: string }
  | { type: 'pong' };

export type DaemonEventEnvelope = {
  version: number;
  sequence: number;
  taskId: string | null;
  conversationId: string | null;
  occurredAtMs: number;
  event: DaemonEvent;
};

type ControllerCommand =
  | { kind: 'subscribe'; afterSequence: number }
  | {
      kind: 'conversation_start';
      conversationId: string;
      text: string;
      title: string | null;
    }
  | { kind: 'conversation_send'; conversationId: string; text: string }
  | { kind: 'conversation_list' }
  | { kind: 'conversation_load'; conversationId: string }
  | { kind: 'conversation_rename'; conversationId: string; title: string }
  | { kind: 'conversation_delete'; conversationId: string }
  | { kind: 'task_start'; goal: string }
  | { kind: 'task_stop' }
  | { kind: 'task_input'; text: string }
  | {
      kind: 'permission_decision';
      requestId: string;
      approved: boolean;
    }
  | { kind: 'update_install'; tag: string }
  | { kind: 'ping' };

export type DaemonUpdate = {
  version: string;
  tag: string;
  releaseUrl: string;
};

type DevicesMachineContext = {
  apiBaseUrl: string;
  userId: string;
  deviceId: string | null;
  controllerId: string;
  controllerName: string;
  devices: DaemonDevice[];
  conversations: Record<string, ConversationSummary>;
  conversationOrder: string[];
  conversationMessages: Record<string, ConversationMessage[]>;
  conversationTasks: Record<string, string[]>;
  selectedConversationId: string | null;
  composer: string;
  conversationsLoaded: boolean;
  goal: string;
  snapshots: Record<string, DaemonTaskSnapshot>;
  taskOrder: string[];
  selectedTaskId: string | null;
  activities: DaemonActivity[];
  lastSequence: number | null;
  errorMessage: string | null;
  availableUpdate: DaemonUpdate | null;
  updateStatus: 'idle' | 'installing' | 'installed' | 'failed';
  updateError: string | null;
};

export type DevicesMachineInput = {
  apiBaseUrl: string;
  userId: string;
  deviceId: string | null;
  controllerId?: string;
  controllerName?: string;
};

export type DevicesMachineEvent =
  | { type: 'start' }
  | { type: 'retry' }
  | { type: 'socket.opened' }
  | { type: 'socket.closed'; message: string }
  | { type: 'socket.failed'; message: string }
  | { type: 'presence.received'; devices: DaemonDevice[] }
  | {
      type: 'agent.event.received';
      from: DaemonDevice;
      envelope: DaemonEventEnvelope;
    }
  | { type: 'signaling.error'; code: string; message: string }
  | { type: 'signaling.pong' }
  | { type: 'conversation.listRequested' }
  | { type: 'conversation.loadRequested'; conversationId: string }
  | { type: 'conversation.selected'; conversationId: string }
  | { type: 'conversation.newRequested' }
  | { type: 'composer.changed'; text: string }
  | { type: 'conversation.sendRequested' }
  | { type: 'conversation.stopRequested' }
  | { type: 'goal.changed'; goal: string }
  | { type: 'task.startRequested' }
  | { type: 'task.stopRequested' }
  | { type: 'task.selected'; taskId: string }
  | { type: 'update.installRequested' }
  | { type: 'update.dismissed' }
  | { type: 'session.ping' };

type SignalingActorInput = {
  url: string;
};

type SignalingActorEvent =
  | { type: 'send'; payload: string };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function isTaskState(value: unknown): value is DaemonTaskState {
  return (
    value === 'queued' ||
    value === 'preparing' ||
    value === 'running' ||
    value === 'stopping' ||
    value === 'stopped' ||
    value === 'succeeded' ||
    value === 'failed'
  );
}

function decodeDevice(value: unknown): DaemonDevice | null {
  if (!isRecord(value)) return null;
  if (
    typeof value.id !== 'string' ||
    (value.role !== 'desktop' && value.role !== 'controller') ||
    typeof value.name !== 'string'
  ) {
    return null;
  }
  return {
    id: value.id,
    role: value.role,
    name: value.name,
    hostname:
      typeof value.hostname === 'string' && value.hostname.length > 0
        ? value.hostname
        : value.name
  };
}

function decodeTaskSnapshot(value: unknown): DaemonTaskSnapshot | null {
  if (!isRecord(value)) return null;
  if (
    typeof value.task_id !== 'string' ||
    typeof value.goal !== 'string' ||
    !isTaskState(value.state) ||
    typeof value.step_count !== 'number' ||
    typeof value.tool_count !== 'number'
  ) {
    return null;
  }
  return {
    taskId: value.task_id,
    goal: value.goal,
    state: value.state,
    provider: typeof value.provider === 'string' ? value.provider : null,
    stepCount: value.step_count,
    toolCount: value.tool_count,
    message: typeof value.message === 'string' ? value.message : null
  };
}

function decodeConversationSummary(
  value: unknown
): ConversationSummary | null {
  if (!isRecord(value)) return null;
  if (
    typeof value.conversation_id !== 'string' ||
    typeof value.title !== 'string' ||
    typeof value.created_at_ms !== 'number' ||
    typeof value.updated_at_ms !== 'number' ||
    typeof value.message_count !== 'number'
  ) {
    return null;
  }
  return {
    conversationId: value.conversation_id,
    title: value.title,
    createdAtMs: value.created_at_ms,
    updatedAtMs: value.updated_at_ms,
    messageCount: value.message_count,
    activeTaskId:
      typeof value.active_task_id === 'string' ? value.active_task_id : null
  };
}

function decodeConversationMessage(
  value: unknown
): ConversationMessage | null {
  if (!isRecord(value)) return null;
  if (
    typeof value.message_id !== 'string' ||
    typeof value.conversation_id !== 'string' ||
    (value.role !== 'user' &&
      value.role !== 'assistant' &&
      value.role !== 'tool' &&
      value.role !== 'system') ||
    typeof value.text !== 'string' ||
    typeof value.created_at_ms !== 'number'
  ) {
    return null;
  }
  return {
    messageId: value.message_id,
    conversationId: value.conversation_id,
    taskId: typeof value.task_id === 'string' ? value.task_id : null,
    role: value.role,
    text: value.text,
    createdAtMs: value.created_at_ms
  };
}

function decodeConversationDetail(
  value: unknown
): ConversationDetail | null {
  if (!isRecord(value)) return null;
  const summary = decodeConversationSummary(value.summary);
  if (!summary || !Array.isArray(value.messages)) return null;
  const messages = value.messages
    .map(decodeConversationMessage)
    .filter((message): message is ConversationMessage => message !== null);
  const tasks = Array.isArray(value.tasks)
    ? value.tasks
        .map(decodeTaskSnapshot)
        .filter((task): task is DaemonTaskSnapshot => task !== null)
    : [];
  return { summary, messages, tasks };
}

function decodeDaemonEvent(value: unknown): DaemonEvent | null {
  if (value === 'task_stopped') return { type: 'task_stopped' };
  if (value === 'pong') return { type: 'pong' };
  if (!isRecord(value)) return null;

  if (isRecord(value.conversation_created)) {
    const conversation = decodeConversationSummary(
      value.conversation_created.conversation
    );
    if (conversation) {
      return { type: 'conversation_created', conversation };
    }
  }
  if (isRecord(value.conversation_message)) {
    const message = decodeConversationMessage(
      value.conversation_message.message
    );
    if (message) return { type: 'conversation_message', message };
  }
  if (isRecord(value.conversation_list)) {
    const conversations = Array.isArray(
      value.conversation_list.conversations
    )
      ? value.conversation_list.conversations
          .map(decodeConversationSummary)
          .filter(
            (summary): summary is ConversationSummary => summary !== null
          )
      : [];
    return { type: 'conversation_list', conversations };
  }
  if (isRecord(value.conversation_snapshot)) {
    const detail = decodeConversationDetail(
      value.conversation_snapshot.conversation
    );
    if (detail) return { type: 'conversation_snapshot', conversation: detail };
  }
  if (isRecord(value.conversation_renamed)) {
    const renamed = decodeConversationSummary(
      value.conversation_renamed.conversation
    );
    if (renamed) {
      return { type: 'conversation_renamed', conversation: renamed };
    }
  }
  if (isRecord(value.conversation_deleted)) {
    if (typeof value.conversation_deleted.conversation_id === 'string') {
      return {
        type: 'conversation_deleted',
        conversationId: value.conversation_deleted.conversation_id
      };
    }
  }
  if (isRecord(value.conversation_error)) {
    if (typeof value.conversation_error.message === 'string') {
      return {
        type: 'conversation_error',
        conversationId:
          typeof value.conversation_error.conversation_id === 'string'
            ? value.conversation_error.conversation_id
            : null,
        message: value.conversation_error.message
      };
    }
  }

  const snapshot = decodeTaskSnapshot(value.task_snapshot);
  if (snapshot) return { type: 'task_snapshot', snapshot };

  if (isRecord(value.task_output) && typeof value.task_output.text === 'string') {
    return { type: 'task_output', text: value.task_output.text };
  }
  if (
    isRecord(value.task_completed) &&
    typeof value.task_completed.summary === 'string'
  ) {
    return { type: 'task_completed', summary: value.task_completed.summary };
  }
  if (
    isRecord(value.task_failed) &&
    typeof value.task_failed.message === 'string'
  ) {
    return { type: 'task_failed', message: value.task_failed.message };
  }
  if (
    isRecord(value.permission_requested) &&
    typeof value.permission_requested.request_id === 'string' &&
    typeof value.permission_requested.title === 'string' &&
    typeof value.permission_requested.detail === 'string'
  ) {
    return {
      type: 'permission_requested',
      requestId: value.permission_requested.request_id,
      title: value.permission_requested.title,
      detail: value.permission_requested.detail
    };
  }
  if (
    isRecord(value.tool_started) &&
    typeof value.tool_started.call_id === 'string' &&
    typeof value.tool_started.name === 'string'
  ) {
    return {
      type: 'tool_started',
      callId: value.tool_started.call_id,
      name: value.tool_started.name,
      arguments: value.tool_started.arguments
    };
  }
  if (
    isRecord(value.tool_completed) &&
    typeof value.tool_completed.call_id === 'string' &&
    typeof value.tool_completed.name === 'string' &&
    typeof value.tool_completed.output === 'string' &&
    typeof value.tool_completed.is_error === 'boolean'
  ) {
    return {
      type: 'tool_completed',
      callId: value.tool_completed.call_id,
      name: value.tool_completed.name,
      output: value.tool_completed.output,
      isError: value.tool_completed.is_error
    };
  }
  if (
    isRecord(value.update_available) &&
    typeof value.update_available.version === 'string' &&
    typeof value.update_available.tag === 'string' &&
    typeof value.update_available.release_url === 'string'
  ) {
    return {
      type: 'update_available',
      version: value.update_available.version,
      tag: value.update_available.tag,
      releaseUrl: value.update_available.release_url
    };
  }
  if (
    isRecord(value.update_installing) &&
    typeof value.update_installing.version === 'string'
  ) {
    return {
      type: 'update_installing',
      version: value.update_installing.version
    };
  }
  if (
    isRecord(value.update_installed) &&
    typeof value.update_installed.version === 'string'
  ) {
    return {
      type: 'update_installed',
      version: value.update_installed.version
    };
  }
  if (
    isRecord(value.update_failed) &&
    typeof value.update_failed.message === 'string'
  ) {
    return { type: 'update_failed', message: value.update_failed.message };
  }
  if (
    isRecord(value.command_rejected) &&
    typeof value.command_rejected.command_id === 'string' &&
    typeof value.command_rejected.message === 'string'
  ) {
    return {
      type: 'command_rejected',
      commandId: value.command_rejected.command_id,
      message: value.command_rejected.message
    };
  }
  return null;
}

function decodeEventEnvelope(value: unknown): DaemonEventEnvelope | null {
  if (!isRecord(value)) return null;
  const event = decodeDaemonEvent(value.event);
  if (
    !event ||
    typeof value.version !== 'number' ||
    typeof value.sequence !== 'number' ||
    typeof value.occurred_at_ms !== 'number'
  ) {
    return null;
  }
  return {
    version: value.version,
    sequence: value.sequence,
    taskId: typeof value.task_id === 'string' ? value.task_id : null,
    conversationId:
      typeof value.conversation_id === 'string' ? value.conversation_id : null,
    occurredAtMs: value.occurred_at_ms,
    event
  };
}

export function decodeServerFrame(value: unknown): DevicesMachineEvent | null {
  if (!isRecord(value) || typeof value.type !== 'string') return null;

  if (value.type === 'presence' && Array.isArray(value.devices)) {
    const devices = value.devices
      .map(decodeDevice)
      .filter((device): device is DaemonDevice => device !== null);
    return { type: 'presence.received', devices };
  }

  if (value.type === 'agent.event') {
    const from = decodeDevice(value.from);
    const envelope = decodeEventEnvelope(value.payload);
    if (!from || !envelope) return null;
    return { type: 'agent.event.received', from, envelope };
  }

  if (
    value.type === 'error' &&
    isRecord(value.error) &&
    typeof value.error.code === 'string' &&
    typeof value.error.message === 'string'
  ) {
    return {
      type: 'signaling.error',
      code: value.error.code,
      message: value.error.message
    };
  }

  if (value.type === 'pong') return { type: 'signaling.pong' };
  return null;
}

export function encodeCommand(
  deviceId: string,
  command: ControllerCommand,
  taskId: string | null
): string {
  let commandPayload: unknown;
  switch (command.kind) {
    case 'subscribe':
      commandPayload = {
        subscribe: { after_sequence: command.afterSequence }
      };
      break;
    case 'conversation_start':
      commandPayload = {
        conversation_start: {
          conversation_id: command.conversationId,
          text: command.text,
          title: command.title
        }
      };
      break;
    case 'conversation_send':
      commandPayload = {
        conversation_send: {
          conversation_id: command.conversationId,
          text: command.text
        }
      };
      break;
    case 'conversation_list':
      commandPayload = 'conversation_list';
      break;
    case 'conversation_load':
      commandPayload = {
        conversation_load: { conversation_id: command.conversationId }
      };
      break;
    case 'conversation_rename':
      commandPayload = {
        conversation_rename: {
          conversation_id: command.conversationId,
          title: command.title
        }
      };
      break;
    case 'conversation_delete':
      commandPayload = {
        conversation_delete: { conversation_id: command.conversationId }
      };
      break;
    case 'task_start':
      commandPayload = { task_start: { goal: command.goal } };
      break;
    case 'task_stop':
      commandPayload = 'task_stop';
      break;
    case 'task_input':
      commandPayload = { task_input: { text: command.text } };
      break;
    case 'permission_decision':
      commandPayload = {
        permission_decision: {
          request_id: command.requestId,
          approved: command.approved
        }
      };
      break;
    case 'update_install':
      commandPayload = { update_install: { tag: command.tag } };
      break;
    case 'ping':
      commandPayload = 'ping';
      break;
  }

  return JSON.stringify({
    type: 'agent.command',
    to: deviceId,
    payload: {
      version: 1,
      command_id: crypto.randomUUID(),
      task_id: taskId,
      issued_at_ms: Date.now(),
      command: commandPayload
    }
  });
}

function signalingUrl(
  apiBaseUrl: string,
  userId: string,
  controllerId: string,
  controllerName: string
): string {
  const url = new URL(apiBaseUrl);
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  url.pathname = `/user/${encodeURIComponent(userId)}/signaling`;
  url.search = new URLSearchParams({
    role: 'controller',
    deviceId: controllerId,
    deviceName: controllerName
  }).toString();
  return url.toString();
}

function isTerminalTask(state: DaemonTaskState): boolean {
  return state === 'stopped' || state === 'succeeded' || state === 'failed';
}

function conversationTitle(text: string): string {
  const title = text.trim();
  return title.length > 60 ? `${title.slice(0, 57)}…` : title;
}

function sortedConversationOrder(
  conversations: Record<string, ConversationSummary>
): string[] {
  return Object.values(conversations)
    .sort(
      (left, right) =>
        right.updatedAtMs - left.updatedAtMs ||
        left.title.localeCompare(right.title, undefined, {
          sensitivity: 'base'
        })
    )
    .map((conversation) => conversation.conversationId);
}

function appendActivity(
  activities: DaemonActivity[],
  sequence: number,
  text: string,
  isError: boolean
): DaemonActivity[] {
  const id = `event-${sequence}`;
  if (activities.some((activity) => activity.id === id)) return activities;
  return [...activities, { id, text, isError }].slice(-200);
}

const signalingActor = fromCallback<
  SignalingActorEvent,
  SignalingActorInput,
  DevicesMachineEvent
>(({ input, sendBack, receive }) => {
  let closedByCleanup = false;
  const socket = new WebSocket(input.url);

  socket.addEventListener('open', () => {
    sendBack({ type: 'socket.opened' });
  });
  socket.addEventListener('message', (event) => {
    let parsed: unknown;
    try {
      parsed = JSON.parse(String(event.data));
    } catch {
      return;
    }
    const frame = decodeServerFrame(parsed);
    if (frame) sendBack(frame);
  });
  socket.addEventListener('close', (event) => {
    if (closedByCleanup) return;
    sendBack({
      type: 'socket.closed',
      message:
        event.reason.length > 0
          ? event.reason
          : 'The devices connection closed.'
    });
  });
  socket.addEventListener('error', () => {
    if (closedByCleanup) return;
    sendBack({
      type: 'socket.failed',
      message: 'The devices connection could not be opened.'
    });
  });
  receive((event) => {
    if (event.type !== 'send' || socket.readyState !== WebSocket.OPEN) return;
    socket.send(event.payload);
  });

  return () => {
    closedByCleanup = true;
    socket.close();
  };
});

export const devicesMachine = setup({
  types: {
    context: {} as DevicesMachineContext,
    events: {} as DevicesMachineEvent,
    input: {} as DevicesMachineInput
  },
  actors: {
    signaling: signalingActor
  },
  actions: {
    recordDevices: assign(({ event }) => {
      if (event.type !== 'presence.received') return {};
      const devicesById = new Map<string, DaemonDevice>();
      for (const device of event.devices) {
        if (device.role === 'desktop') devicesById.set(device.id, device);
      }
      return {
        devices: [...devicesById.values()].sort((left, right) =>
          left.name.localeCompare(right.name, undefined, {
            sensitivity: 'base'
          })
        )
      };
    }),
    applyAgentEvent: assign(({ context, event }) => {
      if (event.type !== 'agent.event.received') return {};
      const envelope = event.envelope;
      const lastSequence = Math.max(
        context.lastSequence ?? 0,
        envelope.sequence
      );
      const base = { lastSequence };

      switch (envelope.event.type) {
        case 'conversation_created': {
          const summary = envelope.event.conversation;
          const conversationId = summary.conversationId;
          const conversations = {
            ...context.conversations,
            [conversationId]: summary
          };
          return {
            ...base,
            conversations,
            conversationOrder: sortedConversationOrder(conversations),
            conversationsLoaded: true,
            conversationMessages: {
              ...context.conversationMessages,
              [conversationId]:
                context.conversationMessages[conversationId] ?? []
            },
            conversationTasks: {
              ...context.conversationTasks,
              [conversationId]: context.conversationTasks[conversationId] ?? []
            },
            selectedConversationId:
              context.selectedConversationId ?? conversationId
          };
        }
        case 'conversation_message': {
          const message = envelope.event.message;
          const conversationId = message.conversationId;
          const existingMessages =
            context.conversationMessages[conversationId] ?? [];
          if (
            existingMessages.some(
              (existing) => existing.messageId === message.messageId
            )
          ) {
            return base;
          }
          const messages = [...existingMessages, message];
          const existingSummary = context.conversations[conversationId];
          const summary: ConversationSummary = {
            conversationId,
            title:
              existingSummary?.title ??
              (message.role === 'user'
                ? conversationTitle(message.text)
                : 'Conversation'),
            createdAtMs:
              existingSummary?.createdAtMs ?? message.createdAtMs,
            updatedAtMs: Math.max(
              existingSummary?.updatedAtMs ?? 0,
              message.createdAtMs
            ),
            messageCount: messages.length,
            activeTaskId:
              existingSummary?.activeTaskId ??
              (message.role === 'user' ? message.taskId : null)
          };
          const conversations = {
            ...context.conversations,
            [conversationId]: summary
          };
          return {
            ...base,
            conversations,
            conversationOrder: sortedConversationOrder(conversations),
            conversationsLoaded: true,
            conversationMessages: {
              ...context.conversationMessages,
              [conversationId]: messages
            }
          };
        }
        case 'conversation_list': {
          const conversations = { ...context.conversations };
          for (const summary of envelope.event.conversations) {
            conversations[summary.conversationId] = summary;
          }
          return {
            ...base,
            conversations,
            conversationOrder: sortedConversationOrder(conversations),
            conversationsLoaded: true,
            selectedConversationId:
              context.selectedConversationId ??
              envelope.event.conversations[0]?.conversationId ??
              null
          };
        }
        case 'conversation_snapshot': {
          const detail = envelope.event.conversation;
          const conversationId = detail.summary.conversationId;
          const conversations = {
            ...context.conversations,
            [conversationId]: detail.summary
          };
          const snapshots = { ...context.snapshots };
          for (const task of detail.tasks) {
            snapshots[task.taskId] = task;
          }
          return {
            ...base,
            conversations,
            conversationOrder: sortedConversationOrder(conversations),
            conversationsLoaded: true,
            conversationMessages: {
              ...context.conversationMessages,
              [conversationId]: detail.messages
            },
            conversationTasks: {
              ...context.conversationTasks,
              [conversationId]: detail.tasks.map((task) => task.taskId)
            },
            snapshots,
            selectedConversationId:
              context.selectedConversationId ?? conversationId
          };
        }
        case 'conversation_renamed': {
          const summary = envelope.event.conversation;
          const conversations = {
            ...context.conversations,
            [summary.conversationId]: summary
          };
          return {
            ...base,
            conversations,
            conversationOrder: sortedConversationOrder(conversations),
            conversationsLoaded: true
          };
        }
        case 'conversation_deleted': {
          const conversationId = envelope.event.conversationId;
          const conversations = { ...context.conversations };
          const conversationMessages = { ...context.conversationMessages };
          const conversationTasks = { ...context.conversationTasks };
          delete conversations[conversationId];
          delete conversationMessages[conversationId];
          delete conversationTasks[conversationId];
          return {
            ...base,
            conversations,
            conversationMessages,
            conversationTasks,
            conversationOrder: sortedConversationOrder(conversations),
            conversationsLoaded: true,
            selectedConversationId:
              context.selectedConversationId === conversationId
                ? null
                : context.selectedConversationId
          };
        }
        case 'conversation_error': {
          const failedConversationId = envelope.event.conversationId;
          return {
            ...base,
            errorMessage: envelope.event.message,
            selectedConversationId:
              failedConversationId &&
              context.selectedConversationId === failedConversationId &&
              !context.conversations[failedConversationId]
                ? null
                : context.selectedConversationId
          };
        }
        case 'task_snapshot': {
          const snapshot = envelope.event.snapshot;
          const isKnown = context.snapshots[snapshot.taskId] !== undefined;
          const conversationId = envelope.conversationId;
          const conversationTasks = conversationId
            ? {
                ...context.conversationTasks,
                [conversationId]: [
                  ...(context.conversationTasks[conversationId] ?? []).filter(
                    (taskId) => taskId !== snapshot.taskId
                  ),
                  snapshot.taskId
                ]
              }
            : context.conversationTasks;
          const existingSummary = conversationId
            ? context.conversations[conversationId]
            : undefined;
          const conversations =
            conversationId && existingSummary
              ? {
                  ...context.conversations,
                  [conversationId]: {
                    ...existingSummary,
                    activeTaskId: isTerminalTask(snapshot.state)
                      ? existingSummary.activeTaskId === snapshot.taskId
                        ? null
                        : existingSummary.activeTaskId
                      : snapshot.taskId
                  }
                }
              : context.conversations;
          return {
            ...base,
            conversations,
            snapshots: {
              ...context.snapshots,
              [snapshot.taskId]: snapshot
            },
            conversationTasks,
            taskOrder: isKnown
              ? context.taskOrder
              : [...context.taskOrder, snapshot.taskId],
            selectedTaskId: context.selectedTaskId ?? snapshot.taskId
          };
        }
        case 'task_output':
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              envelope.event.text,
              false
            )
          };
        case 'task_completed':
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              envelope.event.summary,
              false
            )
          };
        case 'task_failed':
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              envelope.event.message,
              true
            )
          };
        case 'task_stopped':
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              'The task was stopped.',
              false
            )
          };
        case 'permission_requested':
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              `${envelope.event.title}: ${envelope.event.detail}`,
              false
            )
          };
        case 'tool_started':
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              `Using ${envelope.event.name}…`,
              false
            )
          };
        case 'tool_completed': {
          const text =
            envelope.event.output.length > 0
              ? envelope.event.output
              : envelope.event.isError
                ? `${envelope.event.name} failed.`
                : `${envelope.event.name} completed.`;
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              text,
              envelope.event.isError
            )
          };
        }
        case 'update_available':
          return {
            ...base,
            availableUpdate: {
              version: envelope.event.version,
              tag: envelope.event.tag,
              releaseUrl: envelope.event.releaseUrl
            },
            updateStatus: 'idle',
            updateError: null
          };
        case 'update_installing':
          return {
            ...base,
            updateStatus: 'installing',
            updateError: null
          };
        case 'update_installed':
          return {
            ...base,
            updateStatus: 'installed',
            updateError: null
          };
        case 'update_failed':
          return {
            ...base,
            updateStatus: 'failed',
            updateError: envelope.event.message
          };
        case 'command_rejected':
          return {
            ...base,
            activities: appendActivity(
              context.activities,
              envelope.sequence,
              envelope.event.message,
              true
            )
          };
        case 'pong':
          return base;
      }
    }),
    requestConversationList: enqueueActions(({ context, enqueue }) => {
      if (!context.deviceId) return;
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          { kind: 'conversation_list' },
          null
        )
      });
    }),
    loadFirstConversation: enqueueActions(({ context, enqueue, event }) => {
      if (
        event.type !== 'agent.event.received' ||
        event.envelope.event.type !== 'conversation_list' ||
        !context.deviceId
      ) {
        return;
      }
      const first = event.envelope.event.conversations[0];
      if (
        !first ||
        (context.selectedConversationId !== null &&
          context.selectedConversationId !== first.conversationId)
      ) {
        return;
      }
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          {
            kind: 'conversation_load',
            conversationId: first.conversationId
          },
          null
        )
      });
    }),
    selectConversation: enqueueActions(({ context, enqueue, event }) => {
      if (
        (event.type !== 'conversation.selected' &&
          event.type !== 'conversation.loadRequested') ||
        !context.deviceId
      ) {
        return;
      }
      enqueue.assign({ selectedConversationId: event.conversationId });
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          {
            kind: 'conversation_load',
            conversationId: event.conversationId
          },
          null
        )
      });
    }),
    startNewConversation: enqueueActions(({ enqueue }) => {
      enqueue.assign({
        selectedConversationId: null,
        composer: ''
      });
    }),
    updateComposer: enqueueActions(({ enqueue, event }) => {
      if (event.type !== 'composer.changed') return;
      enqueue.assign({ composer: event.text });
    }),
    sendConversationMessage: enqueueActions(({ context, enqueue }) => {
      const text = context.composer.trim();
      if (!context.deviceId || text.length === 0) return;
      const conversationId =
        context.selectedConversationId ?? crypto.randomUUID();
      const taskId = crypto.randomUUID();
      const isNewConversation = context.selectedConversationId === null;
      enqueue.assign({
        composer: '',
        selectedConversationId: conversationId
      });
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          isNewConversation
            ? {
                kind: 'conversation_start',
                conversationId,
                text,
                title: null
              }
            : {
                kind: 'conversation_send',
                conversationId,
                text
              },
          taskId
        )
      });
    }),
    stopConversationTask: enqueueActions(({ context, enqueue }) => {
      if (!context.deviceId || !context.selectedConversationId) return;
      const taskIds =
        context.conversationTasks[context.selectedConversationId] ?? [];
      const activeTaskId = taskIds.find((taskId) => {
        const snapshot = context.snapshots[taskId];
        return snapshot && !isTerminalTask(snapshot.state);
      });
      if (!activeTaskId) return;
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          { kind: 'task_stop' },
          activeTaskId
        )
      });
    }),
    sendSubscribe: enqueueActions(({ context, enqueue }) => {
      if (!context.deviceId) return;
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          { kind: 'subscribe', afterSequence: context.lastSequence ?? 0 },
          null
        )
      });
    }),
    sendPing: enqueueActions(({ context, enqueue }) => {
      if (!context.deviceId) return;
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(context.deviceId, { kind: 'ping' }, null)
      });
    }),
    startTask: enqueueActions(({ context, enqueue }) => {
      const goal = context.goal.trim();
      if (!context.deviceId || goal.length === 0) return;
      const taskId = crypto.randomUUID();
      enqueue.assign({
        goal: '',
        selectedTaskId: taskId
      });
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          { kind: 'task_start', goal },
          taskId
        )
      });
    }),
    stopTask: enqueueActions(({ context, enqueue }) => {
      const taskId = context.selectedTaskId ?? context.taskOrder.at(-1);
      if (!context.deviceId || !taskId) return;
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          { kind: 'task_stop' },
          taskId
        )
      });
    }),
    installUpdate: enqueueActions(({ context, enqueue }) => {
      if (!context.deviceId || !context.availableUpdate) return;
      enqueue.assign({
        updateStatus: 'installing',
        updateError: null
      });
      enqueue.sendTo('signaling', {
        type: 'send',
        payload: encodeCommand(
          context.deviceId,
          { kind: 'update_install', tag: context.availableUpdate.tag },
          null
        )
      });
    }),
    dismissUpdate: assign({
      availableUpdate: null,
      updateStatus: 'idle',
      updateError: null
    }),
    prepareReconnect: assign(({ context }) => ({
      lastSequence: null,
      availableUpdate:
        context.updateStatus === 'installed'
          ? null
          : context.availableUpdate,
      updateStatus:
        context.updateStatus === 'installing' ||
        context.updateStatus === 'installed'
          ? 'idle'
          : context.updateStatus,
      updateError:
        context.updateStatus === 'failed' ? context.updateError : null
    })),
    setConnectionError: assign(({ event }) => {
      if (event.type !== 'socket.closed' && event.type !== 'socket.failed') {
        return {};
      }
      return { errorMessage: event.message };
    }),
    setSignalingError: assign(({ event }) => {
      if (event.type !== 'signaling.error') return {};
      return { errorMessage: event.message };
    }),
    clearError: assign({ errorMessage: null })
  }
}).createMachine({
  id: 'devices',
  initial: 'idle',
  context: ({ input }) => ({
    apiBaseUrl: input.apiBaseUrl,
    userId: input.userId,
    deviceId: input.deviceId,
    controllerId: input.controllerId ?? crypto.randomUUID(),
    controllerName: input.controllerName ?? 'Web browser',
    devices: [],
    conversations: {},
    conversationOrder: [],
    conversationMessages: {},
    conversationTasks: {},
    selectedConversationId: null,
    composer: '',
    conversationsLoaded: false,
    goal: '',
    snapshots: {},
    taskOrder: [],
    selectedTaskId: null,
    activities: [],
    lastSequence: null,
    errorMessage: null,
    availableUpdate: null,
    updateStatus: 'idle',
    updateError: null
  }),
  states: {
    idle: {
      on: {
        start: {
          target: 'active',
          actions: 'clearError'
        }
      }
    },
    active: {
      invoke: {
        id: 'signaling',
        src: 'signaling',
        input: ({ context }) => ({
          url: signalingUrl(
            context.apiBaseUrl,
            context.userId,
            context.controllerId,
            context.controllerName
          )
        })
      },
      initial: 'connecting',
      on: {
        'socket.closed': {
          target: '#devices.failed',
          actions: 'setConnectionError'
        },
        'socket.failed': {
          target: '#devices.failed',
          actions: 'setConnectionError'
        },
        'signaling.error': {
          actions: 'setSignalingError'
        }
      },
      states: {
        connecting: {
          on: {
            'socket.opened': {
              target: 'ready'
            }
          }
        },
        ready: {
          initial: 'resolving',
          states: {
            resolving: {
              always: [
                {
                  guard: ({ context }) => context.deviceId === null,
                  target: 'list'
                },
                { target: 'remote' }
              ]
            },
            list: {
              on: {
                'presence.received': {
                  actions: 'recordDevices'
                }
              }
            },
            remote: {
              initial: 'subscribing',
              entry: [
                'sendSubscribe',
                'requestConversationList',
                raise({ type: 'session.ping' }, { delay: 20_000 })
              ],
              on: {
                'session.ping': {
                  actions: [
                    'sendPing',
                    raise({ type: 'session.ping' }, { delay: 20_000 })
                  ]
                },
                'conversation.listRequested': {
                  actions: 'requestConversationList'
                },
                'conversation.loadRequested': {
                  actions: 'selectConversation'
                },
                'conversation.selected': {
                  actions: 'selectConversation'
                },
                'conversation.newRequested': {
                  actions: 'startNewConversation'
                },
                'composer.changed': {
                  actions: 'updateComposer'
                },
                'conversation.sendRequested': {
                  actions: 'sendConversationMessage'
                },
                'conversation.stopRequested': {
                  actions: 'stopConversationTask'
                },
                'goal.changed': {
                  actions: assign({
                    goal: ({ event }) => event.goal
                  })
                },
                'task.startRequested': {
                  actions: 'startTask'
                },
                'task.stopRequested': {
                  actions: 'stopTask'
                },
                'task.selected': {
                  actions: assign({
                    selectedTaskId: ({ event }) => event.taskId
                  })
                },
                'update.installRequested': {
                  actions: 'installUpdate'
                },
                'update.dismissed': {
                  actions: 'dismissUpdate'
                }
              },
              states: {
                subscribing: {
                  on: {
                    'agent.event.received': {
                      guard: ({ context, event }) =>
                        event.from.id === context.deviceId,
                      target: 'active',
                      actions: ['applyAgentEvent', 'loadFirstConversation']
                    },
                    'signaling.error': {
                      target: '#devices.failed',
                      actions: 'setSignalingError'
                    }
                  }
                },
                active: {
                  on: {
                    'agent.event.received': {
                      guard: ({ context, event }) =>
                        event.from.id === context.deviceId,
                      actions: ['applyAgentEvent', 'loadFirstConversation']
                    },
                    'signaling.error': {
                      target: '#devices.failed',
                      actions: 'setSignalingError'
                    }
                  }
                }
              }
            }
          }
        }
      }
    },
    failed: {
      on: {
        retry: {
          target: 'active',
          actions: ['clearError', 'prepareReconnect']
        }
      }
    }
  }
});

export type DevicesMachine = typeof devicesMachine;
export type DevicesSnapshot = SnapshotFrom<DevicesMachine>;
export type DevicesActorRef = ActorRefFrom<DevicesMachine>;
export type DevicesEvent = EventFromLogic<DevicesMachine>;