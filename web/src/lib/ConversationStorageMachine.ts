import {
  assign,
  fromPromise,
  setup,
  type ActorRefFrom,
  type SnapshotFrom
} from 'xstate';

export type ConversationRole = 'user' | 'assistant' | 'tool';

export interface ConversationMessage {
  id: string;
  role: ConversationRole;
  text: string;
  timestamp: number;
}

export interface ConversationSummary {
  id: string;
  userId: string;
  title: string;
  provider: string | null;
  createdAt: number;
  updatedAt: number;
  messageCount: number;
}

export interface ConversationRecord extends ConversationSummary {
  messages: ConversationMessage[];
}

export interface ConversationStore {
  list(userId: string): Promise<ConversationSummary[]>;
  load(
    userId: string,
    conversationId: string
  ): Promise<ConversationRecord | null>;
  save(record: ConversationRecord): Promise<void>;
  delete(userId: string, conversationId: string): Promise<void>;
  deleteAllForUser(userId: string): Promise<void>;
}

export interface ConversationArchiveStore extends ConversationStore {
  exportAll(): Promise<ConversationRecord[]>;
  replaceAll(records: ConversationRecord[]): Promise<void>;
  saveArtifact?(record: ConversationRecord, filename: string, content: string, updateExisting?: boolean): Promise<void>;
}

export type StorageLocation =
  | { kind: 'managed' }
  | { kind: 'workingDirectory'; name: string };

export interface DirectoryHandleLike {
  readonly kind: 'directory';
  readonly name: string;
  getDirectoryHandle(
    name: string,
    options?: { create?: boolean }
  ): Promise<DirectoryHandleLike>;
  getFileHandle(
    name: string,
    options?: { create?: boolean }
  ): Promise<FileHandleLike>;
  removeEntry(
    name: string,
    options?: { recursive?: boolean }
  ): Promise<void>;
  values?(): AsyncIterable<DirectoryEntryLike>;
  queryPermission?(descriptor: {
    mode: 'read' | 'readwrite';
  }): Promise<PermissionState>;
  requestPermission?(descriptor: {
    mode: 'read' | 'readwrite';
  }): Promise<PermissionState>;
}

export interface FileHandleLike {
  readonly kind: 'file';
  readonly name: string;
  getFile(): Promise<File>;
  createWritable(options?: {
    keepExistingData?: boolean;
  }): Promise<WritableFileLike>;
}

export interface WritableFileLike {
  write(data: string): Promise<void>;
  seek?(position: number): Promise<void>;
  close(): Promise<void>;
}

export type DirectoryEntryLike = DirectoryHandleLike | FileHandleLike;

export interface ConversationStorageEnvironment {
  readLocation(): StorageLocation;
  writeLocation(location: StorageLocation): void;
  loadWorkingDirectory(): Promise<DirectoryHandleLike | null>;
  saveWorkingDirectory(handle: DirectoryHandleLike): Promise<void>;
  clearWorkingDirectory(): Promise<void>;
}

type StoredConversationRecord = ConversationRecord & { key: string };

type ConversationMetadata = ConversationSummary & {
  schemaVersion: 1;
};

const conversationDatabaseName = 'agent-please-conversations';
const storageDatabaseName = 'agent-please-storage';
const storageLocationKey = 'agent-please:storage-location';
const workingDirectoryKey = 'working-directory';
const appDirectoryName = 'AgentPlease';
const conversationsDirectoryName = 'conversations';
const metadataDirectoryName = '.agent-please';

