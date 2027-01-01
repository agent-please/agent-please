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

export type DaemonEvent =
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
  occurredAtMs: number;
  event: DaemonEvent;
};

type ControllerCommand =
  | { kind: 'subscribe'; afterSequence: number }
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

function decodeDaemonEvent(value: unknown): DaemonEvent | null {
  if (value === 'task_stopped') return { type: 'task_stopped' };
  if (value === 'pong') return { type: 'pong' };
  if (!isRecord(value)) return null;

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
        case 'task_snapshot': {
          const snapshot = envelope.event.snapshot;
          const isKnown = context.snapshots[snapshot.taskId] !== undefined;
          return {
            ...base,
            snapshots: {
              ...context.snapshots,
              [snapshot.taskId]: snapshot
            },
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
                raise({ type: 'session.ping' }, { delay: 20_000 })
              ],
              on: {
                'session.ping': {
                  actions: [
                    'sendPing',
                    raise({ type: 'session.ping' }, { delay: 20_000 })
                  ]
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
                      actions: 'applyAgentEvent'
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
                      actions: 'applyAgentEvent'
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