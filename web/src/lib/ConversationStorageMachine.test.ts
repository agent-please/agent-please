import { describe, expect, test } from 'vitest';
import { createActor, fromPromise, waitFor } from 'xstate';
import { artifactSavingMachine } from '../routes/(app)/live/_components/ArtifactSavingMachine.js';
import type { LiveToolResponse } from './LiveConversationMachine.js';
import {
  conversationFolderName,
  conversationStorageMachine,
  createDirectoryConversationStore,
  type ConversationStorageEnvironment,
  type ConversationMessage,
  type ConversationRecord,
  type DirectoryHandleLike,
  type FileHandleLike,
  type WritableFileLike
} from './ConversationStorageMachine.js';

class FakeWritable implements WritableFileLike {
  private position = 0;
  private value: string;

  constructor(
    private readonly file: FakeFile,
    keepExistingData: boolean
  ) {
    this.value = keepExistingData ? file.contents : '';
  }

  async write(data: string): Promise<void> {
    const before = this.value.slice(0, this.position);
    const after = this.value.slice(this.position + data.length);
    this.value = `${before}${data}${after}`;
    this.position += data.length;
  }

  async seek(position: number): Promise<void> {
    this.position = position;
  }

  async close(): Promise<void> {
    this.file.contents = this.value;
  }
}

class FakeFile implements FileHandleLike {
  readonly kind = 'file' as const;
  contents = '';

  constructor(readonly name: string) {}

  async getFile(): Promise<File> {
    return new File([this.contents], this.name, {
      type: 'application/json'
    });
  }

  async createWritable(options?: {
    keepExistingData?: boolean;
  }): Promise<WritableFileLike> {
    return new FakeWritable(
      this,
      options?.keepExistingData === true
    );
  }
}

class FakeDirectory implements DirectoryHandleLike {
  readonly kind = 'directory' as const;
  readonly entries = new Map<string, FakeDirectory | FakeFile>();
  permission: PermissionState = 'granted';

  constructor(readonly name: string) {}

  async getDirectoryHandle(
    name: string,
    options?: { create?: boolean }
  ): Promise<DirectoryHandleLike> {
    const existing = this.entries.get(name);
    if (existing instanceof FakeDirectory) return existing;
    if (existing) throw new DOMException('Not a directory', 'TypeMismatchError');
    if (!options?.create) {
      throw new DOMException('Missing directory', 'NotFoundError');
    }
    const directory = new FakeDirectory(name);
    this.entries.set(name, directory);
    return directory;
  }

  async getFileHandle(
    name: string,
    options?: { create?: boolean }
  ): Promise<FileHandleLike> {
    const existing = this.entries.get(name);
    if (existing instanceof FakeFile) return existing;
    if (existing) throw new DOMException('Not a file', 'TypeMismatchError');
    if (!options?.create) {
      throw new DOMException('Missing file', 'NotFoundError');
    }
    const file = new FakeFile(name);
    this.entries.set(name, file);
    return file;
  }

  async removeEntry(
    name: string,
    options?: { recursive?: boolean }
  ): Promise<void> {
    const existing = this.entries.get(name);
    if (!existing) throw new DOMException('Missing entry', 'NotFoundError');
    if (
      existing instanceof FakeDirectory &&
      existing.entries.size > 0 &&
      !options?.recursive
    ) {
      throw new DOMException('Directory is not empty', 'InvalidModificationError');
    }
    this.entries.delete(name);
  }

  async *values(): AsyncIterable<FakeDirectory | FakeFile> {
    for (const entry of this.entries.values()) {
      yield entry;
    }
  }

  async queryPermission(): Promise<PermissionState> {
    return this.permission;
  }

  async requestPermission(): Promise<PermissionState> {
    return this.permission;
  }
}

function message(
  id: string,
  role: 'user' | 'assistant',
  text: string,
  timestamp: number
): ConversationMessage {
  return { id, role, text, timestamp };
}

function record(
  id: string,
  userId: string,
  title: string,
  createdAt: number,
  updatedAt: number,
  messages: ConversationMessage[]
): ConversationRecord {
  return {
    id,
    userId,
    title,
    provider: 'vertex-gemini',
    createdAt,
    updatedAt,
    messageCount: messages.length,
    messages
  };
}

