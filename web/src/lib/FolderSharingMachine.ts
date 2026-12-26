import {
  assign,
  fromPromise,
  setup,
  type ActorRefFrom,
  type SnapshotFrom
} from 'xstate';
import type {
  DirectoryEntryLike,
  DirectoryHandleLike
} from './ConversationStorageMachine.js';
import { isFileToolName } from './fileTools.js';

type SharedFolder = {
  id: string;
  name: string;
};

type SharedFolderGrant = SharedFolder & {
  handle: DirectoryHandleLike;
};

type FileToolName =
  | 'list_files'
  | 'read_file'
  | 'write_file'
  | 'create_directory'
  | 'delete_path';

type FileToolCall = {
  name: FileToolName;
  callId: string;
  contentId?: string;
  arguments: {
    shareId: string;
    path?: string;
    content?: string;
  };
};

type PendingToolCall = {
  name: string;
  callId: string;
  contentId?: string;
  arguments: Record<string, unknown>;
};

type FileToolResponse = {
  name: string;
  callId: string;
  contentId?: string;
  response: Record<string, unknown>;
};

type DirectoryPicker = (options: {
  id: string;
  mode: 'readwrite';
  startIn: 'documents' | DirectoryHandleLike;
}) => Promise<DirectoryHandleLike>;

