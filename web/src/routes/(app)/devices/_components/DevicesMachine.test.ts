import { createActor, fromCallback, waitFor } from 'xstate';
import { describe, expect, test } from 'vitest';
import {
  decodeServerFrame,
  devicesMachine,
  encodeCommand,
  type DaemonEventEnvelope,
  type DevicesMachineEvent
} from './DevicesMachine.js';

type SentSignal = { type: 'send'; payload: string };

function createDevicesActor(
  input: {
    deviceId: string | null;
    controllerId?: string;
  },
  sentSignals: SentSignal[] = []
) {
  const signaling = fromCallback<
    SentSignal,
    { url: string },
    DevicesMachineEvent
  >(({ receive }) => {
    receive((event) => {
      sentSignals.push(event);
    });
    return () => undefined;
  });
  const actor = createActor(
    devicesMachine.provide({ actors: { signaling } }),
    {
      input: {
        apiBaseUrl: 'http://localhost:8787',
        userId: 'user-1',
        deviceId: input.deviceId,
        controllerId: input.controllerId ?? 'web-1',
        controllerName: 'Web browser'
      }
    }
  ).start();
  return { actor, sentSignals };
}

function taskSnapshot(
  taskId: string,
  goal: string,
  state: 'queued' | 'running' | 'succeeded' = 'running'
) {
  return {
    taskId,
    goal,
    state,
    provider: 'fake-provider',
    stepCount: 2,
    toolCount: 1,
    message: null
  } as const;
}

function agentEvent(
  sequence: number,
  event: DaemonEventEnvelope['event'],
  taskId: string | null = null,
  conversationId: string | null = null
): DevicesMachineEvent {
  return {
    type: 'agent.event.received',
    from: {
      id: 'mac-1',
      role: 'desktop',
      name: 'Studio Mac',
      hostname: 'studio-mac.local'
    },
    envelope: {
      version: 1,
      sequence,
      taskId,
      conversationId,
      occurredAtMs: sequence * 1000,
      event
    }
  };
}

