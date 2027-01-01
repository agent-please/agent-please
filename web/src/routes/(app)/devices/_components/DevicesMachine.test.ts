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
  taskId: string | null = null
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
});