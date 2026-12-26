import { describe, expect, test } from 'vitest';
import { createActor, waitFor } from 'xstate';
import type {
  ConversationArchiveStore,
  ConversationRecord,
  ConversationStorageActor
} from '#lib/ConversationStorageMachine.js';
import { conversationHandoffMachine } from './ConversationHandoffMachine.js';

function storageActor(
  records: ConversationRecord[]
): ConversationStorageActor {
  const store: ConversationArchiveStore = {
    async list(userId: string) {
      if (userId.length === 0) {
        return records.map(({ messages: _messages, ...summary }) => summary);
      }
      return records
        .filter((record) => record.userId === userId)
        .map(({ messages: _messages, ...summary }) => summary);
    },
    async load(userId: string, conversationId: string) {
      return (
        records.find(
          (record) =>
            record.userId === userId && record.id === conversationId
        ) ?? null
      );
    },
    async save() {},
    async delete() {},
    async deleteAllForUser() {},
    async exportAll() {
      return records;
    },
    async replaceAll() {}
  };
  return {
    getSnapshot: () => ({
      context: {
        activeStore: store
      }
    })
  } as unknown as ConversationStorageActor;
}

function record(
  id: string,
  userId: string,
  text: string
): ConversationRecord {
  return {
    id,
    userId,
    title: text,
    provider: 'vertex-gemini',
    createdAt: 1,
    updatedAt: 2,
    messageCount: 1,
    messages: [
      {
        id: `${id}-message`,
        role: 'user',
        text,
        timestamp: 1
      }
    ]
  };
}

describe('conversationHandoffMachine', () => {
  test('exports all users conversations into a versioned manifest', async () => {
    const actor = createActor(conversationHandoffMachine, {
      input: {
        storageActor: storageActor([
          record('one', 'user-1', 'First'),
          record('two', 'user-2', 'Second')
        ])
      }
    }).start();

    actor.send({ type: 'handoff.exportRequested' });
    await waitFor(actor, (snapshot) => snapshot.matches('exported'));

    const manifest = actor.getSnapshot().context.exported?.manifest;
    expect(manifest?.schemaVersion).toBe(1);
    expect(manifest?.conversations).toHaveLength(2);
    expect(manifest?.grants).toEqual([]);
    actor.stop();
  });

  test('imports a valid manifest into the active store', async () => {
    const saved: ConversationRecord[] = [];
    const store: ConversationArchiveStore = {
      async list() {
        return [];
      },
      async load() {
        return null;
      },
      async save(conversation) {
        saved.push(conversation);
      },
      async delete() {},
      async deleteAllForUser() {},
      async exportAll() {
        return [];
      },
      async replaceAll() {}
    };
    const actor = createActor(conversationHandoffMachine, {
      input: {
        storageActor: {
          getSnapshot: () => ({ context: { activeStore: store } })
        } as unknown as ConversationStorageActor
      }
    }).start();

    actor.send({
      type: 'handoff.importRequested',
      json: JSON.stringify({
        manifest: {
          schemaVersion: 1,
          exportedAt: Date.now(),
          source: 'ios',
          conversations: [record('one', 'user-1', 'Imported')],
          grants: []
        }
      })
    });
    await waitFor(actor, (snapshot) => snapshot.matches('imported'));

    expect(saved).toHaveLength(1);
    expect(actor.getSnapshot().context.importedConversationCount).toBe(1);
    actor.stop();
  });

  test('rejects invalid handoff files', async () => {
    const actor = createActor(conversationHandoffMachine, {
      input: {
        storageActor: storageActor([])
      }
    }).start();

    actor.send({
      type: 'handoff.importRequested',
      json: '{"manifest":{"schemaVersion":2}}'
    });
    await waitFor(actor, (snapshot) =>
      snapshot.context.errorMessage !== null
    );
    expect(actor.getSnapshot().context.errorMessage).toBe(
      'The handoff file is invalid.'
    );
    actor.stop();
  });
});