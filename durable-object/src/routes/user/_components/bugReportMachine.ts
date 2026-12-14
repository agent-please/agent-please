import { assign, createActor, fromPromise, setup, waitFor } from 'xstate';
import type { WorkerEnvironment } from '../../../lib/types.js';

export interface BugReportDraft {
  title: string;
  description: string;
  platform: string;
  appVersion?: string;
}

export type BugReportResult =
  | { ok: true; issueNumber: number; issueUrl: string }
  | {
      ok: false;
      error: { code: string; message: string; retryable: boolean };
    };

export interface BugReportInput {
  environment: WorkerEnvironment;
  draft: BugReportDraft;
  fetchImpl?: typeof fetch;
}

type BugReportContext = {
  environment: WorkerEnvironment;
  draft: BugReportDraft;
  fetchImpl?: typeof fetch;
  result: BugReportResult | null;
};

const controlCharacters = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/;

export function buildBugReportBody(draft: BugReportDraft): string {
  const version = draft.appVersion?.trim();
  const platform = draft.platform.trim();
  const footer = [
    'Reported from Agent Please',
    platform ? `platform: ${platform}` : '',
    version ? `app version: ${version}` : ''
  ]
    .filter(Boolean)
    .join(' · ');
  return `${draft.description.trim()}\n\n---\n${footer}`;
}

function invalidResult(
  code: string,
  message: string
): BugReportResult {
  return { ok: false, error: { code, message, retryable: false } };
}

const createGitHubIssue = fromPromise<
  BugReportResult,
  BugReportInput
>(async ({ input }) => {
  const title = input.draft.title.trim();
  const description = input.draft.description.trim();
  const platform = input.draft.platform.trim();
  if (
    title.length === 0 ||
    title.length > 200 ||
    controlCharacters.test(title)
  ) {
    return invalidResult(
      'invalid_bug_report_title',
      'The bug report title must be between 1 and 200 characters.'
    );
  }
  if (
    description.length === 0 ||
    description.length > 20_000 ||
    controlCharacters.test(description)
  ) {
    return invalidResult(
      'invalid_bug_report_description',
      'The bug report description must be between 1 and 20,000 characters.'
    );
  }
  if (
    platform.length === 0 ||
    platform.length > 40 ||
    controlCharacters.test(platform)
  ) {
    return invalidResult(
      'invalid_bug_report_platform',
      'The bug report platform must be between 1 and 40 characters.'
    );
  }
  if (
    input.draft.appVersion !== undefined &&
    (input.draft.appVersion.trim().length > 40 ||
      controlCharacters.test(input.draft.appVersion))
  ) {
    return invalidResult(
      'invalid_bug_report_version',
      'The bug report app version must be at most 40 characters.'
    );
  }

  const token = input.environment.GITHUB_ISSUE_TOKEN?.trim();
  if (!token) {
    return {
      ok: false,
      error: {
        code: 'bug_report_not_configured',
        message: 'Bug reporting is not configured on this server.',
        retryable: false
      }
    };
  }
  const repository =
    input.environment.GITHUB_ISSUE_REPOSITORY?.trim() ||
    'agent-please/agent-please';
  if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repository)) {
    return invalidResult(
      'invalid_bug_report_repository',
      'The configured GitHub issue repository is invalid.'
    );
  }

  const fetchImpl = input.fetchImpl ?? globalThis.fetch.bind(globalThis);
  let response: Response;
  try {
    response = await fetchImpl(
      `https://api.github.com/repos/${repository}/issues`,
      {
        method: 'POST',
        headers: {
          accept: 'application/vnd.github+json',
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
          'user-agent': 'agent-please-bug-reports',
          'x-github-api-version': '2022-11-28'
        },
        body: JSON.stringify({
          title,
          body: buildBugReportBody({
            ...input.draft,
            title,
            description,
            platform
          })
        }),
        signal: AbortSignal.timeout(15_000)
      }
    );
  } catch (error) {
    return {
      ok: false,
      error: {
        code: 'github_issue_network_error',
        message:
          error instanceof Error
            ? error.message
            : 'The GitHub issue request failed.',
        retryable: true
      }
    };
  }

  const responseText = await response.text();
  if (!response.ok) {
    return {
      ok: false,
      error: {
        code: 'github_issue_failed',
        message: `GitHub returned HTTP ${response.status}: ${responseText.slice(0, 8_000)}`,
        retryable: response.status === 429 || response.status >= 500
      }
    };
  }

  let payload: unknown;
  try {
    payload = JSON.parse(responseText);
  } catch {
    return {
      ok: false,
      error: {
        code: 'github_issue_invalid_response',
        message: 'GitHub returned an invalid issue response.',
        retryable: true
      }
    };
  }
  if (
    typeof payload !== 'object' ||
    payload === null ||
    Array.isArray(payload)
  ) {
    return {
      ok: false,
      error: {
        code: 'github_issue_invalid_response',
        message: 'GitHub returned an invalid issue response.',
        retryable: true
      }
    };
  }
  const issue = payload as Record<string, unknown>;
  if (
    typeof issue.number !== 'number' ||
    typeof issue.html_url !== 'string'
  ) {
    return {
      ok: false,
      error: {
        code: 'github_issue_invalid_response',
        message: 'GitHub returned an issue without a number or URL.',
        retryable: true
      }
    };
  }
  return {
    ok: true,
    issueNumber: issue.number,
    issueUrl: issue.html_url
  };
});

export const bugReportMachine = setup({
  types: {
    context: {} as BugReportContext,
    input: {} as BugReportInput,
    output: {} as BugReportResult
  },
  actors: {
    createGitHubIssue
  }
}).createMachine({
  id: 'bugReport',
  context: ({ input }) => ({
    environment: input.environment,
    draft: input.draft,
    fetchImpl: input.fetchImpl,
    result: null
  }),
  initial: 'creating',
  states: {
    creating: {
      invoke: {
        src: 'createGitHubIssue',
        input: ({ context }) => ({
          environment: context.environment,
          draft: context.draft,
          fetchImpl: context.fetchImpl
        }),
        onDone: {
          target: 'done',
          actions: assign({
            result: ({ event }) => event.output
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }) => ({
              ok: false,
              error: {
                code: 'bug_report_failed',
                message:
                  event.error instanceof Error
                    ? event.error.message
                    : 'The bug report could not be submitted.',
                retryable: true
              }
            })
          })
        }
      }
    },
    done: { type: 'final' }
  },
  output: ({ context }) =>
    context.result ?? {
      ok: false,
      error: {
        code: 'bug_report_failed',
        message: 'The bug report did not produce a result.',
        retryable: true
      }
    }
});

export async function submitBugReport(
  input: BugReportInput
): Promise<BugReportResult> {
  const actor = createActor(bugReportMachine, { input }).start();
  try {
    const snapshot = await waitFor(
      actor,
      (current) => current.status === 'done',
      { timeout: 20_000 }
    );
    return snapshot.output ?? {
      ok: false,
      error: {
        code: 'bug_report_failed',
        message: 'The bug report did not produce a result.',
        retryable: true
      }
    };
  } finally {
    actor.stop();
  }
}