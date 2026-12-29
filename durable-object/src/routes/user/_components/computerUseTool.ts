export const COMPUTER_USE_TOOL_NAME = 'computer_use';

export const COMPUTER_USE_TOOL_DESCRIPTION =
  'Operate the user\'s desktop computer through accessibility controls. Use this for tasks that require opening apps, navigating desktop UI, or interacting with the user\'s logged-in browser. Do not use it for reading or writing files in the shared working folder.';

export const COMPUTER_USE_TOOL_PARAMETERS = {
  type: 'object',
  properties: {
    goal: {
      type: 'string',
      description:
        'A concise description of the desktop task to accomplish.'
    },
    inputs: {
      type: 'object',
      description:
        'Literal values the user explicitly provided for the task, keyed by purpose (for example query or text).',
      additionalProperties: {
        type: 'string'
      }
    }
  },
  required: ['goal']
} as const;