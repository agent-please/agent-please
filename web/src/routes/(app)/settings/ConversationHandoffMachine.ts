import { assign, fromPromise, setup } from 'xstate';
import type {
  ConversationRecord,
  ConversationStorageActor
} from '#lib/ConversationStorageMachine.js';

type HandoffManifest = {
  schemaVersion: 1;
  exportedAt: number;
  source: 'web' | 'ios' | 'android' | 'macos' | 'windows' | 'linux';
  conversations: ConversationRecord[];
  grants: {
    shareId: string;
    displayName: string;
    requiredForResume: boolean;
  }[];
};

type HandoffPackage = {
  manifest: HandoffManifest;
};

export const conversationHandoffMachine = setup({
  types: {
    context: {} as {
      storageActor: ConversationStorageActor;
      exported: HandoffPackage | null;
      importedConversationCount: number;
      errorMessage: string | null;
    },
    input: {} as {
      storageActor: ConversationStorageActor;
    },
    events: {} as
      | { type: 'handoff.exportRequested' }
      | { type: 'handoff.importRequested'; json: string }
      | { type: 'handoff.dismissed' }
  },
  actors: {
    exportConversations: fromPromise<
      HandoffPackage,
      { storageActor: ConversationStorageActor }
    >(async ({ input }) => {
      const store = input.storageActor.getSnapshot().context.activeStore;
      if (!store) {
        throw new Error('Reconnect the working folder to export conversations.');
      }
      const conversations = await store.exportAll();
      return {
        manifest: {
          schemaVersion: 1,
          exportedAt: Date.now(),
          source: 'web',
          conversations,
          grants: []
        }
      };
    }),
    importConversations: fromPromise<
      { importedConversationCount: number },
      { storageActor: ConversationStorageActor; json: string }
    >(async ({ input }) => {
      const store = input.storageActor.getSnapshot().context.activeStore;
      if (!store) {
        throw new Error('Reconnect the working folder to import conversations.');
      }
      const parsed = JSON.parse(input.json) as Partial<HandoffPackage>;
      const manifest = parsed.manifest;
      if (
        !manifest ||
        manifest.schemaVersion !== 1 ||
        !Array.isArray(manifest.conversations)
      ) {
        throw new Error('The handoff file is invalid.');
      }
      for (const conversation of manifest.conversations) {
        if (
          typeof conversation.id !== 'string' ||
          typeof conversation.userId !== 'string' ||
          typeof conversation.title !== 'string' ||
          typeof conversation.createdAt !== 'number' ||
          typeof conversation.updatedAt !== 'number' ||
          !Array.isArray(conversation.messages)
        ) {
          throw new Error('The handoff file contains invalid conversations.');
        }
        await store.save(conversation);
      }
      return {
        importedConversationCount: manifest.conversations.length
      };
    })
  }
}).createMachine({
  id: 'conversationHandoff',
  context: ({ input }) => ({
    storageActor: input.storageActor,
    exported: null,
    importedConversationCount: 0,
    errorMessage: null
  }),
  initial: 'idle',
  states: {
    idle: {
      on: {
        'handoff.exportRequested': 'exporting',
        'handoff.importRequested': 'importing'
      }
    },
    exporting: {
      invoke: {
        src: 'exportConversations',
        input: ({ context }) => ({
          storageActor: context.storageActor
        }),
        onDone: {
          target: 'exported',
          actions: assign({
            exported: ({ event }) => event.output,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'idle',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The conversations could not be exported.'
          })
        }
      }
    },
    exported: {
      on: {
        'handoff.dismissed': {
          target: 'idle',
          actions: assign({ exported: () => null })
        }
      }
    },
    importing: {
      invoke: {
        src: 'importConversations',
        input: ({ context, event }) => {
          if (event.type !== 'handoff.importRequested') {
            throw new Error('A handoff file is required.');
          }
          return {
            storageActor: context.storageActor,
            json: event.json
          };
        },
        onDone: {
          target: 'imported',
          actions: assign({
            importedConversationCount: ({ event }) =>
              event.output.importedConversationCount,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'idle',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The handoff file could not be imported.'
          })
        }
      }
    },
    imported: {
      on: {
        'handoff.dismissed': {
          target: 'idle',
          actions: assign({
            importedConversationCount: () => 0
          })
        }
      }
    }
  }
});