class BrowserConversationStorageEnvironment
  implements ConversationStorageEnvironment
{
  readLocation(): StorageLocation {
    try {
      const value = globalThis.localStorage?.getItem(storageLocationKey);
      if (!value) return { kind: 'managed' };
      const parsed = JSON.parse(value) as Partial<StorageLocation>;
      if (
        parsed.kind === 'workingDirectory' &&
        typeof parsed.name === 'string' &&
        parsed.name.length > 0
      ) {
        return { kind: 'workingDirectory', name: parsed.name };
      }
    } catch {
      return { kind: 'managed' };
    }
    return { kind: 'managed' };
  }

  writeLocation(location: StorageLocation): void {
    globalThis.localStorage?.setItem(
      storageLocationKey,
      JSON.stringify(location)
    );
  }

  private openDatabase(): Promise<IDBDatabase> {
    return new Promise((resolve, reject) => {
      const request = indexedDB.open(storageDatabaseName, 1);
      request.onupgradeneeded = () => {
        if (!request.result.objectStoreNames.contains('handles')) {
          request.result.createObjectStore('handles');
        }
      };
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });
  }

  private request<Result>(request: IDBRequest<Result>): Promise<Result> {
    return new Promise((resolve, reject) => {
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });
  }

  async loadWorkingDirectory(): Promise<DirectoryHandleLike | null> {
    const database = await this.openDatabase();
    try {
      const transaction = database.transaction('handles', 'readonly');
      const handle = await this.request<DirectoryHandleLike | undefined>(
        transaction.objectStore('handles').get(workingDirectoryKey)
      );
      return handle ?? null;
    } finally {
      database.close();
    }
  }

  async saveWorkingDirectory(handle: DirectoryHandleLike): Promise<void> {
    const database = await this.openDatabase();
    try {
      const transaction = database.transaction('handles', 'readwrite');
      transaction.objectStore('handles').put(handle, workingDirectoryKey);
      await new Promise<void>((resolve, reject) => {
        transaction.oncomplete = () => resolve();
        transaction.onerror = () => reject(transaction.error);
        transaction.onabort = () => reject(transaction.error);
      });
    } finally {
      database.close();
    }
  }

  async clearWorkingDirectory(): Promise<void> {
    const database = await this.openDatabase();
    try {
      const transaction = database.transaction('handles', 'readwrite');
      transaction.objectStore('handles').delete(workingDirectoryKey);
      await new Promise<void>((resolve, reject) => {
        transaction.oncomplete = () => resolve();
        transaction.onerror = () => reject(transaction.error);
        transaction.onabort = () => reject(transaction.error);
      });
    } finally {
      database.close();
    }
  }
}

export const browserConversationStorageEnvironment =
  new BrowserConversationStorageEnvironment();

export class ManagedConversationStore
  implements ConversationArchiveStore
{
  private openDatabase(): Promise<IDBDatabase> {
    return new Promise((resolve, reject) => {
      const request = indexedDB.open(conversationDatabaseName, 1);
      request.onupgradeneeded = () => {
        if (!request.result.objectStoreNames.contains('conversations')) {
          const store = request.result.createObjectStore('conversations', {
            keyPath: 'key'
          });
          store.createIndex('userId', 'userId', { unique: false });
          store.createIndex('updatedAt', 'updatedAt', { unique: false });
        }
      };
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });
  }

  private async transaction<Result>(
    mode: IDBTransactionMode,
    operation: (store: IDBObjectStore) => IDBRequest<Result>
  ): Promise<Result> {
    const database = await this.openDatabase();
    try {
      return await new Promise<Result>((resolve, reject) => {
        const request = operation(
          database
            .transaction('conversations', mode)
            .objectStore('conversations')
        );
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      });
    } finally {
      database.close();
    }
  }

  async list(userId: string): Promise<ConversationSummary[]> {
    const records = await this.transaction<StoredConversationRecord[]>(
      'readonly',
      (store) => store.getAll()
    );
    return records
      .filter((record) => record.userId === userId)
      .map((record) => ({
        id: record.id,
        userId: record.userId,
        title: record.title,
        provider: record.provider,
        createdAt: record.createdAt,
        updatedAt: record.updatedAt,
        messageCount: record.messageCount
      }))
      .sort((left, right) => right.updatedAt - left.updatedAt);
  }

  async load(
    userId: string,
    conversationId: string
  ): Promise<ConversationRecord | null> {
    const record = await this.transaction<
      StoredConversationRecord | undefined
    >('readonly', (store) => store.get(`${userId}:${conversationId}`));
    if (!record || record.userId !== userId) return null;
    return {
      id: record.id,
      userId: record.userId,
      title: record.title,
      provider: record.provider,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      messageCount: record.messageCount,
      messages: record.messages
    };
  }

  async save(record: ConversationRecord): Promise<void> {
    const key = `${record.userId}:${record.id}`;
    const existing = await this.transaction<
      StoredConversationRecord | undefined
    >('readonly', (store) => store.get(key));
    if (existing && existing.updatedAt > record.updatedAt) return;
    await this.transaction('readwrite', (store) =>
      store.put({
        ...record,
        key
      })
    );
  }

  async delete(userId: string, conversationId: string): Promise<void> {
    await this.transaction('readwrite', (store) =>
      store.delete(`${userId}:${conversationId}`)
    );
  }

  async deleteAllForUser(userId: string): Promise<void> {
    const records = await this.transaction<StoredConversationRecord[]>(
      'readonly',
      (store) => store.getAll()
    );
    const keys = records
      .filter((record) => record.userId === userId)
      .map((record) => record.key);
    if (keys.length === 0) return;
    const database = await this.openDatabase();
    try {
      await new Promise<void>((resolve, reject) => {
        const transaction = database.transaction(
          'conversations',
          'readwrite'
        );
        const store = transaction.objectStore('conversations');
        for (const key of keys) {
          store.delete(key);
        }
        transaction.oncomplete = () => resolve();
        transaction.onerror = () => reject(transaction.error);
        transaction.onabort = () => reject(transaction.error);
      });
    } finally {
      database.close();
    }
  }

  async exportAll(): Promise<ConversationRecord[]> {
    const records = await this.transaction<StoredConversationRecord[]>(
      'readonly',
      (store) => store.getAll()
    );
    return records.map((record) => ({
      id: record.id,
      userId: record.userId,
      title: record.title,
      provider: record.provider,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      messageCount: record.messageCount,
      messages: record.messages
    }));
  }

  async replaceAll(records: ConversationRecord[]): Promise<void> {
    const database = await this.openDatabase();
    try {
      await new Promise<void>((resolve, reject) => {
        const transaction = database.transaction(
          'conversations',
          'readwrite'
        );
        const store = transaction.objectStore('conversations');
        store.clear();
        for (const record of records) {
          store.put({
            ...record,
            key: `${record.userId}:${record.id}`
          });
        }
        transaction.oncomplete = () => resolve();
        transaction.onerror = () => reject(transaction.error);
        transaction.onabort = () => reject(transaction.error);
      });
    } finally {
      database.close();
    }
  }
}

