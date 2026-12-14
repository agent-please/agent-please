import { assign, fromPromise, setup } from 'xstate';
import {
  BUG_REPORT_TOOL_NAME,
  type BugReportToolCall,
  type BugReportToolResponse
} from './bugReportTool.js';

export type BugReportInput = {
  userId: string;
  fetch?: typeof fetch;
  appVersion?: string;
  onToolResponse?: (response: BugReportToolResponse) => void;
};

type BugReportContext = {
  userId: string;
  fetch: typeof fetch;
  appVersion?: string;
  onToolResponse?: (response: BugReportToolResponse) => void;
  title: string;
  description: string;
  toolCall: BugReportToolCall | null;
  issueUrl: string | null;
  issueNumber: number | null;
  errorMessage: string | null;
};

export type BugReportEvent =
  | {
      type: 'opened';
      title?: string;
      description?: string;
      toolCall?: BugReportToolCall;
    }
  | { type: 'title.changed'; value: string }
  | { type: 'description.changed'; value: string }
  | { type: 'submit.requested' }
  | { type: 'cancelled' }
  | { type: 'closed' };

type SubmitBugReportInput = {
  userId: string;
  fetch: typeof fetch;
  title: string;
  description: string;
  appVersion?: string;
};

type SubmitBugReportResult =
  | { ok: true; issueUrl: string; issueNumber: number }
  | { ok: false; message: string };

export const bugReportMachine = setup({
  types: {
    context: {} as BugReportContext,
    input: {} as BugReportInput,
    events: {} as BugReportEvent
  },
  actors: {
    submitBugReport: fromPromise<
      SubmitBugReportResult,
      SubmitBugReportInput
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
              type: 'bug.report.submitted',
              payload: {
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
              : 'The bug report could not be submitted.'
        };
      }
      const body = (await response.json().catch(() => null)) as {
        type?: string;
        payload?: {
          issueUrl?: string;
          issueNumber?: number;
          error?: { message?: string };
        };
      } | null;
      if (
        !response.ok ||
        body?.type !== 'bug.report.submitted' ||
        typeof body.payload?.issueUrl !== 'string' ||
        typeof body.payload.issueNumber !== 'number'
      ) {
        return {
          ok: false,
          message:
            body?.payload?.error?.message ??
            `Bug report submission returned HTTP ${response.status}.`
        };
      }
      return {
        ok: true,
        issueUrl: body.payload.issueUrl,
        issueNumber: body.payload.issueNumber
      };
    })
  }
}).createMachine({
  id: 'bugReport',
  context: ({ input }) => ({
    userId: input.userId,
    fetch: input.fetch ?? globalThis.fetch.bind(globalThis),
    appVersion: input.appVersion,
    onToolResponse: input.onToolResponse,
    title: '',
    description: '',
    toolCall: null,
    issueUrl: null,
    issueNumber: null,
    errorMessage: null
  }),
  initial: 'closed',
  states: {
    closed: {
      on: {
        opened: {
          target: 'editing',
          actions: assign({
            title: ({ event }) => event.title?.trim() ?? '',
            description: ({ event }) => event.description?.trim() ?? '',
            toolCall: ({ event }) => event.toolCall ?? null,
            issueUrl: () => null,
            issueNumber: () => null,
            errorMessage: () => null
          })
        }
      }
    },
    editing: {
      on: {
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
              name: BUG_REPORT_TOOL_NAME,
              callId: context.toolCall.callId,
              contentId: context.toolCall.contentId,
              response: { status: 'cancelled' }
            });
          }
        }
      }
    },
    submitting: {
      invoke: {
        src: 'submitBugReport',
        input: ({ context }) => ({
          userId: context.userId,
          fetch: context.fetch,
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
                event.output.ok ? event.output.issueNumber : null
            })
          },
          {
            target: 'failed',
            actions: [
              ({ context, event }) => {
                if (!context.toolCall) return;
                context.onToolResponse?.({
                  name: BUG_REPORT_TOOL_NAME,
                  callId: context.toolCall.callId,
                  contentId: context.toolCall.contentId,
                  response: {
                    status: 'failed',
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
                name: BUG_REPORT_TOOL_NAME,
                callId: context.toolCall.callId,
                contentId: context.toolCall.contentId,
                response: {
                  status: 'failed',
                  error:
                    event.error instanceof Error
                      ? event.error.message
                      : 'The bug report could not be submitted.'
                }
              });
            },
            assign({
              errorMessage: ({ event }) =>
                event.error instanceof Error
                  ? event.error.message
                  : 'The bug report could not be submitted.',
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
          name: BUG_REPORT_TOOL_NAME,
          callId: context.toolCall.callId,
          contentId: context.toolCall.contentId,
          response: {
            status: 'submitted',
            issueUrl: context.issueUrl,
            issueNumber: context.issueNumber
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
              name: BUG_REPORT_TOOL_NAME,
              callId: context.toolCall.callId,
              contentId: context.toolCall.contentId,
              response: {
                status: 'failed',
                error: context.errorMessage
              }
            });
          }
        }
      }
    }
  }
});