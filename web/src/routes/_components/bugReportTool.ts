export const BUG_REPORT_TOOL_NAME = 'report_bug';

export const BUG_REPORT_TOOL_DESCRIPTION =
  'Create a bug report for the Agent Please team. Use only when the user explicitly asks to report a bug or issue. Collect a short title and a detailed description first. The user will review and confirm the report before it is submitted. The report is posted as a public GitHub issue, so it must not include sensitive information.';

export const BUG_REPORT_TOOL_PARAMETERS = {
  type: 'object',
  properties: {
    title: {
      type: 'string',
      description: 'A short, specific issue title, at most 200 characters.'
    },
    description: {
      type: 'string',
      description:
        'What happened, including steps to reproduce, expected behavior, and actual behavior.'
    }
  },
  required: ['title', 'description']
} as const;

export type BugReportToolCall = {
  name: string;
  callId: string;
  contentId?: string;
  arguments: unknown;
};

export type BugReportToolResponse = {
  name: string;
  callId: string;
  contentId?: string;
  response: Record<string, unknown>;
};