export function conversationFolderName(
  createdAt: number,
  title: string,
  disambiguator?: string
): string {
  const date = new Date(createdAt);
  const pad = (value: number, length = 2) =>
    String(value).padStart(length, '0');
  const timestamp = [
    pad(date.getUTCFullYear(), 4),
    pad(date.getUTCMonth() + 1),
    pad(date.getUTCDate()),
    pad(date.getUTCHours()),
    pad(date.getUTCMinutes()),
    pad(date.getUTCSeconds())
  ].join('');
  const slug =
    title
      .normalize('NFKD')
      .replace(/[\u0300-\u036f]/g, '')
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, '-')
      .replace(/^-+|-+$/g, '')
      .slice(0, 60)
      .replace(/-+$/g, '') || 'conversation';
  return `${timestamp}-${slug}${disambiguator ? `-${disambiguator}` : ''}`;
}

export function createDirectoryConversationStore(
  root: DirectoryHandleLike
): ConversationArchiveStore {
  let conversationsDirectoryPromise:
    | Promise<DirectoryHandleLike>
    | undefined;

  const conversationsDirectory = (): Promise<DirectoryHandleLike> => {
    conversationsDirectoryPromise ??= root
      .getDirectoryHandle(appDirectoryName, { create: true })
      .then((appDirectory) =>
        appDirectory.getDirectoryHandle(conversationsDirectoryName, {
          create: true
        })
      );
    return conversationsDirectoryPromise;
  };

  const entries = async (
    directory: DirectoryHandleLike
  ): Promise<DirectoryEntryLike[]> => {
    if (!directory.values) return [];
    const result: DirectoryEntryLike[] = [];
    for await (const entry of directory.values()) {
      result.push(entry);
    }
    return result;
  };

  const readText = async (fileHandle: FileHandleLike): Promise<string> => {
    const file = await fileHandle.getFile();
    return file.text();
  };

  const writeText = async (
    fileHandle: FileHandleLike,
    text: string,
    options?: { keepExistingData?: boolean; position?: number }
  ): Promise<void> => {
    const writable = await fileHandle.createWritable({
      keepExistingData: options?.keepExistingData
    });
    if (options?.position !== undefined) {
      if (!writable.seek) {
        throw new Error('The file writer cannot append to the log.');
      }
      await writable.seek(options.position);
    }
    await writable.write(text);
    await writable.close();
  };

  const readMetadata = async (
    directory: DirectoryHandleLike
  ): Promise<ConversationMetadata | null> => {
    try {
      const metadataDirectory = await directory.getDirectoryHandle(
        metadataDirectoryName
      );
      const file = await metadataDirectory.getFileHandle('metadata.json');
      const value: unknown = JSON.parse(await readText(file));
      if (typeof value !== 'object' || value === null) return null;
      const metadata = value as Partial<ConversationMetadata>;
      return metadata.schemaVersion === 1 &&
        typeof metadata.id === 'string' &&
        typeof metadata.userId === 'string' &&
        typeof metadata.title === 'string' &&
        typeof metadata.createdAt === 'number' &&
        typeof metadata.updatedAt === 'number' &&
        typeof metadata.messageCount === 'number'
        ? (metadata as ConversationMetadata)
        : null;
    } catch {
      return null;
    }
  };

  const readMessages = async (
    directory: DirectoryHandleLike
  ): Promise<ConversationMessage[]> => {
    try {
      const metadataDirectory = await directory.getDirectoryHandle(
        metadataDirectoryName
      );
      const file = await metadataDirectory.getFileHandle('conversation.jsonl');
      const contents = await readText(file);
      const messages: ConversationMessage[] = [];
      for (const line of contents.split('\n')) {
        if (line.trim().length === 0) continue;
        try {
          const parsed = JSON.parse(line) as Partial<ConversationMessage>;
          if (
            typeof parsed.id === 'string' &&
            (parsed.role === 'user' || parsed.role === 'assistant' || parsed.role === 'tool') &&
            typeof parsed.text === 'string' &&
            typeof parsed.timestamp === 'number'
          ) {
            messages.push({
              id: parsed.id,
              role: parsed.role,
              text: parsed.text,
              timestamp: parsed.timestamp
            });
          }
        } catch {
          continue;
        }
      }
      return messages;
    } catch {
      return [];
    }
  };

  const findConversationDirectory = async (
    userId: string,
    conversationId: string
  ): Promise<DirectoryHandleLike | null> => {
    const conversations = await conversationsDirectory();
    for (const entry of await entries(conversations)) {
      if (entry.kind !== 'directory') continue;
      const metadata = await readMetadata(entry);
      if (
        metadata?.userId === userId &&
        metadata.id === conversationId
      ) {
        return entry;
      }
    }
    return null;
  };

  const writeMetadata = async (
    directory: DirectoryHandleLike,
    record: ConversationRecord
  ): Promise<void> => {
    const metadataDirectory = await directory.getDirectoryHandle(
      metadataDirectoryName,
      { create: true }
    );
    const file = await metadataDirectory.getFileHandle('metadata.json', {
      create: true
    });
    await writeText(
      file,
      `${JSON.stringify(
        {
          schemaVersion: 1,
          id: record.id,
          userId: record.userId,
          title: record.title,
          provider: record.provider,
          createdAt: record.createdAt,
          updatedAt: record.updatedAt,
          messageCount: record.messageCount
        },
        null,
        2
      )}\n`
    );
  };

  const writeMessages = async (
    directory: DirectoryHandleLike,
    messages: ConversationMessage[]
  ): Promise<void> => {
    const metadataDirectory = await directory.getDirectoryHandle(
      metadataDirectoryName,
      { create: true }
    );
    const file = await metadataDirectory.getFileHandle('conversation.jsonl', {
      create: true
    });
    const value = messages.map((message) => JSON.stringify(message)).join('\n');
    await writeText(file, value.length > 0 ? `${value}\n` : '');
  };

  const appendMessages = async (
    directory: DirectoryHandleLike,
    messages: ConversationMessage[]
  ): Promise<void> => {
    const metadataDirectory = await directory.getDirectoryHandle(
      metadataDirectoryName,
      { create: true }
    );
    const file = await metadataDirectory.getFileHandle('conversation.jsonl', {
      create: true
    });
    const current = await file.getFile();
    const value = messages.map((message) => JSON.stringify(message)).join('\n');
    await writeText(file, `${value}\n`, {
      keepExistingData: true,
      position: current.size
    });
  };

  const createConversationDirectory = async (
    record: ConversationRecord
  ): Promise<DirectoryHandleLike> => {
    const conversations = await conversationsDirectory();
    const baseName = conversationFolderName(record.createdAt, record.title);
    let name = baseName;
    let suffix = 2;
    while (true) {
      try {
        const existing = await conversations.getDirectoryHandle(name);
        const metadata = await readMetadata(existing);
        if (
          metadata?.id === record.id &&
          metadata.userId === record.userId
        ) {
          return existing;
        }
        name = `${baseName}-${suffix}`;
        suffix += 1;
      } catch {
        return conversations.getDirectoryHandle(name, { create: true });
      }
    }
  };

  return {
    async saveArtifact(record, filename, content, updateExisting = false) {
      if (!/^[A-Za-z0-9][A-Za-z0-9._ -]{0,119}$/.test(filename) || filename.endsWith('.') || filename.endsWith(' ')) {
        throw new Error('Choose a single valid filename.');
      }
      let directory = await findConversationDirectory(record.userId, record.id);
      if (!directory) {
        if (updateExisting) throw new Error('The conversation has no saved artifacts.');
        directory = await createConversationDirectory(record);
        await writeMetadata(directory, record);
        await writeMessages(directory, record.messages);
      }
      const artifacts = await directory.getDirectoryHandle('artifacts', { create: !updateExisting });
      if (!updateExisting && (await entries(artifacts)).some((entry) => entry.name.toLowerCase() === filename.toLowerCase())) {
        throw new Error('An artifact with that name already exists.');
      }
      const file = await artifacts.getFileHandle(filename, { create: !updateExisting });
      await writeText(file, content);
    },
    async list(userId) {
      const conversations = await conversationsDirectory();
      const summaries: ConversationSummary[] = [];
      for (const entry of await entries(conversations)) {
        if (entry.kind !== 'directory') continue;
        const metadata = await readMetadata(entry);
        if (metadata?.userId !== userId) continue;
        summaries.push({
          id: metadata.id,
          userId: metadata.userId,
          title: metadata.title,
          provider: metadata.provider,
          createdAt: metadata.createdAt,
          updatedAt: metadata.updatedAt,
          messageCount: metadata.messageCount
        });
      }
      return summaries.sort(
        (left, right) => right.updatedAt - left.updatedAt
      );
    },
    async load(userId, conversationId) {
      const directory = await findConversationDirectory(
        userId,
        conversationId
      );
      if (!directory) return null;
      const metadata = await readMetadata(directory);
      if (!metadata) return null;
      const messages = await readMessages(directory);
      return {
        id: metadata.id,
        userId: metadata.userId,
        title: metadata.title,
        provider: metadata.provider,
        createdAt: metadata.createdAt,
        updatedAt: metadata.updatedAt,
        messageCount: metadata.messageCount,
        messages
      };
    },
    async save(record) {
      let directory = await findConversationDirectory(
        record.userId,
        record.id
      );
      if (!directory) {
        directory = await createConversationDirectory(record);
        await writeMetadata(directory, record);
        await writeMessages(directory, record.messages);
        return;
      }
      const metadata = await readMetadata(directory);
      if (metadata && metadata.updatedAt > record.updatedAt) return;
      const existingMessages = await readMessages(directory);
      const canAppend =
        record.messages.length >= existingMessages.length &&
        existingMessages.every((message, index) => {
          const next = record.messages[index];
          return (
            message.id === next.id &&
            message.role === next.role &&
            message.text === next.text &&
            message.timestamp === next.timestamp
          );
        });
      if (canAppend && record.messages.length > existingMessages.length) {
        await appendMessages(
          directory,
          record.messages.slice(existingMessages.length)
        );
      } else if (!canAppend) {
        await writeMessages(directory, record.messages);
      }
      await writeMetadata(directory, record);
    },
    async delete(userId, conversationId) {
      const directory = await findConversationDirectory(
        userId,
        conversationId
      );
      if (!directory) return;
      const conversations = await conversationsDirectory();
      await conversations.removeEntry(directory.name, { recursive: true });
    },
    async deleteAllForUser(userId) {
      const conversations = await conversationsDirectory();
      for (const entry of await entries(conversations)) {
        if (entry.kind !== 'directory') continue;
        const metadata = await readMetadata(entry);
        if (metadata?.userId === userId) {
          await conversations.removeEntry(entry.name, { recursive: true });
        }
      }
    },
    async exportAll() {
      const conversations = await conversationsDirectory();
      const records: ConversationRecord[] = [];
      for (const entry of await entries(conversations)) {
        if (entry.kind !== 'directory') continue;
        const metadata = await readMetadata(entry);
        if (!metadata) continue;
        records.push({
          id: metadata.id,
          userId: metadata.userId,
          title: metadata.title,
          provider: metadata.provider,
          createdAt: metadata.createdAt,
          updatedAt: metadata.updatedAt,
          messageCount: metadata.messageCount,
          messages: await readMessages(entry)
        });
      }
      return records;
    },
    async replaceAll(records) {
      const conversations = await conversationsDirectory();
      for (const entry of await entries(conversations)) {
        if (entry.kind !== 'directory') continue;
        const metadata = await readMetadata(entry);
        if (metadata && !records.some((record) => record.id === metadata.id && record.userId === metadata.userId)) {
          await conversations.removeEntry(entry.name, { recursive: true });
        }
      }
      for (const record of records) {
        const directory = await findConversationDirectory(record.userId, record.id)
          ?? await createConversationDirectory(record);
        await writeMetadata(directory, record);
        await writeMessages(directory, record.messages);
      }
    }
  };
}

