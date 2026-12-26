import { describe, expect, test } from 'vitest';
import { createActor, fromPromise, waitFor } from 'xstate';
import type {
  DirectoryEntryLike,
  DirectoryHandleLike,
  FileHandleLike,
  WritableFileLike
} from './ConversationStorageMachine.js';
import { folderSharingMachine } from './FolderSharingMachine.js';

class FakeWritable implements WritableFileLike {
  private value = '';

  constructor(private readonly file: FakeFile) {}

  async write(data: string): Promise<void> {
    this.value += data;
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
    return new File([this.contents], this.name);
  }

  async createWritable(): Promise<WritableFileLike> {
    return new FakeWritable(this);
  }
}

class FakeDirectory implements DirectoryHandleLike {
  readonly kind = 'directory' as const;
  readonly entries = new Map<string, FakeDirectory | FakeFile>();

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
      throw new DOMException('Not empty', 'InvalidModificationError');
    }
    this.entries.delete(name);
  }

  async *values(): AsyncIterable<DirectoryEntryLike> {
    for (const entry of this.entries.values()) {
      yield entry;
    }
  }

  async queryPermission(): Promise<PermissionState> {
    return 'granted';
  }

  async requestPermission(): Promise<PermissionState> {
    return 'granted';
  }
}

function actorWithFolder(folder: FakeDirectory) {
  return createActor(
    folderSharingMachine.provide({
      actors: {
        pickFolder: fromPromise<
          DirectoryHandleLike,
          { startIn: DirectoryHandleLike | null }
        >(async () => folder)
      }
    }),
    {
      input: {}
    }
  ).start();
}

async function shareFolder(
  actor: ReturnType<typeof actorWithFolder>
): Promise<string> {
  actor.send({ type: 'folder.shareRequested' });
  await waitFor(actor, (snapshot) =>
    snapshot.context.grants.length === 1
  );
  return actor.getSnapshot().context.grants[0].id;
}

function executeTool(
  actor: ReturnType<typeof actorWithFolder>,
  name: string,
  shareId: string,
  path?: string,
  content?: string
) {
  actor.send({
    type: 'tool.callReceived',
    call: {
      name,
      callId: `call-${name}`,
      arguments: {
        shareId,
        ...(path === undefined ? {} : { path }),
        ...(content === undefined ? {} : { content })
      }
    }
  });
}

describe('folderSharingMachine', () => {
  test('shares a folder and executes file operations directly in it', async () => {
    const folder = new FakeDirectory('Project');
    const responses: unknown[] = [];
    const announcements: string[] = [];
    const actor = createActor(
      folderSharingMachine.provide({
        actors: {
          pickFolder: fromPromise<
            DirectoryHandleLike,
            { startIn: DirectoryHandleLike | null }
          >(async () => folder)
        }
      }),
      {
        input: {
          onToolResponse: (response) => responses.push(response),
          onFolderShared: (shareIdentifier) => announcements.push(shareIdentifier)
        }
      }
    ).start();

    const shareId = await shareFolder(actor);
    expect(actor.getSnapshot().context.grants[0].name).toBe('Project');
    expect(announcements).toEqual([shareId]);

    executeTool(actor, 'create_directory', shareId, 'src');
    await waitFor(
      actor,
      (snapshot) => snapshot.context.operationCount === 1
    );

    executeTool(
      actor,
      'write_file',
      shareId,
      'src/note.txt',
      'hello'
    );
    await waitFor(
      actor,
      (snapshot) => snapshot.context.operationCount === 2
    );

    executeTool(actor, 'read_file', shareId, 'src/note.txt');
    await waitFor(
      actor,
      (snapshot) => snapshot.context.operationCount === 3
    );

    executeTool(actor, 'list_files', shareId, 'src');
    await waitFor(
      actor,
      (snapshot) => snapshot.context.operationCount === 4
    );

    expect(responses).toEqual([
      {
        name: 'create_directory',
        callId: 'call-create_directory',
        contentId: undefined,
        response: {
          status: 'ok',
          shareId,
          path: 'src'
        }
      },
      {
        name: 'write_file',
        callId: 'call-write_file',
        contentId: undefined,
        response: {
          status: 'ok',
          shareId,
          path: 'src/note.txt',
          bytesWritten: 5
        }
      },
      {
        name: 'read_file',
        callId: 'call-read_file',
        contentId: undefined,
        response: {
          status: 'ok',
          shareId,
          path: 'src/note.txt',
          content: 'hello'
        }
      },
      {
        name: 'list_files',
        callId: 'call-list_files',
        contentId: undefined,
        response: {
          status: 'ok',
          shareId,
          path: 'src',
          entries: [{ name: 'note.txt', kind: 'file' }]
        }
      }
    ]);
    expect(
      (folder.entries.get('src') as FakeDirectory).entries.get('note.txt')
    ).toBeInstanceOf(FakeFile);
    actor.stop();
  });

  test('rejects missing grants and paths that escape the shared folder', async () => {
    const folder = new FakeDirectory('Project');
    const actor = actorWithFolder(folder);
    const shareId = await shareFolder(actor);

    executeTool(actor, 'read_file', 'missing', 'secret.txt');
    await waitFor(
      actor,
      (snapshot) => snapshot.context.pendingToolCall === null
    );
    expect(actor.getSnapshot().context.errorMessage).toBeNull();

    executeTool(actor, 'write_file', shareId, '../escape.txt', 'nope');
    await waitFor(
      actor,
      (snapshot) => snapshot.context.operationCount === 1
    );
    expect(folder.entries.has('escape.txt')).toBe(false);
    actor.stop();
  });

  test('forgets all grants when the conversation ends', async () => {
    const folder = new FakeDirectory('Project');
    const actor = actorWithFolder(folder);
    await shareFolder(actor);
    expect(actor.getSnapshot().context.grants).toHaveLength(1);

    actor.send({ type: 'conversation.ended' });
    expect(actor.getSnapshot().context.grants).toEqual([]);
    expect(actor.getSnapshot().context.pendingFolder).toBeNull();
    actor.stop();
  });
});