function conversationsDirectory(root: FakeDirectory): FakeDirectory {
  const app = root.entries.get('AgentPlease');
  if (!(app instanceof FakeDirectory)) {
    throw new Error('AgentPlease directory was not created.');
  }
  const conversations = app.entries.get('conversations');
  if (!(conversations instanceof FakeDirectory)) {
    throw new Error('conversations directory was not created.');
  }
  return conversations;
}

describe('conversation folder names', () => {
  test('uses a sortable UTC timestamp and a readable safe slug', () => {
    expect(
      conversationFolderName(
        Date.UTC(2026, 11, 24, 7, 41, 20),
        'Redesign Login Flow!'
      )
    ).toBe('20261224074120-redesign-login-flow');
    expect(
      conversationFolderName(
        Date.UTC(2026, 11, 24, 7, 41, 20),
        '***',
        'a1b2'
      )
    ).toBe('20261224074120-conversation-a1b2');
  });
});

describe('directory conversation store', () => {
  test('saves, lists, loads, appends, and deletes conversation folders', async () => {
    const root = new FakeDirectory('root');
    const store = createDirectoryConversationStore(root);
    const first = record(
      'conversation-1',
      'user-1',
      'Plan the launch',
      1000,
      2000,
      [message('message-1', 'user', 'Plan the launch', 1000)]
    );
    await store.save(first);

    const appended = {
      ...first,
      title: 'Plan the launch',
      updatedAt: 3000,
      messageCount: 2,
      messages: [
        ...first.messages,
        message('message-2', 'assistant', 'Here is the plan', 3000)
      ]
    };
    await store.save(appended);

    expect(await store.list('user-1')).toEqual([
      {
        id: 'conversation-1',
        userId: 'user-1',
        title: 'Plan the launch',
        provider: 'vertex-gemini',
        createdAt: 1000,
        updatedAt: 3000,
        messageCount: 2
      }
    ]);
    expect(await store.load('user-1', 'conversation-1')).toEqual(appended);
    expect(await store.load('user-2', 'conversation-1')).toBeNull();

    const directory = conversationsDirectory(root).entries.get(
      '19700101000001-plan-the-launch'
    );
    expect(directory).toBeInstanceOf(FakeDirectory);
    if (!(directory instanceof FakeDirectory)) return;
    const metadataDirectory = directory.entries.get('.agent-please');
    expect(metadataDirectory).toBeInstanceOf(FakeDirectory);
    if (!(metadataDirectory instanceof FakeDirectory)) return;
    const log = metadataDirectory.entries.get('conversation.jsonl');
    expect(log).toBeInstanceOf(FakeFile);
    if (!(log instanceof FakeFile)) return;
    expect(log.contents.trim().split('\n')).toHaveLength(2);

    await store.delete('user-1', 'conversation-1');
    expect(await store.load('user-1', 'conversation-1')).toBeNull();
  });

  test('exports and replaces all users without crossing user boundaries', async () => {
    const root = new FakeDirectory('root');
    const store = createDirectoryConversationStore(root);
    const first = record('one', 'user-1', 'One', 1000, 1000, []);
    const second = record('two', 'user-2', 'Two', 2000, 2000, []);
    await store.replaceAll([first, second]);

    expect(await store.exportAll()).toHaveLength(2);
    await store.deleteAllForUser('user-1');
    expect(await store.exportAll()).toEqual([second]);
  });

  test('repairs a truncated log by rewriting the complete record', async () => {
    const root = new FakeDirectory('root');
    const store = createDirectoryConversationStore(root);
    const original = record('conversation', 'user', 'Title', 1, 1, [
      message('one', 'user', 'Hello', 1)
    ]);
    await store.save(original);
    const directory = conversationsDirectory(root).entries.get(
      '19700101000000-title'
    );
    if (!(directory instanceof FakeDirectory)) {
      throw new Error('Conversation directory was not created.');
    }
    const metadataDirectory = directory.entries.get('.agent-please');
    if (!(metadataDirectory instanceof FakeDirectory)) {
      throw new Error('Metadata directory was not created.');
    }
    const log = metadataDirectory.entries.get('conversation.jsonl');
    if (!(log instanceof FakeFile)) {
      throw new Error('Conversation log was not created.');
    }
    log.contents = '{broken\n';

    const replacement = {
      ...original,
      updatedAt: 2,
      messages: [message('two', 'assistant', 'Recovered', 2)]
    };
    await store.save(replacement);
    expect(await store.load('user', 'conversation')).toEqual(replacement);
  });
});

