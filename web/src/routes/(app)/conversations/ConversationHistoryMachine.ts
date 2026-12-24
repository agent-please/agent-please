import { assign, fromPromise, setup, waitFor } from 'xstate';
import {
  type ConversationRecord,
  type ConversationStore,
  type ConversationSummary
} from '../../_components/LiveConversationMachine.js';
import type { ConversationStorageActor } from '../../_components/ConversationStorageMachine.js';

export const continuationContextStorageKey =
  'agent-please:continuation-context';
export const continuationConversationIDStorageKey =
  'agent-please:continuation-conversation-id';

export type ConversationHistoryInput = {
  userId: string;
  conversationId?: string;
  store?: ConversationStore;
  storageActor?: ConversationStorageActor;
};

type ConversationHistoryContext = {
  userId: string;
  store: ConversationStore | null;
  storageActor: ConversationStorageActor | null;
  selectedId: string | null;
  conversations: ConversationSummary[];
  selected: ConversationRecord | null;
  errorMessage: string | null;
};

type ConversationHistoryEvent =
  | { type: 'refresh' }
  | { type: 'open'; conversationId: string }
  | { type: 'back' }
  | { type: 'delete'; conversationId: string };

type LoadResult = {
  conversations: ConversationSummary[];
  selected: ConversationRecord | null;
};

export const conversationHistoryMachine = setup({
  types: {
    context: {} as ConversationHistoryContext,
    input: {} as ConversationHistoryInput,
    events: {} as ConversationHistoryEvent
  },
  actors: {
    load: fromPromise<LoadResult, ConversationHistoryContext>(
      async ({ input }) => {
        let storageSnapshot = input.storageActor?.getSnapshot();
        if (
          input.storageActor &&
          storageSnapshot?.matches('restoring')
        ) {
          storageSnapshot = await waitFor(
            input.storageActor,
            (snapshot) => !snapshot.matches('restoring')
          );
        }
        const store =
          storageSnapshot?.context.activeStore ?? input.store;
        if (!store) {
          throw new Error(
            'Reconnect the working folder in Settings to load conversations.'
          );
        }
        const [conversations, selected] = await Promise.all([
          store.list(input.userId),
          input.selectedId
            ? store.load(input.userId, input.selectedId)
            : Promise.resolve(null)
        ]);
        return { conversations, selected };
      }
    ),
    loadOne: fromPromise<
      ConversationRecord | null,
      {
        store: ConversationStore | null;
        storageActor: ConversationStorageActor | null;
        userId: string;
        conversationId: string;
      }
    >(async ({ input }) => {
      let storageSnapshot = input.storageActor?.getSnapshot();
      if (
        input.storageActor &&
        storageSnapshot?.matches('restoring')
      ) {
        storageSnapshot = await waitFor(
          input.storageActor,
          (snapshot) => !snapshot.matches('restoring')
        );
      }
      const store =
        storageSnapshot?.context.activeStore ?? input.store;
      if (!store) {
        throw new Error(
          'Reconnect the working folder in Settings to load conversations.'
        );
      }
      return store.load(input.userId, input.conversationId);
    }),
    delete: fromPromise<
      void,
      {
        store: ConversationStore | null;
        storageActor: ConversationStorageActor | null;
        userId: string;
        conversationId: string;
      }
    >(async ({ input }) => {
      let storageSnapshot = input.storageActor?.getSnapshot();
      if (
        input.storageActor &&
        storageSnapshot?.matches('restoring')
      ) {
        storageSnapshot = await waitFor(
          input.storageActor,
          (snapshot) => !snapshot.matches('restoring')
        );
      }
      const store =
        storageSnapshot?.context.activeStore ?? input.store;
      if (!store) {
        throw new Error(
          'Reconnect the working folder in Settings to delete conversations.'
        );
      }
      await store.delete(input.userId, input.conversationId);
    })
  }
}).createMachine({
  id: 'conversationHistory',
  context: ({ input }) => ({
    userId: input.userId,
    store: input.store ?? null,
    storageActor: input.storageActor ?? null,
    selectedId: input.conversationId ?? null,
    conversations: [],
    selected: null,
    errorMessage: null
  }),
  initial: 'loading',
  states: {
    resolvingInitial: {
      always: [
        {
          guard: ({ context }) => context.selected !== null,
          target: 'detail'
        },
        {
          guard: ({ context }) => context.selectedId !== null,
          target: 'missing'
        },
        { target: 'ready' }
      ]
    },
    resolvingDetail: {
      always: [
        {
          guard: ({ context }) => context.selected !== null,
          target: 'detail'
        },
        { target: 'missing' }
      ]
    },
    resolvingDeletionFailure: {
      always: [
        {
          guard: ({ context }) => context.selected !== null,
          target: 'detail'
        },
        { target: 'ready' }
      ]
    },
    loading: {
      invoke: {
        src: 'load',
        input: ({ context }) => context,
        onDone: {
          target: 'resolvingInitial',
          actions: assign({
            conversations: ({ event }) => event.output.conversations,
            selected: ({ event }) => event.output.selected,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'failed',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The conversations could not be loaded.'
          })
        }
      }
    },
    ready: {
      on: {
        refresh: {
          target: 'loading',
          actions: assign({
            selectedId: () => null,
            selected: () => null
          })
        },
        open: {
          target: 'loadingDetail',
          actions: assign({
            selectedId: ({ event }) => event.conversationId,
            errorMessage: () => null
          })
        },
        delete: {
          target: 'deleting',
          actions: assign({
            selectedId: ({ event }) => event.conversationId
          })
        }
      }
    },
    loadingDetail: {
      invoke: {
        src: 'loadOne',
        input: ({ context }) => ({
          store: context.store,
          storageActor: context.storageActor,
          userId: context.userId,
          conversationId: context.selectedId ?? ''
        }),
        onDone: {
          target: 'resolvingDetail',
          actions: assign({
            selected: ({ event }) => event.output,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'failed',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The conversation could not be loaded.'
          })
        }
      }
    },
    detail: {
      on: {
        back: {
          target: 'ready',
          actions: assign({
            selected: () => null,
            selectedId: () => null
          })
        },
        delete: {
          target: 'deleting',
          actions: assign({
            selectedId: ({ event }) => event.conversationId
          })
        }
      }
    },
    missing: {
      on: {
        back: {
          target: 'ready',
          actions: assign({
            selected: () => null,
            selectedId: () => null
          })
        }
      }
    },
    deleting: {
      invoke: {
        src: 'delete',
        input: ({ context }) => ({
          store: context.store,
          storageActor: context.storageActor,
          userId: context.userId,
          conversationId: context.selectedId ?? ''
        }),
        onDone: {
          target: 'loading',
          actions: assign({
            selected: () => null,
            selectedId: () => null
          })
        },
        onError: {
          target: 'resolvingDeletionFailure',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The conversation could not be deleted.'
          })
        }
      }
    },
    failed: {
      on: {
        refresh: 'loading'
      }
    }
  }
});