describe('DevicesMachine', () => {
  test('lists online desktop daemons and ignores controllers', async () => {
    const { actor } = createDevicesActor({ deviceId: null });
    actor.send({ type: 'start' });
    expect(actor.getSnapshot().matches({ active: 'connecting' })).toBe(true);

    actor.send({ type: 'socket.opened' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: 'list' } })
    );

    actor.send({
      type: 'presence.received',
      devices: [
        {
          id: 'phone-1',
          role: 'controller',
          name: 'Phone',
          hostname: 'phone.local'
        },
        {
          id: 'linux-1',
          role: 'desktop',
          name: 'zeta workstation',
          hostname: 'zeta.local'
        },
        {
          id: 'mac-1',
          role: 'desktop',
          name: 'Alpha Mac',
          hostname: 'alpha-mac.local'
        },
        {
          id: 'mac-1',
          role: 'desktop',
          name: 'Alpha Mac',
          hostname: 'alpha-mac.local'
        }
      ]
    });

    expect(
      actor.getSnapshot().context.devices.map((device) => device.id)
    ).toEqual(['mac-1', 'linux-1']);

    actor.send({ type: 'socket.closed', message: 'Network lost.' });
    await waitFor(actor, (snapshot) => snapshot.matches('failed'));
    expect(actor.getSnapshot().context.errorMessage).toBe('Network lost.');

    actor.send({ type: 'retry' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: 'connecting' })
    );
    expect(actor.getSnapshot().context.errorMessage).toBeNull();
  });

  test('subscribes to a daemon and tracks task snapshots and activity', async () => {
    const { actor, sentSignals } = createDevicesActor({
      deviceId: 'mac-1'
    });
    actor.send({ type: 'start' });
    actor.send({ type: 'socket.opened' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: { remote: 'subscribing' } } })
    );

    const subscribeFrame = JSON.parse(sentSignals[0]?.payload ?? '{}');
    expect(subscribeFrame).toMatchObject({
      type: 'agent.command',
      to: 'mac-1',
      payload: {
        command: { subscribe: { after_sequence: 0 } }
      }
    });

    actor.send(
      agentEvent(1, {
        type: 'task_snapshot',
        snapshot: taskSnapshot('task-1', 'Open Safari')
      })
    );
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: { remote: 'active' } } })
    );
    expect(actor.getSnapshot().context.selectedTaskId).toBe('task-1');
    expect(actor.getSnapshot().context.taskOrder).toEqual(['task-1']);
    expect(actor.getSnapshot().context.snapshots['task-1']?.goal).toBe(
      'Open Safari'
    );

    actor.send(
      agentEvent(2, { type: 'tool_started', callId: 'call-1', name: 'computer_use', arguments: {} })
    );
    actor.send(
      agentEvent(3, {
        type: 'tool_completed',
        callId: 'call-1',
        name: 'computer_use',
        output: 'Opened Safari.',
        isError: false
      })
    );
    expect(
      actor.getSnapshot().context.activities.map((activity) => activity.text)
    ).toEqual(['Using computer_use…', 'Opened Safari.']);

    actor.send({ type: 'goal.changed', goal: '  Open Notes  ' });
    actor.send({ type: 'task.startRequested' });
    const startFrame = JSON.parse(sentSignals.at(-1)?.payload ?? '{}');
    expect(startFrame).toMatchObject({
      type: 'agent.command',
      to: 'mac-1',
      payload: {
        command: { task_start: { goal: 'Open Notes' } }
      }
    });
    const newTaskId = actor.getSnapshot().context.selectedTaskId;
    expect(newTaskId).not.toBe('task-1');
    expect(actor.getSnapshot().context.goal).toBe('');

    actor.send({ type: 'task.stopRequested' });
    const stopFrame = JSON.parse(sentSignals.at(-1)?.payload ?? '{}');
    expect(stopFrame).toMatchObject({
      to: 'mac-1',
      payload: {
        task_id: newTaskId,
        command: 'task_stop'
      }
    });
  });

  test('ignores events from other daemons', async () => {
    const { actor } = createDevicesActor({ deviceId: 'mac-1' });
    actor.send({ type: 'start' });
    actor.send({ type: 'socket.opened' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: { remote: 'subscribing' } } })
    );

    actor.send({
      type: 'agent.event.received',
      from: {
        id: 'other-mac',
        role: 'desktop',
        name: 'Other Mac',
        hostname: 'other-mac.local'
      },
      envelope: {
        version: 1,
        sequence: 9,
        taskId: 'other-task',
        conversationId: null,
        occurredAtMs: 9000,
        event: {
          type: 'task_snapshot',
          snapshot: taskSnapshot('other-task', 'Do not show this')
        }
      }
    });

    expect(actor.getSnapshot().context.taskOrder).toEqual([]);
  });

  test('decodes daemon event payloads from the wire contract', () => {
    const frame = decodeServerFrame({
      type: 'agent.event',
      from: {
        id: 'mac-1',
        role: 'desktop',
        name: 'Studio Mac',
        hostname: 'studio-mac.local'
      },
      payload: {
        version: 1,
        sequence: 7,
        task_id: 'task-1',
        occurred_at_ms: 1234,
        event: { task_output: { text: 'Hello from the daemon.' } }
      }
    });

    expect(frame).toEqual({
      type: 'agent.event.received',
      from: {
        id: 'mac-1',
        role: 'desktop',
        name: 'Studio Mac',
        hostname: 'studio-mac.local'
      },
      envelope: {
        version: 1,
        sequence: 7,
        taskId: 'task-1',
        conversationId: null,
        occurredAtMs: 1234,
        event: { type: 'task_output', text: 'Hello from the daemon.' }
      }
    });

    expect(
      decodeServerFrame({
        type: 'agent.event',
        from: {
          id: 'mac-1',
          role: 'desktop',
          name: 'Studio Mac',
          hostname: 'studio-mac.local'
        },
        payload: {
          version: 1,
          sequence: 8,
          task_id: null,
          occurred_at_ms: 1235,
          event: 'task_stopped'
        }
      })
    ).toMatchObject({
      type: 'agent.event.received',
      envelope: { event: { type: 'task_stopped' } }
    });

    expect(
      decodeServerFrame({
        type: 'presence',
        devices: [{ id: 'mac-1', role: 'desktop', name: 'Studio Mac' }]
      })
    ).toEqual({
      type: 'presence.received',
      devices: [
        {
          id: 'mac-1',
          role: 'desktop',
          name: 'Studio Mac',
          hostname: 'Studio Mac'
        }
      ]
    });
  });

  test('encodes commands with the Rust externally tagged shape', () => {
    const frame = JSON.parse(
      encodeCommand(
        'mac-1',
        { kind: 'task_start', goal: 'Open Safari' },
        'task-1'
      )
    );

    expect(frame).toMatchObject({
      type: 'agent.command',
      to: 'mac-1',
      payload: {
        version: 1,
        task_id: 'task-1',
        command: { task_start: { goal: 'Open Safari' } }
      }
    });
    expect(typeof frame.payload.command_id).toBe('string');
    expect(typeof frame.payload.issued_at_ms).toBe('number');
  });

  test('decodes update availability and install progress events', () => {
    const from = {
      id: 'mac-1',
      role: 'desktop',
      name: 'Studio Mac',
      hostname: 'studio-mac.local'
    };
    const envelope = (event: unknown) => ({
      version: 1,
      sequence: 20,
      task_id: null,
      occurred_at_ms: 2000,
      event
    });

    expect(
      decodeServerFrame({
        type: 'agent.event',
        from,
        payload: envelope({
          update_available: {
            version: '1.4.0',
            tag: 'daemon-v80',
            release_url: 'https://github.com/example/releases/tag/daemon-v80'
          }
        })
      })
    ).toMatchObject({
      type: 'agent.event.received',
      envelope: {
        event: {
          type: 'update_available',
          version: '1.4.0',
          tag: 'daemon-v80',
          releaseUrl: 'https://github.com/example/releases/tag/daemon-v80'
        }
      }
    });

    expect(
      decodeServerFrame({
        type: 'agent.event',
        from,
        payload: envelope({ update_installing: { version: '1.4.0' } })
      })
    ).toMatchObject({
      type: 'agent.event.received',
      envelope: { event: { type: 'update_installing', version: '1.4.0' } }
    });

    expect(
      decodeServerFrame({
        type: 'agent.event',
        from,
        payload: envelope({ update_installed: { version: '1.4.0' } })
      })
    ).toMatchObject({
      type: 'agent.event.received',
      envelope: { event: { type: 'update_installed', version: '1.4.0' } }
    });

    expect(
      decodeServerFrame({
        type: 'agent.event',
        from,
        payload: envelope({
          update_failed: { message: 'Checksum verification failed.' }
        })
      })
    ).toMatchObject({
      type: 'agent.event.received',
      envelope: {
        event: {
          type: 'update_failed',
          message: 'Checksum verification failed.'
        }
      }
    });
  });

  test('tracks update availability, installs it, and resets after reconnect', async () => {
    const { actor, sentSignals } = createDevicesActor({ deviceId: 'mac-1' });
    actor.send({ type: 'start' });
    actor.send({ type: 'socket.opened' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: { remote: 'subscribing' } } })
    );

    actor.send(
      agentEvent(30, {
        type: 'update_available',
        version: '1.4.0',
        tag: 'daemon-v80',
        releaseUrl: 'https://github.com/example/releases/tag/daemon-v80'
      })
    );
    expect(actor.getSnapshot().context.availableUpdate).toMatchObject({
      version: '1.4.0',
      tag: 'daemon-v80'
    });

    actor.send({ type: 'update.installRequested' });
    expect(actor.getSnapshot().context.updateStatus).toBe('installing');
    const installFrame = JSON.parse(sentSignals.at(-1)?.payload ?? '{}');
    expect(installFrame).toMatchObject({
      type: 'agent.command',
      to: 'mac-1',
      payload: {
        version: 1,
        task_id: null,
        command: { update_install: { tag: 'daemon-v80' } }
      }
    });

    actor.send(
      agentEvent(31, { type: 'update_installed', version: '1.4.0' })
    );
    expect(actor.getSnapshot().context.updateStatus).toBe('installed');

    actor.send({ type: 'socket.closed', message: 'Daemon restarting.' });
    await waitFor(actor, (snapshot) => snapshot.matches('failed'));
    actor.send({ type: 'retry' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: 'connecting' })
    );
    expect(actor.getSnapshot().context.availableUpdate).toBeNull();
    expect(actor.getSnapshot().context.updateStatus).toBe('idle');
    expect(actor.getSnapshot().context.lastSequence).toBeNull();
  });

  test('dismisses an available update', async () => {
    const { actor } = createDevicesActor({ deviceId: 'mac-1' });
    actor.send({ type: 'start' });
    actor.send({ type: 'socket.opened' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: { remote: 'subscribing' } } })
    );
    actor.send(
      agentEvent(40, {
        type: 'update_available',
        version: '1.4.0',
        tag: 'daemon-v80',
        releaseUrl: 'https://github.com/example/releases/tag/daemon-v80'
      })
    );
    actor.send({ type: 'update.dismissed' });
    expect(actor.getSnapshot().context.availableUpdate).toBeNull();
    expect(actor.getSnapshot().context.updateStatus).toBe('idle');
  });

  test('decodes remote conversation events from the daemon wire contract', () => {
    const from = {
      id: 'mac-1',
      role: 'desktop',
      name: 'Studio Mac',
      hostname: 'studio-mac.local'
    };
    const created = decodeServerFrame({
      type: 'agent.event',
      from,
      payload: {
        version: 1,
        sequence: 50,
        task_id: null,
        conversation_id: 'conversation-1',
        occurred_at_ms: 5000,
        event: {
          conversation_created: {
            conversation: {
              conversation_id: 'conversation-1',
              title: 'Check the deployment',
              created_at_ms: 4000,
              updated_at_ms: 5000,
              message_count: 0,
              active_task_id: null
            }
          }
        }
      }
    });
    expect(created).toMatchObject({
      type: 'agent.event.received',
      envelope: {
        conversationId: 'conversation-1',
        event: {
          type: 'conversation_created',
          conversation: {
            conversationId: 'conversation-1',
            title: 'Check the deployment'
          }
        }
      }
    });

    const message = decodeServerFrame({
      type: 'agent.event',
      from,
      payload: {
        version: 1,
        sequence: 51,
        task_id: 'task-1',
        conversation_id: 'conversation-1',
        occurred_at_ms: 5100,
        event: {
          conversation_message: {
            message: {
              message_id: 'message-1',
              conversation_id: 'conversation-1',
              task_id: 'task-1',
              role: 'assistant',
              text: 'The deployment is healthy.',
              created_at_ms: 5100
            }
          }
        }
      }
    });
    expect(message).toMatchObject({
      type: 'agent.event.received',
      envelope: {
        event: {
          type: 'conversation_message',
          message: {
            messageId: 'message-1',
            role: 'assistant',
            text: 'The deployment is healthy.'
          }
        }
      }
    });
  });

  test('lists conversations, continues the selected conversation, and starts a new one', async () => {
    const { actor, sentSignals } = createDevicesActor({ deviceId: 'mac-1' });
    actor.send({ type: 'start' });
    actor.send({ type: 'socket.opened' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: { remote: 'subscribing' } } })
    );

    const listRequest = JSON.parse(sentSignals[1]?.payload ?? '{}');
    expect(listRequest).toMatchObject({
      payload: { command: 'conversation_list' }
    });

    actor.send(
      agentEvent(60, {
        type: 'conversation_list',
        conversations: [
          {
            conversationId: 'conversation-1',
            title: 'Check the deployment',
            createdAtMs: 1000,
            updatedAtMs: 2000,
            messageCount: 2,
            activeTaskId: null
          }
        ]
      })
    );
    await waitFor(actor, (snapshot) =>
      snapshot.matches({ active: { ready: { remote: 'active' } } })
    );
    expect(actor.getSnapshot().context.selectedConversationId).toBe(
      'conversation-1'
    );
    expect(actor.getSnapshot().context.conversationsLoaded).toBe(true);
    const loadFrame = JSON.parse(sentSignals.at(-1)?.payload ?? '{}');
    expect(loadFrame).toMatchObject({
      payload: {
        command: {
          conversation_load: { conversation_id: 'conversation-1' }
        }
      }
    });

    actor.send({
      type: 'composer.changed',
      text: '  What changed?  '
    });
    actor.send({ type: 'conversation.sendRequested' });
    const sendFrame = JSON.parse(sentSignals.at(-1)?.payload ?? '{}');
    expect(sendFrame).toMatchObject({
      payload: {
        command: {
          conversation_send: {
            conversation_id: 'conversation-1',
            text: 'What changed?'
          }
        }
      }
    });
    expect(actor.getSnapshot().context.composer).toBe('');

    actor.send({ type: 'conversation.newRequested' });
    actor.send({
      type: 'composer.changed',
      text: 'Plan the release'
    });
    actor.send({ type: 'conversation.sendRequested' });
    const startFrame = JSON.parse(sentSignals.at(-1)?.payload ?? '{}');
    expect(startFrame).toMatchObject({
      payload: {
        command: {
          conversation_start: {
            text: 'Plan the release',
            title: null
          }
        }
      }
    });
    const conversationId =
      startFrame.payload.command.conversation_start.conversation_id;
    expect(conversationId).toEqual(expect.any(String));
    expect(startFrame.payload.task_id).toEqual(expect.any(String));

    actor.send(
      agentEvent(
        61,
        {
          type: 'conversation_created',
          conversation: {
            conversationId,
            title: 'Plan the release',
            createdAtMs: 3000,
            updatedAtMs: 3000,
            messageCount: 0,
            activeTaskId: startFrame.payload.task_id
          }
        },
        null,
        conversationId
      )
    );
    actor.send(
      agentEvent(
        62,
        {
          type: 'conversation_message',
          message: {
            messageId: 'message-1',
            conversationId,
            taskId: startFrame.payload.task_id,
            role: 'user',
            text: 'Plan the release',
            createdAtMs: 3000
          }
        },
        startFrame.payload.task_id,
        conversationId
      )
    );
    expect(
      actor.getSnapshot().context.conversationMessages[conversationId]
    ).toHaveLength(1);
  });
});