describe('conversation storage machine', () => {
  function memoryManagedStore(initial: ConversationRecord[] = []) {
    let records = [...initial];
    return {
      async list(userId: string) {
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
      async save(record: ConversationRecord) {
        records = records.filter(
          (existing) =>
            existing.userId !== record.userId ||
            existing.id !== record.id
        );
        records.push(record);
      },
      async delete(userId: string, conversationId: string) {
        records = records.filter(
          (record) =>
            record.userId !== userId || record.id !== conversationId
        );
      },
      async deleteAllForUser(userId: string) {
        records = records.filter((record) => record.userId !== userId);
      },
      async exportAll() {
        return [...records];
      },
      async replaceAll(next: ConversationRecord[]) {
        records = [...next];
      }
    };
  }

  function memoryEnvironment(
    initialLocation: { kind: 'managed' } | {
      kind: 'workingDirectory';
      name: string;
    },
    handle: FakeDirectory | null
  ): ConversationStorageEnvironment & {
    savedHandle: FakeDirectory | null;
    cleared: boolean;
  } {
    let location = initialLocation;
    let savedHandle = handle;
    let cleared = false;
    return {
      readLocation: () => location,
      writeLocation(next) {
        location = next;
      },
      loadWorkingDirectory: async () => savedHandle,
      saveWorkingDirectory: async (next) => {
        savedHandle = next as FakeDirectory;
      },
      clearWorkingDirectory: async () => {
        savedHandle = null;
        cleared = true;
      },
      get savedHandle() {
        return savedHandle;
      },
      get cleared() {
        return cleared;
      }
    };
  }

  test('restores managed storage without requesting a directory', async () => {
    const environment = memoryEnvironment({ kind: 'managed' }, null);
    const actor = createActor(conversationStorageMachine, {
      input: {
        environment,
        managedStore: memoryManagedStore()
      }
    }).start();

    await waitFor(actor, (snapshot) => snapshot.matches('managed'));
    expect(actor.getSnapshot().context.location).toEqual({
      kind: 'managed'
    });
    actor.stop();
  });

  test('migrates managed conversations into the selected working directory', async () => {
    const root = new FakeDirectory('Projects');
    const environment = memoryEnvironment({ kind: 'managed' }, null);
    const managedStore = memoryManagedStore([
      record('conversation', 'user', 'Long term project', 1, 1, [])
    ]);
    const actor = createActor(
      conversationStorageMachine.provide({
        actors: {
          pickWorkingDirectory: fromPromise<
            DirectoryHandleLike,
            Record<string, never>
          >(async () => root)
        }
      }),
      {
        input: {
          environment,
          managedStore
        }
      }
    ).start();

    await waitFor(actor, (snapshot) => snapshot.matches('managed'));
    actor.send({ type: 'workingDirectory.selectionRequested' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches('workingDirectory')
    );

    expect(actor.getSnapshot().context.location).toEqual({
      kind: 'workingDirectory',
      name: 'Projects'
    });

    expect(environment.savedHandle).toBe(root);
    expect(await managedStore.exportAll()).toEqual([]);
    const directoryStore = createDirectoryConversationStore(root);
    expect(await directoryStore.exportAll()).toHaveLength(1);
    actor.stop();
  });

  test('waits for consent before choosing a folder, then saves an artifact that survives transcript updates', async () => {
      const root = new FakeDirectory('Projects');
      let pickerCalls = 0;
      const storage = createActor(conversationStorageMachine.provide({
        actors: {
          pickWorkingDirectory: fromPromise<DirectoryHandleLike, Record<string, never>>(async () => {
            pickerCalls += 1;
            return root;
          })
        }
      }), { input: {
        environment: memoryEnvironment({ kind: 'managed' }, null),
        managedStore: memoryManagedStore()
      } }).start();
      await waitFor(storage, (snapshot) => snapshot.matches('managed'));
      const responses: LiveToolResponse[] = [];
      const artifact = createActor(artifactSavingMachine, {
        input: { storage, respond: (response) => responses.push(response) }
      }).start();
      const conversation = record('conversation', 'user', 'Project', 1, 1, []);
      const call = { name: 'save_artifact', callId: 'artifact-1', arguments: { filename: 'summary.md', content: '# Summary' } };
      artifact.send({ type: 'requested', call, record: conversation });
      expect(artifact.getSnapshot().matches('awaitingFolder')).toBe(true);
      expect(pickerCalls).toBe(0);
      artifact.send({ type: 'declined' });
      expect(responses[0]?.response.status).toBe('cancelled');
      artifact.send({ type: 'requested', call: { ...call, arguments: { ...call.arguments, filename: '../metadata.json' } }, record: conversation });
      expect(responses[1]?.response.status).toBe('error');
      expect(pickerCalls).toBe(0);
      artifact.send({ type: 'requested', call, record: conversation });
      artifact.send({ type: 'chooseFolder' });
      await waitFor(artifact, (snapshot) => snapshot.matches('idle'));
      expect(pickerCalls).toBe(1);
      expect(responses[2]?.response).toEqual({ status: 'ok', filename: 'summary.md' });
      await storage.getSnapshot().context.activeStore?.replaceAll([{ ...conversation, updatedAt: 2, title: 'Updated title' }]);
      const app = await root.getDirectoryHandle('AgentPlease');
      const conversations = await app.getDirectoryHandle('conversations');
      const directory = await conversations.getDirectoryHandle(conversationFolderName(1, 'Project'));
      const artifacts = await directory.getDirectoryHandle('artifacts');
      expect(await (await (await artifacts.getFileHandle('summary.md')).getFile()).text()).toBe('# Summary');
      const workingStore = createDirectoryConversationStore(root);
      await expect(workingStore.saveArtifact?.(conversation, 'missing.md', 'replacement', true)).rejects.toThrow();
      await expect(workingStore.saveArtifact?.(conversation, 'summary.md', 'overwrite')).rejects.toThrow('already exists');
      await workingStore.saveArtifact?.(conversation, 'summary.md', 'Updated\nsummary', true);
      expect(await (await (await artifacts.getFileHandle('summary.md')).getFile()).text()).toBe('Updated\nsummary');
      artifact.stop();
      storage.stop();
  });

  test('restores a working directory and requires permission before use', async () => {
    const root = new FakeDirectory('Projects');
    root.permission = 'prompt';
    const environment = memoryEnvironment(
      { kind: 'workingDirectory', name: 'Projects' },
      root
    );
    const actor = createActor(conversationStorageMachine, {
      input: {
        environment,
        managedStore: memoryManagedStore()
      }
    }).start();

    await waitFor(actor, (snapshot) =>
      snapshot.matches('permissionRequired')
    );
    root.permission = 'granted';
    actor.send({ type: 'workingDirectory.permissionRequested' });
    await waitFor(actor, (snapshot) =>
      snapshot.matches('workingDirectory')
    );
    expect(actor.getSnapshot().context.location).toEqual({
      kind: 'workingDirectory',
      name: 'Projects'
    });
    actor.stop();
  });

  test('moves the active working directory back to managed storage', async () => {
    const root = new FakeDirectory('Projects');
    const directoryStore = createDirectoryConversationStore(root);
    await directoryStore.save(
      record('conversation', 'user', 'Project', 1, 1, [])
    );
    const managedStore = memoryManagedStore();
    const environment = memoryEnvironment(
      { kind: 'workingDirectory', name: 'Projects' },
      root
    );
    const actor = createActor(conversationStorageMachine, {
      input: {
        environment,
        managedStore
      }
    }).start();

    await waitFor(actor, (snapshot) =>
      snapshot.matches('workingDirectory')
    );
    actor.send({ type: 'workingDirectory.useManagedRequested' });
    await waitFor(actor, (snapshot) => snapshot.matches('managed'));

    expect(environment.readLocation()).toEqual({ kind: 'managed' });
    expect(environment.cleared).toBe(true);
    expect(await managedStore.exportAll()).toHaveLength(1);
    expect(await directoryStore.exportAll()).toHaveLength(1);
    actor.stop();
  });

  describe('conversation storage availability', () => {
  test('does not expose managed storage while a working directory needs permission', async () => {
    const root = new FakeDirectory('Projects');
    root.permission = 'prompt';
    const environment = memoryEnvironment(
      { kind: 'workingDirectory', name: 'Projects' },
      root
    );
    const managedStore = memoryManagedStore([
      record('conversation', 'user', 'Should not be active', 1, 1, [])
    ]);
    const actor = createActor(conversationStorageMachine, {
      input: {
        environment,
        managedStore
      }
    }).start();

    await waitFor(actor, (snapshot) =>
      snapshot.matches('permissionRequired')
    );
    expect(actor.getSnapshot().context.location).toEqual({
      kind: 'workingDirectory',
      name: 'Projects'
    });
    expect(actor.getSnapshot().context.activeStore).toBeNull();
    actor.stop();
  });
  });
});