export const folderSharingMachine = setup({
  types: {
    context: {} as {
      grants: SharedFolderGrant[];
      pendingFolder: DirectoryHandleLike | null;
      pendingToolCall: PendingToolCall | null;
      operationCount: number;
      errorMessage: string | null;
      onToolResponse: ((response: FileToolResponse) => void) | null;
      onFolderShared: ((shareIdentifier: string) => void) | null;
    },
    input: {} as {
      onToolResponse?: (response: FileToolResponse) => void;
      onFolderShared?: (shareIdentifier: string) => void;
    },
    events: {} as
      | { type: 'folder.shareRequested' }
      | { type: 'folder.permissionRequested' }
      | { type: 'folder.released'; shareId: string }
      | { type: 'conversation.ended' }
      | { type: 'tool.callReceived'; call: PendingToolCall }
      | { type: 'tool.callHandled' }
  },
  actors: {
    pickFolder: fromPromise<
      DirectoryHandleLike,
      { startIn: DirectoryHandleLike | null }
    >(async ({ input }) => {
      const picker = (
        globalThis as typeof globalThis & {
          showDirectoryPicker?: DirectoryPicker;
        }
      ).showDirectoryPicker;
      if (!picker) {
        throw new Error(
          'This browser does not support sharing a folder.'
        );
      }
      return picker.call(globalThis, {
        id: 'agent-please-conversation-folder',
        mode: 'readwrite',
        startIn: input.startIn ?? 'documents'
      });
    }),
    requestPermission: fromPromise<
      DirectoryHandleLike,
      { handle: DirectoryHandleLike }
    >(async ({ input }) => {
      const permission = input.handle.requestPermission
        ? await input.handle.requestPermission({ mode: 'readwrite' })
        : input.handle.queryPermission
          ? await input.handle.queryPermission({ mode: 'readwrite' })
          : 'granted';
      if (permission !== 'granted') {
        throw new Error(
          'Read and write access is required to share this folder.'
        );
      }
      return input.handle;
    }),
    executeFileTool: fromPromise<
      Record<string, unknown>,
      {
        grants: SharedFolderGrant[];
        call: FileToolCall;
      }
    >(async ({ input }) => {
      const grant = input.grants.find(
        (candidate) => candidate.id === input.call.arguments.shareId
      );
      if (!grant) {
        return {
          status: 'error',
          error: 'The requested folder is not shared in this conversation.'
        };
      }

      const resolve = async (
        path: string
      ): Promise<{
        parent: DirectoryHandleLike;
        entry: DirectoryEntryLike | null;
        name: string;
      }> => {
        const parts = path
          .split('/')
          .map((part) => part.trim())
          .filter(Boolean);
        if (
          parts.length === 0 ||
          parts.some(
            (part) =>
              part === '.' ||
              part === '..' ||
              part.includes('\\') ||
              part.includes('\u0000')
          )
        ) {
          throw new Error('The path must stay inside the shared folder.');
        }
        let parent = grant.handle;
        for (const part of parts.slice(0, -1)) {
          parent = await parent.getDirectoryHandle(part);
        }
        const name = parts[parts.length - 1];
        let entry: DirectoryEntryLike | null = null;
        try {
          entry = await parent.getDirectoryHandle(name);
        } catch {
          try {
            entry = await parent.getFileHandle(name);
          } catch {
            entry = null;
          }
        }
        return { parent, entry, name };
      };

      try {
        if (input.call.name === 'list_files') {
          const path = input.call.arguments.path?.trim() || '';
          const directory =
            path.length === 0
              ? { parent: grant.handle, entry: grant.handle, name: '' }
              : await resolve(path);
          if (!directory.entry || directory.entry.kind !== 'directory') {
            return {
              status: 'error',
              error: 'The requested path is not a directory.'
            };
          }
          if (!directory.entry.values) {
            return {
              status: 'error',
              error: 'This browser cannot list the shared folder.'
            };
          }
          const entries: {
            name: string;
            kind: 'file' | 'directory';
          }[] = [];
          for await (const entry of directory.entry.values()) {
            entries.push({ name: entry.name, kind: entry.kind });
          }
          return {
            status: 'ok',
            shareId: grant.id,
            path,
            entries
          };
        }

        if (input.call.name === 'read_file') {
          const path = input.call.arguments.path?.trim() ?? '';
          if (path.length === 0) {
            return {
              status: 'error',
              error: 'A file path is required.'
            };
          }
          const resolved = await resolve(path);
          if (!resolved.entry || resolved.entry.kind !== 'file') {
            return {
              status: 'error',
              error: 'The requested path is not a file.'
            };
          }
          const file = await resolved.entry.getFile();
          return {
            status: 'ok',
            shareId: grant.id,
            path,
            content: await file.text()
          };
        }

        if (input.call.name === 'write_file') {
          const path = input.call.arguments.path?.trim() ?? '';
          if (path.length === 0) {
            return {
              status: 'error',
              error: 'A file path is required.'
            };
          }
          const content = input.call.arguments.content;
          if (typeof content !== 'string') {
            return {
              status: 'error',
              error: 'Text content is required.'
            };
          }
          const parts = path.split('/').filter(Boolean);
          if (
            parts.length === 0 ||
            parts.some(
              (part) =>
                part === '.' ||
                part === '..' ||
                part.includes('\\') ||
                part.includes('\u0000')
            )
          ) {
            return {
              status: 'error',
              error: 'The path must stay inside the shared folder.'
            };
          }
          let parent = grant.handle;
          for (const part of parts.slice(0, -1)) {
            parent = await parent.getDirectoryHandle(part, {
              create: true
            });
          }
          const file = await parent.getFileHandle(
            parts[parts.length - 1],
            { create: true }
          );
          const writable = await file.createWritable();
          await writable.write(content);
          await writable.close();
          return {
            status: 'ok',
            shareId: grant.id,
            path,
            bytesWritten: new TextEncoder().encode(content).length
          };
        }

        if (input.call.name === 'create_directory') {
          const path = input.call.arguments.path?.trim() ?? '';
          if (path.length === 0) {
            return {
              status: 'error',
              error: 'A directory path is required.'
            };
          }
          const parts = path.split('/').filter(Boolean);
          if (
            parts.length === 0 ||
            parts.some(
              (part) =>
                part === '.' ||
                part === '..' ||
                part.includes('\\') ||
                part.includes('\u0000')
            )
          ) {
            return {
              status: 'error',
              error: 'The path must stay inside the shared folder.'
            };
          }
          let directory = grant.handle;
          for (const part of parts) {
            directory = await directory.getDirectoryHandle(part, {
              create: true
            });
          }
          return { status: 'ok', shareId: grant.id, path };
        }

        const path = input.call.arguments.path?.trim() ?? '';
        if (path.length === 0) {
          return {
            status: 'error',
            error: 'A path is required.'
          };
        }
        const resolved = await resolve(path);
        if (!resolved.entry) {
          return {
            status: 'error',
            error: 'The requested path does not exist.'
          };
        }
        await resolved.parent.removeEntry(resolved.name, {
          recursive: resolved.entry.kind === 'directory'
        });
        return { status: 'ok', shareId: grant.id, path };
      } catch (error) {
        return {
          status: 'error',
          error:
            error instanceof Error
              ? error.message
              : 'The file operation failed.'
        };
      }
    })
  }
}).createMachine({
  id: 'folderSharing',
  context: ({ input }) => ({
    grants: [],
    pendingFolder: null,
    pendingToolCall: null,
    operationCount: 0,
    errorMessage: null,
    onToolResponse: input.onToolResponse ?? null,
    onFolderShared: input.onFolderShared ?? null
  }),
  initial: 'idle',
  on: {
    'conversation.ended': {
      target: '.idle',
      actions: assign({
        grants: () => [],
        pendingFolder: () => null,
        pendingToolCall: () => null,
        operationCount: () => 0,
        errorMessage: () => null
      })
    },
    'tool.callReceived': {
      target: '.executingTool',
      actions: assign({
        pendingToolCall: ({ event }) => event.call
      })
    },
    'tool.callHandled': {
      actions: assign({ pendingToolCall: () => null })
    }
  },
  states: {
    idle: {
      on: {
        'folder.shareRequested': 'choosingFolder',
        'folder.released': {
          actions: assign({
            grants: ({ context, event }) =>
              context.grants.filter(
                (grant) => grant.id !== event.shareId
              )
          })
        }
      }
    },
    choosingFolder: {
      invoke: {
        src: 'pickFolder',
        input: ({ context }) => ({
          startIn: context.grants[context.grants.length - 1]?.handle ?? null
        }),
        onDone: {
          target: 'requestingPermission',
          actions: assign({
            pendingFolder: ({ event }) => event.output,
            errorMessage: () => null,
            pendingToolCall: () => null
          })
        },
        onError: {
          target: 'idle',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof DOMException &&
              event.error.name === 'AbortError'
                ? null
                : event.error instanceof Error
                  ? event.error.message
                  : 'The folder could not be shared.'
          })
        }
      }
    },
    requestingPermission: {
      invoke: {
        src: 'requestPermission',
        input: ({ context }) => {
          if (!context.pendingFolder) {
            throw new Error('A folder selection is required.');
          }
          return { handle: context.pendingFolder };
        },
        onDone: {
          target: 'idle',
          actions: [assign({
            grants: ({ context, event }) => [
              ...context.grants,
              {
                id: `folder-${crypto.randomUUID()}`,
                name: event.output.name,
                handle: event.output
              }
            ],
            pendingFolder: () => null
          }), ({ context }) => {
            const grant = context.grants.at(-1);
            if (grant) context.onFolderShared?.(grant.id);
          }]
        },
        onError: {
          target: 'idle',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The folder could not be shared.'
          })
        }
      }
    },
    executingTool: {
      invoke: {
        src: 'executeFileTool',
        input: ({ context }) => {
          const call = context.pendingToolCall;
          if (!call) {
            throw new Error('A file tool call is required.');
          }
          const name = call.name;
          if (!isFileToolName(name)) {
            throw new Error(`The ${name} tool is not a file tool.`);
          }
          const toolName: FileToolName = name as FileToolName;
          return {
            grants: context.grants,
            call: {
              name: toolName,
              callId: call.callId,
              contentId: call.contentId,
              arguments: {
                shareId:
                  typeof call.arguments.shareId === 'string'
                    ? call.arguments.shareId
                    : '',
                path:
                  typeof call.arguments.path === 'string'
                    ? call.arguments.path
                    : undefined,
                content:
                  typeof call.arguments.content === 'string'
                    ? call.arguments.content
                    : undefined
              }
            }
          };
        },
        onDone: {
          target: 'idle',
          actions: [
            assign({
              operationCount: ({ context }) =>
                context.operationCount + 1,
              errorMessage: () => null
            }),
            ({ context, event }) => {
              const call = context.pendingToolCall;
              if (!call) return;
              context.onToolResponse?.({
                name: call.name,
                callId: call.callId,
                contentId: call.contentId,
                response: event.output
              });
            },
            assign({ pendingToolCall: () => null })
          ]
        },
        onError: {
          target: 'idle',
          actions: [
            ({ context, event }) => {
              const call = context.pendingToolCall;
              if (!call) return;
              context.onToolResponse?.({
                name: call.name,
                callId: call.callId,
                contentId: call.contentId,
                response: {
                  status: 'error',
                  error:
                    event.error instanceof Error
                      ? event.error.message
                      : 'The file operation failed.'
                }
              });
            },
            assign({
              pendingToolCall: () => null,
              errorMessage: ({ event }) =>
                event.error instanceof Error
                  ? event.error.message
                  : 'The file operation failed.'
            })
          ]
        }
      }
    }
  }
});

export type FolderSharingActor = ActorRefFrom<
  typeof folderSharingMachine
>;

export type FolderSharingSnapshot = SnapshotFrom<
  typeof folderSharingMachine
>;

export type FolderSharingController = {
  actor: FolderSharingActor;
};

export const folderSharingContextKey =
  'agent-please:folder-sharing';