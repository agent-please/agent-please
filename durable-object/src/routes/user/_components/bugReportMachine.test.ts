import { describe, expect, test } from 'vitest';
import type { WorkerEnvironment } from '../../../lib/types.js';
import {
  buildBugReportBody,
  submitBugReport,
  type BugReportDraft
} from './bugReportMachine.js';

const draft: BugReportDraft = {
  title: 'Camera preview is sideways',
  description:
    'The front camera preview rotates when I switch cameras.\n\nSteps: open a live conversation, share the camera, switch to the front camera.',
  platform: 'ios',
  appVersion: '9'
};

function environment(
  overrides: Partial<WorkerEnvironment> = {}
): WorkerEnvironment {
  return {
    GITHUB_ISSUE_TOKEN: 'github-token',
    GITHUB_ISSUE_REPOSITORY: 'agent-please/agent-please',
    ...overrides
  } as WorkerEnvironment;
}

describe('bug report machine', () => {
  test('builds an issue body with platform and app version', () => {
    expect(buildBugReportBody(draft)).toBe(
      `${draft.description.trim()}\n\n---\nReported from Agent Please · platform: ios · app version: 9`
    );
  });

  test('creates a GitHub issue with the submitted report', async () => {
    const requests: { url: string; init?: RequestInit }[] = [];
    const result = await submitBugReport({
      environment: environment(),
      draft,
      fetchImpl: async (url, init) => {
        requests.push({ url: String(url), init });
        return Response.json(
          {
            number: 42,
            html_url: 'https://github.com/agent-please/agent-please/issues/42'
          },
          { status: 201 }
        );
      }
    });

    expect(result).toEqual({
      ok: true,
      issueNumber: 42,
      issueUrl: 'https://github.com/agent-please/agent-please/issues/42'
    });
    expect(requests).toHaveLength(1);
    expect(requests[0]?.url).toBe(
      'https://api.github.com/repos/agent-please/agent-please/issues'
    );
    expect(requests[0]?.init?.method).toBe('POST');
    expect(requests[0]?.init?.headers).toMatchObject({
      authorization: 'Bearer github-token'
    });
    expect(
      JSON.parse(String(requests[0]?.init?.body))
    ).toEqual({
      title: draft.title,
      body: buildBugReportBody(draft)
    });
  });

  test('surfaces the GitHub status and response body verbatim', async () => {
    const result = await submitBugReport({
      environment: environment(),
      draft,
      fetchImpl: async () =>
        new Response('{"message":"Validation Failed"}', {
          status: 422
        })
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.code).toBe('github_issue_failed');
      expect(result.error.message).toBe(
        'GitHub returned HTTP 422: {"message":"Validation Failed"}'
      );
      expect(result.error.retryable).toBe(false);
    }
  });

  test('rejects an invalid title before calling GitHub', async () => {
    let called = false;
    const result = await submitBugReport({
      environment: environment(),
      draft: { ...draft, title: '   ' },
      fetchImpl: async () => {
        called = true;
        return Response.json({});
      }
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.code).toBe('invalid_bug_report_title');
    }
    expect(called).toBe(false);
  });

  test('reports a missing GitHub token as not configured', async () => {
    const result = await submitBugReport({
      environment: environment({ GITHUB_ISSUE_TOKEN: undefined }),
      draft,
      fetchImpl: async () => Response.json({})
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.code).toBe('bug_report_not_configured');
      expect(result.error.retryable).toBe(false);
    }
  });
});