type DirectoryPicker = (options: {
  id: string;
  mode: 'readwrite';
  startIn: 'documents';
}) => Promise<DirectoryHandleLike>;

export const conversationStorageMachine = setup({
  types: {
    context: {} as {
      environment: ConversationStorageEnvironment;
      managedStore: ConversationArchiveStore;
      activeStore: ConversationArchiveStore | null;
      location: StorageLocation;
      pendingWorkingDirectory: DirectoryHandleLike | null;
      errorMessage: string | null;
      migratedConversationCount: number;
    },
    input: {} as {
      environment?: ConversationStorageEnvironment;
      managedStore?: ConversationArchiveStore;
    },
    events: {} as
      | { type: 'storage.started' }
      | { type: 'workingDirectory.selectionRequested' }
      | { type: 'workingDirectory.permissionRequested' }
      | { type: 'workingDirectory.useManagedRequested' }
      | { type: 'workingDirectory.resetConfirmed' }
      | { type: 'workingDirectory.resetCancelled' }
  },
  actors: {
    restore: fromPromise<
      | { kind: 'managed' }
      | {
          kind: 'workingDirectory';
          name: string;
          permission: PermissionState;
          handle: DirectoryHandleLike;
          store: ConversationArchiveStore;
        }
      | { kind: 'missingWorkingDirectory'; name: string },
      { environment: ConversationStorageEnvironment }
    >(
      async ({ input }) => {
        const location = input.environment.readLocation();
        if (location.kind === 'managed') return { kind: 'managed' };
        try {
          const handle = await input.environment.loadWorkingDirectory();
          if (!handle) {
            return {
              kind: 'missingWorkingDirectory',
              name: location.name
            };
          }
          const permission = handle.queryPermission
            ? await handle.queryPermission({ mode: 'readwrite' })
            : 'granted';
          return {
            kind: 'workingDirectory',
            name: handle.name,
            permission,
            handle,
            store: createDirectoryConversationStore(handle)
          };
        } catch {
          return {
            kind: 'missingWorkingDirectory',
            name: location.name
          };
        }
      }
    ),
    pickWorkingDirectory: fromPromise<
      DirectoryHandleLike,
      Record<string, never>
    >(async () => {
      const picker = (
        globalThis as typeof globalThis & {
          showDirectoryPicker?: DirectoryPicker;
        }
      ).showDirectoryPicker;
      if (!picker) {
        throw new Error(
          'This browser does not support choosing a working folder.'
        );
      }
      return picker.call(globalThis, {
        id: 'agent-please-working-directory',
        mode: 'readwrite',
        startIn: 'documents'
      });
    }),
    migrateToWorkingDirectory: fromPromise<
      {
        name: string;
        migratedConversationCount: number;
        store: ConversationArchiveStore;
      },
      {
        managedStore: ConversationArchiveStore;
        environment: ConversationStorageEnvironment;
        handle: DirectoryHandleLike;
      }
    >(async ({ input }) => {
      const sourceRecords = await input.managedStore.exportAll();
      const targetStore = createDirectoryConversationStore(input.handle);
      const records = new Map<string, ConversationRecord>();
      for (const record of await targetStore.exportAll()) {
        records.set(`${record.userId}:${record.id}`, record);
      }
      for (const record of sourceRecords) {
        const key = `${record.userId}:${record.id}`;
        const existing = records.get(key);
        if (!existing || existing.updatedAt <= record.updatedAt) {
          records.set(key, record);
        }
      }
      const merged = [...records.values()];
      await targetStore.replaceAll(merged);
      const verifiedRecords = await targetStore.exportAll();
      if (verifiedRecords.length !== merged.length) {
        throw new Error('The working folder could not be verified.');
      }
      await input.environment.saveWorkingDirectory(input.handle);
      input.environment.writeLocation({
        kind: 'workingDirectory',
        name: input.handle.name
      });
      try {
        await input.managedStore.replaceAll([]);
      } catch {
        // * The active location is already the working directory.
      }
      return {
        name: input.handle.name,
        migratedConversationCount: sourceRecords.length,
        store: targetStore
      };
    }),
    requestPermission: fromPromise<
      {
        permission: PermissionState;
        store: ConversationArchiveStore | null;
      },
      { handle: DirectoryHandleLike }
    >(async ({ input }) => {
      const permission = input.handle.requestPermission
        ? await input.handle.requestPermission({ mode: 'readwrite' })
        : input.handle.queryPermission
          ? await input.handle.queryPermission({ mode: 'readwrite' })
          : 'granted';
      return {
        permission,
        store:
          permission === 'granted'
            ? createDirectoryConversationStore(input.handle)
            : null
      };
    }),
    migrateToManaged: fromPromise<
      { migratedConversationCount: number },
      {
        sourceStore: ConversationArchiveStore;
        managedStore: ConversationArchiveStore;
        environment: ConversationStorageEnvironment;
      }
    >(async ({ input }) => {
      const sourceRecords = await input.sourceStore.exportAll();
      const managedRecords = await input.managedStore.exportAll();
      const records = new Map<string, ConversationRecord>();
      for (const record of managedRecords) {
        records.set(`${record.userId}:${record.id}`, record);
      }
      for (const record of sourceRecords) {
        const key = `${record.userId}:${record.id}`;
        const existing = records.get(key);
        if (!existing || existing.updatedAt <= record.updatedAt) {
          records.set(key, record);
        }
      }
      const merged = [...records.values()];
      await input.managedStore.replaceAll(merged);
      const verifiedRecords = await input.managedStore.exportAll();
      if (verifiedRecords.length !== merged.length) {
        throw new Error('Managed storage could not be verified.');
      }
      input.environment.writeLocation({ kind: 'managed' });
      await input.environment.clearWorkingDirectory();
      return { migratedConversationCount: sourceRecords.length };
    }),
    resetManaged: fromPromise<
      void,
      { environment: ConversationStorageEnvironment }
    >(async ({ input }) => {
      input.environment.writeLocation({ kind: 'managed' });
      await input.environment.clearWorkingDirectory();
    })
  }
}).createMachine({
  id: 'conversationStorage',
  context: ({ input }) => ({
    environment:
      input.environment ?? browserConversationStorageEnvironment,
    managedStore:
      input.managedStore ?? new ManagedConversationStore(),
    activeStore: null,
    location: { kind: 'managed' },
    pendingWorkingDirectory: null,
    errorMessage: null,
    migratedConversationCount: 0
  }),
  initial: 'restoring',
  states: {
    restoring: {
      invoke: {
        src: 'restore',
        input: ({ context }) => ({
          environment: context.environment
        }),
        onDone: [
          {
            guard: ({ event }) => event.output.kind === 'managed',
            target: 'managed',
            actions: assign({
              location: () => ({ kind: 'managed' }),
              activeStore: ({ context }) => context.managedStore,
              errorMessage: () => null
            })
          },
          {
            guard: ({ event }) =>
              event.output.kind === 'workingDirectory' &&
              event.output.permission === 'granted',
            target: 'workingDirectory',
            actions: assign({
              location: ({ event }) =>
                event.output.kind === 'workingDirectory'
                  ? { kind: 'workingDirectory', name: event.output.name }
                  : { kind: 'managed' },
              activeStore: ({ context, event }) =>
                event.output.kind === 'workingDirectory'
                  ? event.output.store
                  : context.managedStore,
              errorMessage: () => null
            })
          },
          {
            target: 'permissionRequired',
            actions: assign({
              location: ({ event }) =>
                event.output.kind === 'workingDirectory'
                  ? { kind: 'workingDirectory', name: event.output.name }
                  : event.output.kind === 'missingWorkingDirectory'
                    ? {
                        kind: 'workingDirectory',
                        name: event.output.name
                      }
                    : { kind: 'managed' },
              pendingWorkingDirectory: ({ event }) =>
                event.output.kind === 'workingDirectory'
                  ? event.output.handle
                  : null,
              activeStore: () => null,
              errorMessage: () =>
                'Reconnect the working folder to continue.'
            })
          }
        ],
        onError: {
          target: 'permissionRequired',
          actions: assign({
            activeStore: () => null,
            errorMessage: () =>
              'The working folder could not be opened.'
          })
        }
      }
    },
    managed: {
      on: {
        'workingDirectory.selectionRequested': 'choosingWorkingDirectory',
        'storage.started': 'restoring'
      }
    },
    choosingWorkingDirectory: {
      invoke: {
        src: 'pickWorkingDirectory',
        input: () => ({}),
        onDone: {
          target: 'migratingToWorkingDirectory',
          actions: assign({
            pendingWorkingDirectory: ({ event }) => event.output,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'managed',
          actions: assign({
            activeStore: ({ context }) => context.managedStore,
            errorMessage: ({ event }) =>
              event.error instanceof DOMException &&
              event.error.name === 'AbortError'
                ? null
                : event.error instanceof Error
                  ? event.error.message
                  : 'The working folder could not be selected.'
          })
        }
      }
    },
    migratingToWorkingDirectory: {
      invoke: {
        src: 'migrateToWorkingDirectory',
        input: ({ context }) => {
          if (!context.pendingWorkingDirectory) {
            throw new Error('A working folder must be selected.');
          }
          return {
            managedStore: context.managedStore,
            environment: context.environment,
            handle: context.pendingWorkingDirectory
          };
        },
        onDone: {
          target: 'workingDirectory',
          actions: assign({
            location: ({ event }) => ({
              kind: 'workingDirectory',
              name: event.output.name
            }),
            activeStore: ({ event }) => event.output.store,
            pendingWorkingDirectory: () => null,
            migratedConversationCount: ({ event }) =>
              event.output.migratedConversationCount,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'managed',
          actions: assign({
            activeStore: ({ context }) => context.managedStore,
            pendingWorkingDirectory: () => null,
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The working folder could not be prepared.'
          })
        }
      }
    },
    workingDirectory: {
      on: {
        'workingDirectory.useManagedRequested': 'migratingToManaged',
        'storage.started': 'restoring'
      }
    },
    migratingToManaged: {
      invoke: {
        src: 'migrateToManaged',
        input: ({ context }) => {
          if (!context.activeStore) {
            throw new Error('The working folder is not available.');
          }
          return {
            sourceStore: context.activeStore,
            managedStore: context.managedStore,
            environment: context.environment
          };
        },
        onDone: {
          target: 'managed',
          actions: assign({
            location: () => ({ kind: 'managed' }),
            activeStore: ({ context }) => context.managedStore,
            migratedConversationCount: ({ event }) =>
              event.output.migratedConversationCount,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'workingDirectory',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'Managed storage could not be restored.'
          })
        }
      }
    },
    permissionRequired: {
      on: {
        'workingDirectory.permissionRequested': 'requestingPermission',
        'workingDirectory.selectionRequested': 'choosingWorkingDirectory',
        'workingDirectory.useManagedRequested': 'confirmingManagedReset',
        'storage.started': 'restoring'
      }
    },
    requestingPermission: {
      invoke: {
        src: 'requestPermission',
        input: ({ context }) => {
          if (!context.pendingWorkingDirectory) {
            throw new Error('A working folder must be selected.');
          }
          return { handle: context.pendingWorkingDirectory };
        },
        onDone: [
          {
            guard: ({ event }) =>
              event.output.permission === 'granted' &&
              event.output.store !== null,
            target: 'workingDirectory',
            actions: assign({
              activeStore: ({ event }) =>
                event.output.store ??
                (() => {
                  throw new Error('A working folder must be selected.');
                })(),
              pendingWorkingDirectory: () => null,
              errorMessage: () => null
            })
          },
          {
            target: 'permissionRequired',
            actions: assign({
              activeStore: () => null,
              errorMessage: () =>
                'Write access to the working folder is required.'
            })
          }
        ],
        onError: {
          target: 'permissionRequired',
          actions: assign({
            activeStore: () => null,
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The working folder permission could not be requested.'
          })
        }
      }
    },
    confirmingManagedReset: {
      on: {
        'workingDirectory.resetConfirmed': 'resettingManaged',
        'workingDirectory.resetCancelled': 'permissionRequired'
      }
    },
    resettingManaged: {
      invoke: {
        src: 'resetManaged',
        input: ({ context }) => ({
          environment: context.environment
        }),
        onDone: {
          target: 'managed',
          actions: assign({
            location: () => ({ kind: 'managed' }),
            activeStore: ({ context }) => context.managedStore,
            pendingWorkingDirectory: () => null,
            errorMessage: () => null
          })
        },
        onError: {
          target: 'permissionRequired',
          actions: assign({
            activeStore: () => null,
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'Managed storage could not be enabled.'
          })
        }
      }
    }
  }
});

export type ConversationStorageActor = ActorRefFrom<
  typeof conversationStorageMachine
>;

export type ConversationStorageSnapshot = SnapshotFrom<
  typeof conversationStorageMachine
>;

export type ConversationStorageController = {
  actor: ConversationStorageActor;
};

export const conversationStorageContextKey =
  'agent-please:conversation-storage';