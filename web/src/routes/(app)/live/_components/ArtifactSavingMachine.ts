import { assign, fromPromise, setup, waitFor, type ActorRefFrom } from 'xstate';
import type { ConversationRecord, conversationStorageMachine } from '#lib/ConversationStorageMachine.js';
import type { LiveToolCall, LiveToolResponse } from '#lib/LiveConversationMachine.js';

export const artifactSavingMachine = setup({
  types: {
    input: {} as {
      storage?: ActorRefFrom<typeof conversationStorageMachine>;
      respond: (response: LiveToolResponse) => void;
    },
    context: {} as {
      storage?: ActorRefFrom<typeof conversationStorageMachine>;
      respond: (response: LiveToolResponse) => void;
      request: { call: LiveToolCall; record: ConversationRecord; filename: string; content: string } | null;
    },
    events: {} as
      | { type: 'requested'; call: LiveToolCall; record: ConversationRecord | null }
      | { type: 'chooseFolder' }
      | { type: 'declined' }
      | { type: 'ended' }
  },
  actors: {
    save: fromPromise(async ({ input, signal }: {
      input: {
        storage: ActorRefFrom<typeof conversationStorageMachine>;
        record: ConversationRecord;
        filename: string;
        content: string;
        call: LiveToolCall;
      };
      signal: AbortSignal;
    }) => {
      const snapshot = await waitFor(input.storage, (snapshot) =>
        snapshot.matches('workingDirectory') || snapshot.matches('managed') || snapshot.matches('permissionRequired'),
        { signal }
      );
      const store = snapshot.context.activeStore;
      if (!snapshot.matches('workingDirectory') || !store?.saveArtifact) {
        throw new Error(snapshot.context.errorMessage ?? 'No working folder was selected.');
      }
      signal.throwIfAborted();
      await store.saveArtifact(input.record, input.filename, input.content, input.call.name === 'update_artifact');
    })
  }
}).createMachine({
  id: 'artifactSaving',
  context: ({ input }) => ({ ...input, request: null }),
  initial: 'idle',
  on: {
    ended: { target: '.idle', actions: assign({ request: null }) },
    requested: {
      actions: ({ context, event }) => context.respond({
        name: event.call.name, callId: event.call.callId, contentId: event.call.contentId,
        response: { status: 'error', error: 'Another artifact save is already pending.' }
      })
    }
  },
  states: {
    idle: {
      on: {
        requested: [
          {
            guard: ({ event }) => event.record !== null && typeof event.call.arguments.filename === 'string' &&
              /^[A-Za-z0-9][A-Za-z0-9._ -]{0,119}$/.test(event.call.arguments.filename) &&
              !/[. ]$/.test(event.call.arguments.filename) && typeof event.call.arguments.content === 'string',
            target: 'checking',
            actions: assign({ request: ({ event }) => {
              const { filename, content } = event.call.arguments;
              return event.record && typeof filename === 'string' && typeof content === 'string'
                ? { call: event.call, record: event.record, filename, content } : null;
            } })
          },
          {
            actions: ({ context, event }) => context.respond({
              name: event.call.name, callId: event.call.callId, contentId: event.call.contentId,
              response: { status: 'error', error: 'An active conversation, a valid filename, and text content are required.' }
            })
          }
        ]
      }
    },
    checking: {
      always: [
        { guard: ({ context }) => context.storage?.getSnapshot().matches('workingDirectory') === true, target: 'saving' },
        { target: 'awaitingFolder' }
      ]
    },
    awaitingFolder: {
      on: {
        chooseFolder: {
          guard: ({ context }) => context.storage !== undefined,
          target: 'saving',
          actions: ({ context }) => {
            const snapshot = context.storage?.getSnapshot();
            if (snapshot?.matches('permissionRequired') && snapshot.context.pendingWorkingDirectory) {
              context.storage?.send({ type: 'workingDirectory.permissionRequested' });
            } else if (snapshot?.matches('managed') || snapshot?.matches('permissionRequired')) {
              context.storage?.send({ type: 'workingDirectory.selectionRequested' });
            }
          }
        },
        declined: {
          target: 'idle',
          actions: [({ context }) => {
            const request = context.request;
            if (request) context.respond({
              name: request.call.name, callId: request.call.callId, contentId: request.call.contentId,
              response: { status: 'cancelled', error: 'The user did not grant working-folder access.' }
            });
          }, assign({ request: null })]
        }
      }
    },
    saving: {
      invoke: {
        src: 'save',
        input: ({ context }) => {
          if (!context.request || !context.storage) throw new Error('A working-folder request is required.');
          return { ...context.request, storage: context.storage };
        },
        onDone: {
          target: 'idle',
          actions: [({ context }) => {
            const request = context.request;
            if (request) context.respond({
              name: request.call.name, callId: request.call.callId, contentId: request.call.contentId,
              response: { status: 'ok', filename: request.filename }
            });
          }, assign({ request: null })]
        },
        onError: {
          target: 'idle',
          actions: [({ context, event }) => {
            const request = context.request;
            if (request) context.respond({
              name: request.call.name, callId: request.call.callId, contentId: request.call.contentId,
              response: { status: 'error', error: event.error instanceof Error ? event.error.message : String(event.error) }
            });
          }, assign({ request: null })]
        }
      }
    }
  }
});
