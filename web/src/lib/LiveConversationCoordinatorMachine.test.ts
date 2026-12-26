import { createActor, fromCallback, waitFor } from 'xstate';
import { describe, expect, test } from 'vitest';
import {
  liveConversationCoordinatorMachine,
  liveConversationMachine,
  type LiveConversationPorts
} from './LiveConversationMachine.js';
import type { LiveConversationEvent } from './LiveConversationMachine.js';

function ports(): LiveConversationPorts {
  return {
    getUserMedia: async () => {
      throw new Error('Not used.');
    },
    createAudioContext: () => {
      throw new Error('Not used.');
    },
    prepareWebRtcSession: async () => {
      throw new Error('Not used.');
    },
    createLiveSession: async () => {
      throw new Error('Not used.');
    },
    openTransport: async () => {
      throw new Error('Not used.');
    },
    saveConversation: async () => undefined,
    now: () => 1_000
  };
}

function harness() {
  const received: unknown[] = [];
  const childActor = fromCallback<
    import('./LiveConversationMachine.js').LiveConversationActorCommand,
    { userId: string; ports: LiveConversationPorts },
    LiveConversationEvent
  >(({ receive }) => {
    receive((event) => received.push(event));
  });
  const coordinator = createActor(
    liveConversationCoordinatorMachine.provide({
      actors: {
        liveConversation: liveConversationMachine.provide({
          actors: { liveConversation: childActor }
        })
      }
    }),
    {
      input: { userId: 'user-id', ports: ports() }
    }
  ).start();
  return { coordinator, received };
}

function session(provider: 'vertex-gemini' = 'vertex-gemini') {
  return {
    sessionId: `${provider}-session`,
    provider,
    transport: {
      type: 'relay.websocket' as const,
      url: 'wss://relay.example.com'
    }
  };
}

async function makeListening(
  coordinator: ReturnType<typeof harness>['coordinator']
) {
  await waitFor(coordinator, (state) =>
    state.matches('ongoing')
  );
  const actor = coordinator.getSnapshot().context.actor;
  if (!actor) throw new Error('Expected a live conversation actor.');
  actor.send({ type: 'permission.granted' });
  await waitFor(actor, (state) =>
    state.matches('creatingSession')
  );
  actor.send({ type: 'session.created', session: session() });
  await waitFor(actor, (state) => state.matches('connecting'));
  actor.send({ type: 'transport.opened' });
  await waitFor(actor, (state) => state.matches('listening'));
  await waitFor(coordinator, (state) =>
    state.context.liveSnapshot?.matches('listening') ?? false
  );
  return actor;
}

describe('live conversation coordinator', () => {
  test('opens a conversation and tracks its child state', async () => {
    const { coordinator } = harness();

    coordinator.send({ type: 'open' });
    const actor = await makeListening(coordinator);

    expect(
      coordinator.getSnapshot().context.actor
    ).toBe(actor);
    expect(
      coordinator.getSnapshot().context.liveSnapshot?.context.sessionId
    ).toBe('vertex-gemini-session');
  });

  test('continuing the same conversation reuses the actor', async () => {
    const { coordinator } = harness();
    coordinator.send({ type: 'open' });
    const actor = await makeListening(coordinator);

    coordinator.send({
      type: 'continue',
      conversation: {
        id: 'vertex-gemini-session', userId: 'user-id', title: 'Earlier context', provider: 'vertex-gemini',
        createdAt: 1, updatedAt: 2, messageCount: 0, messages: []
      }
    });

    expect(
      coordinator.getSnapshot().context.actor
    ).toBe(actor);
  });

  test('opening never exposes a transient ended state', async () => {
    const { coordinator } = harness();
    const states: string[] = [];
    coordinator.subscribe((state) => states.push(state.value));

    coordinator.send({ type: 'open' });

    await waitFor(coordinator, (state) =>
      state.matches('ongoing')
    );
    expect(states).not.toContain('ended');
  });

  test('child termination ends the coordinator and session end clears it', async () => {
    const { coordinator } = harness();
    coordinator.send({ type: 'open' });
    const actor = await makeListening(coordinator);

    actor.send({ type: 'conversation.end' });
    await waitFor(coordinator, (state) => state.matches('ended'));
    expect(
      coordinator.getSnapshot().context.liveSnapshot?.matches('ended')
    ).toBe(true);

    coordinator.send({ type: 'session.ended' });
    await waitFor(coordinator, (state) => state.matches('idle'));
    expect(coordinator.getSnapshot().context.actor).toBeNull();
    expect(coordinator.getSnapshot().context.liveSnapshot).toBeNull();
  });

  test('continuing another conversation ends the previous actor', async () => {
    const { coordinator } = harness();
    coordinator.send({ type: 'open' });
    const previous = await makeListening(coordinator);

    coordinator.send({
      type: 'continue',
      conversation: {
        id: 'different-conversation', userId: 'user-id', title: 'Earlier context', provider: 'vertex-gemini',
        createdAt: 1, updatedAt: 2, messageCount: 1,
        messages: [{ id: 'earlier', role: 'user', text: 'Earlier context', timestamp: 1 }]
      }
    });

    await waitFor(coordinator, (state) =>
      state.context.actor !== null &&
      state.context.actor !== previous
    );
    expect(previous.getSnapshot().matches('ended')).toBe(true);
    expect(
      coordinator.getSnapshot().context.liveSnapshot?.context.pendingContext
    ).toContain('Earlier context');
    const resumed = coordinator.getSnapshot().context.liveSnapshot?.context;
    expect(resumed?.transcripts.map(({ text }) => text)).toEqual(['Earlier context']);
    expect(resumed?.conversationIdentifier).toBe('different-conversation');
    expect(resumed?.conversationStartedAt).toBe(1);
  });
});