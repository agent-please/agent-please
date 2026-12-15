export const FEEDBACK_TOOL_NAME = 'submit_feedback';

export const FEEDBACK_KINDS = ['bug', 'feature', 'feedback'] as const;

export type FeedbackKind = (typeof FEEDBACK_KINDS)[number];

export const FEEDBACK_KIND_LABELS: Record<FeedbackKind, string> = {
  bug: 'Bug report',
  feature: 'Feature request',
  feedback: 'General feedback'
};

export const FEEDBACK_TOOL_DESCRIPTION =
  'Send a bug report, feature request, or general feedback to the Agent Please team. Use only when the user explicitly asks to report a bug, request a feature, or give feedback. Collect a short title and a detailed description first, and classify the request as bug, feature, or feedback. The user will review and confirm the feedback before it is submitted. The feedback is posted as a public GitHub issue, so it must not include sensitive information.';

export const FEEDBACK_TOOL_PARAMETERS = {
  type: 'object',
  properties: {
    kind: {
      type: 'string',
      enum: FEEDBACK_KINDS,
      description:
        'The kind of feedback: bug for a defect, feature for a requested capability, feedback for anything else.'
    },
    title: {
      type: 'string',
      description: 'A short, specific issue title, at most 200 characters.'
    },
    description: {
      type: 'string',
      description:
        'What happened or what is wanted, including steps to reproduce, expected behavior, and actual behavior when relevant.'
    }
  },
  required: ['kind', 'title', 'description']
} as const;

export type FeedbackToolArguments = {
  kind: FeedbackKind;
  title: string;
  description: string;
};

export function isFeedbackKind(value: unknown): value is FeedbackKind {
  return (
    typeof value === 'string' &&
    (FEEDBACK_KINDS as readonly string[]).includes(value)
  );
}

export function parseFeedbackToolArguments(
  value: unknown
): FeedbackToolArguments {
  const record =
    typeof value === 'object' && value !== null && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : {};
  return {
    kind: isFeedbackKind(record.kind) ? record.kind : 'feedback',
    title: typeof record.title === 'string' ? record.title : '',
    description:
      typeof record.description === 'string' ? record.description : ''
  };
}

export type FeedbackToolCall = {
  name: string;
  callId: string;
  contentId?: string;
  arguments: FeedbackToolArguments;
};

export type FeedbackToolResponse = {
  name: string;
  callId: string;
  contentId?: string;
  response: Record<string, unknown>;
};