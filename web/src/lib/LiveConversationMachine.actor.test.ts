import { createActor, waitFor } from 'xstate';
import { describe, expect, test, vi } from 'vitest';
import {
  liveConversationMachine,
  type LiveConversationPorts,
  type LiveTransportConnection,
  type LiveTransportOpenInput,
  type PreparedWebRtcSession,
  type LiveSessionResponse,
  type LiveTransportEvent
} from './LiveConversationMachine.js';

const webRtcSession: LiveSessionResponse = {
  sessionId: 'session-1',
  provider: 'azure-gpt-live',
  transport: { type: 'webrtc', sdpAnswer: 'v=0 answer' }
};

function createHarness() {
  const track = {
    enabled: true,
    stop: vi.fn()
  };
  const mediaStream = {
    getTracks: () => [track],
    getAudioTracks: () => [track]
  } as unknown as MediaStream;
  const audioContext = {
    state: 'running',
    resume: vi.fn(async () => undefined)
  } as unknown as AudioContext;

  let transportInput: LiveTransportOpenInput | null = null;
  const connection: LiveTransportConnection = {
    provider: 'azure-gpt-live',
    usesPcmAudio: false,
    connect: vi.fn(async () => {
      transportInput?.onEvent({ type: 'opened' });
    }),
    sendAudio: vi.fn(),
    sendText: vi.fn(),
    sendToolResponse: vi.fn(),
    interrupt: vi.fn(async () => undefined),
    end: vi.fn(async () => undefined),
    close: vi.fn()
  };
  const preparation: PreparedWebRtcSession = {
    offer: 'v=0 offer',
    open: vi.fn(async () => connection),
    close: vi.fn()
  };
  const ports: LiveConversationPorts = {
    getUserMedia: vi.fn(async () => mediaStream),
    createAudioContext: vi.fn(() => audioContext),
    prepareWebRtcSession: vi.fn(async () => preparation),
    createLiveSession: vi.fn(async () => ({
      kind: 'created' as const,
      session: webRtcSession
    })),
    openTransport: vi.fn(async (input: LiveTransportOpenInput) => {
      transportInput = input;
      return connection;
    }),
    saveConversation: vi.fn(async () => {}),
    now: () => 1_000
  };

  const actor = createActor(liveConversationMachine, {
    input: { userId: 'user-id', ports }
  }).start();

  return {
    actor,
    track,
    connection,
    ports,
    transportInput: () => transportInput,
    emitTransport(event: LiveTransportEvent) {
      transportInput?.onEvent(event);
    }
  };
}

async function startToListening(
  harness: ReturnType<typeof createHarness>
) {
  harness.actor.send({ type: 'conversation.start' });
  await waitFor(harness.actor, (state) => state.matches('listening'));
}

describe('live conversation actor', () => {
  test('exposes mute and hangup controls through Media Session', async () => {
    const handlers = new Map<string, (() => void) | null>();
    const mediaSession = {
      metadata: null as unknown,
      playbackState: 'none',
      setActionHandler: vi.fn(
        (action: string, handler: (() => void) | null) => {
          if (handler) {
            handlers.set(action, handler);
          } else {
            handlers.delete(action);
          }
        }
      ),
      setMicrophoneActive: vi.fn(async () => undefined)
    };
    vi.stubGlobal('navigator', { mediaSession });
    vi.stubGlobal(
      'MediaMetadata',
      class {
        constructor(init: Record<string, unknown>) {
          Object.assign(this, init);
        }
      }
    );

    try {
      const harness = createHarness();
      await startToListening(harness);

      expect(mediaSession.metadata).toMatchObject({
        title: 'Agent P is in a live conversation',
        artist: 'Listening'
      });
      expect(mediaSession.playbackState).toBe('playing');
      expect(handlers.has('togglemicrophone')).toBe(true);
      expect(handlers.has('hangup')).toBe(true);

      harness.actor.send({ type: 'conversation.muteToggled' });
      await waitFor(harness.actor, (state) => state.context.muted);
      expect(mediaSession.setMicrophoneActive).toHaveBeenLastCalledWith(false);

      handlers.get('togglemicrophone')?.();
      await waitFor(harness.actor, (state) => !state.context.muted);
      expect(mediaSession.setMicrophoneActive).toHaveBeenLastCalledWith(true);

      handlers.get('hangup')?.();
      await waitFor(harness.actor, (state) => state.matches('ended'));
      expect(mediaSession.metadata).toBeNull();
      expect(mediaSession.playbackState).toBe('none');
      expect(handlers.has('hangup')).toBe(false);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  test('creates a session with the prepared SDP offer and connects', async () => {
    const harness = createHarness();
    await startToListening(harness);

    expect(harness.ports.createLiveSession).toHaveBeenCalledWith(
      expect.objectContaining({
        userId: 'user-id',
        request: expect.objectContaining({ sdpOffer: 'v=0 offer' })
      })
    );
    expect(harness.transportInput()?.webRtcPreparation).not.toBeNull();
    expect(harness.connection.connect).toHaveBeenCalledTimes(1);
  });

  test('stops microphone tracks and closes the transport on end', async () => {
    const harness = createHarness();
    await startToListening(harness);

    harness.actor.send({ type: 'conversation.end' });
    await waitFor(harness.actor, (state) => state.matches('ended'));

    expect(harness.track.stop).toHaveBeenCalledTimes(1);
    expect(harness.connection.close).toHaveBeenCalledTimes(1);
  });

  test('mutes and unmutes the microphone track', async () => {
    const harness = createHarness();
    await startToListening(harness);

    harness.actor.send({ type: 'conversation.muteToggled' });
    await waitFor(harness.actor, () => harness.track.enabled === false);

    harness.actor.send({ type: 'conversation.muteToggled' });
    await waitFor(harness.actor, () => harness.track.enabled === true);

    harness.actor.send({ type: 'conversation.end' });
    await waitFor(harness.actor, (state) => state.matches('ended'));
  });

  test('sends raw transport messages to the machine', async () => {
    const harness = createHarness();
    await startToListening(harness);

    harness.emitTransport({
      type: 'message',
      payload: new TextEncoder().encode(
        JSON.stringify({ type: 'audio', audio: 'AQID' })
      )
    });
    await waitFor(harness.actor, (state) => state.matches('speaking'));

    expect(
      harness.actor.getSnapshot().context.assistantAudioStarted
    ).toBe(true);
  });
});