import { assign, fromPromise, setup } from 'xstate';
import {
  FEEDBACK_KINDS,
  FEEDBACK_TOOL_NAME,
  type FeedbackKind,
  type FeedbackToolCall,
  type FeedbackToolResponse
} from '#lib/feedbackTool.js';

export type FeedbackInput = {
  userId: string;
  fetch?: typeof fetch;
  appVersion?: string;
  onToolResponse?: (response: FeedbackToolResponse) => void;
};

type FeedbackContext = {
  userId: string;
  fetch: typeof fetch;
  appVersion?: string;
  onToolResponse?: (response: FeedbackToolResponse) => void;
  kind: FeedbackKind;
  title: string;
  description: string;
  toolCall: FeedbackToolCall | null;
  issueUrl: string | null;
  issueNumber: number | null;
  supportId: string | null;
  errorMessage: string | null;
};

export type FeedbackEvent =
  | {
      type: 'opened';
      kind?: FeedbackKind;
      title?: string;
      description?: string;
      toolCall?: FeedbackToolCall;
    }
  | { type: 'kind.changed'; value: FeedbackKind }
  | { type: 'title.changed'; value: string }
  | { type: 'description.changed'; value: string }
  | { type: 'submit.requested' }
  | { type: 'cancelled' }
  | { type: 'closed' };

type SubmitFeedbackInput = {
  userId: string;
  fetch: typeof fetch;
  kind: FeedbackKind;
  title: string;
  description: string;
  appVersion?: string;
};

type SubmitFeedbackResult =
  | {
      ok: true;
      issueUrl: string;
      issueNumber: number;
      kind: FeedbackKind;
      supportId: string;
    }
  | { ok: false; message: string };

