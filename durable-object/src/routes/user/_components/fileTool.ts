export const FILE_TOOL_DECLARATIONS = [
  {
    name: 'update_artifact',
    description: 'Replace the complete UTF-8 content of an existing artifact in the current conversation’s working folder. Use only when the user requests a change. Use the exact filename, not a path. Report success only after this tool succeeds.',
    parameters: {
      type: 'object',
      properties: {
        filename: { type: 'string', description: 'The existing artifact filename.' },
        content: { type: 'string', description: 'The complete replacement UTF-8 content.' }
      },
      required: ['filename', 'content']
    }
  },
  {
    name: 'save_artifact',
    description: 'Save a UTF-8 artifact in the current conversation’s working folder. Call only when the user requested a file. If the folder has not been configured, the app will ask the user for access. Do not claim the file was saved unless this tool succeeds.',
    parameters: {
      type: 'object',
      properties: {
        filename: { type: 'string', description: 'A filename, not a path, such as summary.md.' },
        content: { type: 'string', description: 'The complete UTF-8 text to save.' }
      },
      required: ['filename', 'content']
    }
  },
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