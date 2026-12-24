export const FILE_TOOL_NAMES = [
  'list_files',
  'read_file',
  'write_file',
  'create_directory',
  'delete_path'
] as const;

export const FILE_TOOL_DECLARATIONS = [
  {
    name: 'list_files',
    description:
      'List files and directories inside a folder the user has shared in this conversation. Use the logical shareId from the shared-folder context. The path is relative to that folder; use an empty path for its root.',
    parameters: {
      type: 'object',
      properties: {
        shareId: {
          type: 'string',
          description: 'The logical shared-folder identifier.'
        },
        path: {
          type: 'string',
          description: 'A relative directory path inside the shared folder.'
        }
      },
      required: ['shareId']
    }
  },
  {
    name: 'read_file',
    description:
      'Read a UTF-8 text file directly from a folder the user has shared in this conversation. Use a path relative to that shared folder.',
    parameters: {
      type: 'object',
      properties: {
        shareId: {
          type: 'string',
          description: 'The logical shared-folder identifier.'
        },
        path: {
          type: 'string',
          description: 'The relative file path inside the shared folder.'
        }
      },
      required: ['shareId', 'path']
    }
  },
  {
    name: 'write_file',
    description:
      'Create or overwrite a UTF-8 text file directly in a folder the user has shared in this conversation. The user has granted read/write access to that folder.',
    parameters: {
      type: 'object',
      properties: {
        shareId: {
          type: 'string',
          description: 'The logical shared-folder identifier.'
        },
        path: {
          type: 'string',
          description: 'The relative file path inside the shared folder.'
        },
        content: {
          type: 'string',
          description: 'The complete UTF-8 text content to write.'
        }
      },
      required: ['shareId', 'path', 'content']
    }
  },
  {
    name: 'create_directory',
    description:
      'Create a directory and any missing parents directly in a folder the user has shared in this conversation.',
    parameters: {
      type: 'object',
      properties: {
        shareId: {
          type: 'string',
          description: 'The logical shared-folder identifier.'
        },
        path: {
          type: 'string',
          description: 'The relative directory path to create.'
        }
      },
      required: ['shareId', 'path']
    }
  },
  {
    name: 'delete_path',
    description:
      'Delete a file or directory directly from a folder the user has shared in this conversation. Directory deletion is recursive.',
    parameters: {
      type: 'object',
      properties: {
        shareId: {
          type: 'string',
          description: 'The logical shared-folder identifier.'
        },
        path: {
          type: 'string',
          description: 'The relative path to delete.'
        }
      },
      required: ['shareId', 'path']
    }
  }
] as const;

export function isFileToolName(value: string): boolean {
  return (FILE_TOOL_NAMES as readonly string[]).includes(value);
}