export const feedbackMachine = setup({
  types: {
    context: {} as FeedbackContext,
    input: {} as FeedbackInput,
    events: {} as FeedbackEvent
  },
  actors: {
    submitFeedback: fromPromise<
      SubmitFeedbackResult,
      SubmitFeedbackInput
    >(async ({ input }) => {
      const title = input.title.trim();
      const description = input.description.trim();
      if (title.length === 0 || title.length > 200) {
        return {
          ok: false,
          message: 'The title must be between 1 and 200 characters.'
        };
      }
      if (description.length === 0 || description.length > 20_000) {
        return {
          ok: false,
          message:
            'The description must be between 1 and 20,000 characters.'
        };
      }
      if (!FEEDBACK_KINDS.includes(input.kind)) {
        return {
          ok: false,
          message: 'The feedback type must be bug, feature, or feedback.'
        };
      }
      let response: Response;
      try {
        response = await input.fetch(
          `/user/${encodeURIComponent(input.userId)}/transition`,
          {
            method: 'POST',
            headers: {
              accept: 'application/json',
              'content-type': 'application/json'
            },
            body: JSON.stringify({
              type: 'feedback.submitted',
              payload: {
                kind: input.kind,
                title,
                description,
                platform: 'web',
                ...(input.appVersion
                  ? { appVersion: input.appVersion }
                  : {})
              }
            })
          }
        );
      } catch (error) {
        return {
          ok: false,
          message:
            error instanceof Error
              ? error.message
              : 'The feedback could not be submitted.'
        };
      }
      const body = (await response.json().catch(() => null)) as {
        type?: string;
        payload?: {
          kind?: string;
          issueUrl?: string;
          issueNumber?: number;
          supportId?: string;
          error?: { message?: string };
        };
      } | null;
      const responseKind = body?.payload?.kind;
      if (
        !response.ok ||
        body?.type !== 'feedback.submitted' ||
        !FEEDBACK_KINDS.includes(responseKind as FeedbackKind) ||
        typeof body.payload?.issueUrl !== 'string' ||
        typeof body.payload.issueNumber !== 'number' ||
        typeof body.payload.supportId !== 'string'
      ) {
        return {
          ok: false,
          message:
            body?.payload?.error?.message ??
            `Feedback submission returned HTTP ${response.status}.`
        };
      }
      return {
        ok: true,
        issueUrl: body.payload.issueUrl,
        issueNumber: body.payload.issueNumber,
        kind: responseKind as FeedbackKind,
        supportId: body.payload.supportId
      };
    })
  }
}).createMachine({
  id: 'feedback',
  context: ({ input }) => ({
    userId: input.userId,
    fetch: input.fetch ?? globalThis.fetch.bind(globalThis),
    appVersion: input.appVersion,
    onToolResponse: input.onToolResponse,
    kind: 'feedback',
    title: '',
    description: '',
    toolCall: null,
    issueUrl: null,
    issueNumber: null,
    supportId: null,
    errorMessage: null
  }),
  initial: 'closed',
  states: {
    closed: {
      on: {
        opened: {
          target: 'editing',
          actions: assign({
            kind: ({ event }) => event.kind ?? 'feedback',
            title: ({ event }) => event.title?.trim() ?? '',
            description: ({ event }) => event.description?.trim() ?? '',
            toolCall: ({ event }) => event.toolCall ?? null,
            issueUrl: () => null,
            issueNumber: () => null,
            supportId: () => null,
            errorMessage: () => null
          })
        }
      }
    },
    editing: {
      on: {
        'kind.changed': {
          actions: assign({ kind: ({ event }) => event.value })
        },
        'title.changed': {
          actions: assign({ title: ({ event }) => event.value })
        },
        'description.changed': {
          actions: assign({
            description: ({ event }) => event.value
          })
        },
        'submit.requested': {
          target: 'submitting',
          actions: assign({ errorMessage: () => null })
        },
        cancelled: {
          target: 'closed',
          actions: ({ context }) => {
            if (!context.toolCall) return;
            context.onToolResponse?.({
              name: FEEDBACK_TOOL_NAME,
              callId: context.toolCall.callId,
              contentId: context.toolCall.contentId,
              response: { status: 'cancelled', kind: context.kind }
            });
          }
        }
      }
    },
    submitting: {
      invoke: {
        src: 'submitFeedback',
        input: ({ context }) => ({
          userId: context.userId,
          fetch: context.fetch,
          kind: context.kind,
          title: context.title,
          description: context.description,
          appVersion: context.appVersion
        }),
        onDone: [
          {
            guard: ({ event }) => event.output.ok,
            target: 'submitted',
            actions: assign({
              issueUrl: ({ event }) =>
                event.output.ok ? event.output.issueUrl : null,
              issueNumber: ({ event }) =>
                event.output.ok ? event.output.issueNumber : null,
              supportId: ({ event }) =>
                event.output.ok ? event.output.supportId : null
            })
          },
          {
            target: 'failed',
            actions: [
              ({ context, event }) => {
                if (!context.toolCall) return;
                context.onToolResponse?.({
                  name: FEEDBACK_TOOL_NAME,
                  callId: context.toolCall.callId,
                  contentId: context.toolCall.contentId,
                  response: {
                    status: 'failed',
                    kind: context.kind,
                    error: event.output.ok
                      ? null
                      : event.output.message
                  }
                });
              },
              assign({
                errorMessage: ({ event }) =>
                  event.output.ok ? null : event.output.message,
                toolCall: () => null
              })
            ]
          }
        ],
        onError: {
          target: 'failed',
          actions: [
            ({ context, event }) => {
              if (!context.toolCall) return;
              context.onToolResponse?.({
                name: FEEDBACK_TOOL_NAME,
                callId: context.toolCall.callId,
                contentId: context.toolCall.contentId,
                response: {
                  status: 'failed',
                  kind: context.kind,
                  error:
                    event.error instanceof Error
                      ? event.error.message
                      : 'The feedback could not be submitted.'
                }
              });
            },
            assign({
              errorMessage: ({ event }) =>
                event.error instanceof Error
                  ? event.error.message
                  : 'The feedback could not be submitted.',
              toolCall: () => null
            })
          ]
        }
      }
    },
    submitted: {
      entry: ({ context }) => {
        if (!context.toolCall) return;
        context.onToolResponse?.({
          name: FEEDBACK_TOOL_NAME,
          callId: context.toolCall.callId,
          contentId: context.toolCall.contentId,
          response: {
            status: 'submitted',
            kind: context.kind,
            issueUrl: context.issueUrl,
            issueNumber: context.issueNumber,
            supportId: context.supportId
          }
        });
      },
      on: {
        closed: { target: 'closed' }
      }
    },
    failed: {
      on: {
        'submit.requested': {
          target: 'submitting',
          actions: assign({ errorMessage: () => null })
        },
        cancelled: {
          target: 'closed',
          actions: ({ context }) => {
            if (!context.toolCall) return;
            context.onToolResponse?.({
              name: FEEDBACK_TOOL_NAME,
              callId: context.toolCall.callId,
              contentId: context.toolCall.contentId,
              response: {
                status: 'failed',
                kind: context.kind,
                error: context.errorMessage
              }
            });
          }
        }
      }
    }
  }
});