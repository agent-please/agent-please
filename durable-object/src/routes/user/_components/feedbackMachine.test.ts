import { afterEach, describe, expect, test, vi } from 'vitest';
import type { WorkerEnvironment } from '../../../lib/types.js';
import {
  buildFeedbackBody,
  submitFeedback,
  type FeedbackDraft,
  type FeedbackInput,
  type FeedbackResult
} from './feedbackMachine.js';

const draft: FeedbackDraft = {
  kind: 'bug',
  title: 'Camera preview is sideways',
  description:
    'The front camera preview rotates when I switch cameras.\n\nSteps: open a live conversation, share the camera, switch to the front camera.',
  platform: 'ios',
  appVersion: '9'
};

const appPrivateKey = await testPrivateKey();

function environment(
  overrides: Partial<WorkerEnvironment> = {}
): WorkerEnvironment {
  return {
    GITHUB_APP_ID: `test-app-${crypto.randomUUID()}`,
    GITHUB_APP_INSTALLATION_ID: String(
      Math.floor(Math.random() * 1_000_000_000)
    ),
    GITHUB_APP_PRIVATE_KEY: appPrivateKey,
    GITHUB_ISSUE_REPOSITORY: 'agent-please/agent-please',
    ...overrides
  } as WorkerEnvironment;
}

function submitTestFeedback(
  input: Omit<FeedbackInput, 'supportId' | 'userId'>
): Promise<FeedbackResult> {
  if (input.fetchImpl) {
    vi.stubGlobal('fetch', input.fetchImpl);
  }
  return submitFeedback({
    supportId: 'test-support-id',
    userId: 'test-user-id',
    ...input
  });
}

async function testPrivateKey(): Promise<string> {
  const keyPair = await crypto.subtle.generateKey(
    {
      name: 'RSASSA-PKCS1-v1_5',
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: 'SHA-256'
    },
    true,
    ['sign', 'verify']
  );
  const pkcs8 = await crypto.subtle.exportKey(
    'pkcs8',
    keyPair.privateKey
  );
  const bytes = new Uint8Array(pkcs8);
  let binary = '';
  for (const byte of bytes) {
    binary += String.fromCharCode(byte);
  }
  const base64 = btoa(binary);
  const lines = base64.match(/.{1,64}/g)?.join('\n') ?? base64;
  return `-----BEGIN PRIVATE KEY-----\n${lines}\n-----END PRIVATE KEY-----`;
}

function mcpEvent(payload: unknown): Response {
  return new Response(
    `event: message\ndata: ${JSON.stringify(payload)}\n\n`,
    {
      status: 200,
      headers: {
        'content-type': 'text/event-stream',
        'mcp-session-id': 'test-session'
      }
    }
  );
}

function hostedMcpFetch(
  requests: { url: string; init?: RequestInit }[],
  issueUrl: string
): typeof fetch {
  return async (url, init) => {
    requests.push({ url: String(url), init });
    if (String(url).endsWith('/access_tokens')) {
      return Response.json(
        {
          token: 'installation-token',
          expires_at: new Date(
            Date.now() + 60 * 60 * 1000
          ).toISOString(),
          permissions: { issues: 'write' },
          repository_selection: 'selected'
        },
        { status: 201 }
      );
    }
    const body = JSON.parse(String(init?.body));
    if (body.method === 'initialize') {
      return mcpEvent({ jsonrpc: '2.0', id: 1, result: {} });
    }
    if (body.method === 'tools/call') {
      return mcpEvent({
        jsonrpc: '2.0',
        id: 2,
        result: {
          content: [
            {
              type: 'text',
              text: JSON.stringify({ id: 'issue-id', url: issueUrl })
            }
          ]
        }
      });
    }
    throw new Error(`Unexpected MCP method: ${body.method}`);
  };
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('feedback machine', () => {
  test('builds an issue body with platform and app version', () => {
    expect(buildFeedbackBody(draft, 'test-support-id')).toBe(
      `${draft.description.trim()}\n\n---\nType: Bug report · platform: ios · app version: 9 · support reference: test-support-id`
    );
  });

  test('creates a GitHub issue with the submitted feedback', async () => {
    const requests: { url: string; init?: RequestInit }[] = [];
    const result = await submitTestFeedback({
      environment: environment(),
      draft,
      fetchImpl: hostedMcpFetch(
        requests,
        'https://github.com/agent-please/agent-please/issues/42'
      )
    });

    expect(result).toEqual({
      ok: true,
      issueNumber: 42,
      issueUrl: 'https://github.com/agent-please/agent-please/issues/42',
      kind: 'bug',
      supportId: 'test-support-id'
    });
    expect(requests).toHaveLength(3);
    expect(requests[0]?.url).toContain(
      'https://api.github.com/app/installations/'
    );
    expect(requests[0]?.url).toContain('/access_tokens');
    expect(requests[1]?.url).toBe(
      'https://api.githubcopilot.com/mcp/x/issues'
    );
    expect(requests[1]?.init?.headers).toMatchObject({
      authorization: 'Bearer installation-token'
    });
    expect(JSON.parse(String(requests[2]?.init?.body))).toMatchObject({
      method: 'tools/call',
      params: {
        name: 'issue_write',
        arguments: {
          method: 'create',
          owner: 'agent-please',
          repo: 'agent-please',
          title: draft.title,
          body: buildFeedbackBody(draft, 'test-support-id'),
          labels: ['bug']
        }
      }
    });
  });

  test('surfaces the GitHub status and response body verbatim', async () => {
    const result = await submitTestFeedback({
      environment: environment(),
      draft,
      fetchImpl: async (url) => {
        if (String(url).endsWith('/access_tokens')) {
          return Response.json(
            {
              token: 'installation-token',
              expires_at: new Date(
                Date.now() + 60 * 60 * 1000
              ).toISOString()
            },
            { status: 201 }
          );
        }
        return new Response('{"message":"Validation Failed"}', {
          status: 422
        });
      }
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.code).toBe('github_mcp_failed');
      expect(result.error.message).toBe(
        'GitHub MCP returned HTTP 422: {"message":"Validation Failed"}'
      );
      expect(result.error.retryable).toBe(false);
    }
  });

  test('rejects an invalid title before calling GitHub', async () => {
    let called = false;
    const result = await submitTestFeedback({
      environment: environment(),
      draft: { ...draft, title: '   ' },
      fetchImpl: async () => {
        called = true;
        return Response.json({});
      }
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.code).toBe('invalid_feedback_title');
    }
    expect(called).toBe(false);
  });

  test('reports missing GitHub App credentials as not configured', async () => {
    const result = await submitTestFeedback({
      environment: environment({
        GITHUB_APP_ID: undefined,
        GITHUB_APP_INSTALLATION_ID: undefined,
        GITHUB_APP_PRIVATE_KEY: undefined
      }),
      draft,
      fetchImpl: async () => Response.json({})
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.code).toBe('feedback_not_configured');
      expect(result.error.retryable).toBe(false);
    }
  });

  test('creates an issue with an Issues-only GitHub App installation token', async () => {
    const privateKey = await testPrivateKey();
    const appId = `test-app-${crypto.randomUUID()}`;
    const installationId = String(
      Math.floor(Math.random() * 1_000_000_000)
    );
    const requests: { url: string; init?: RequestInit }[] = [];
    const fetchImpl: typeof fetch = async (url, init) => {
      if (
        String(url).endsWith(
          `/app/installations/${installationId}/access_tokens`
        )
      ) {
        requests.push({ url: String(url), init });
        expect(JSON.parse(String(init?.body))).toMatchObject({
          repositories: ['agent-please'],
          permissions: { issues: 'write' }
        });
        return Response.json(
          {
            token: 'installation-token',
            expires_at: new Date(
              Date.now() + 60 * 60 * 1000
            ).toISOString(),
            permissions: { issues: 'write' },
            repository_selection: 'selected'
          },
          { status: 201 }
        );
      }
      return hostedMcpFetch(
        requests,
        'https://github.com/agent-please/agent-please/issues/43'
      )(url, init);
    };
    vi.stubGlobal('fetch', fetchImpl);

    const result = await submitTestFeedback({
      environment: environment({
        GITHUB_APP_ID: appId,
        GITHUB_APP_INSTALLATION_ID: installationId,
        GITHUB_APP_PRIVATE_KEY: privateKey
      }),
      draft,
      fetchImpl
    });

    expect(result).toEqual({
      ok: true,
      issueNumber: 43,
      issueUrl: 'https://github.com/agent-please/agent-please/issues/43',
      kind: 'bug',
      supportId: 'test-support-id'
    });
    expect(requests).toHaveLength(3);
    expect(requests[0]?.url).toBe(
      `https://api.github.com/app/installations/${installationId}/access_tokens`
    );
    expect(requests[0]?.init?.headers).toMatchObject({
      authorization: expect.stringMatching(/^bearer .+\..+\..+$/i)
    });
    expect(requests[1]?.init?.headers).toMatchObject({
      authorization: 'Bearer installation-token'
    });
    expect(requests[2]?.init?.headers).toMatchObject({
      authorization: 'Bearer installation-token'
    });
  });

  test('rejects a partial GitHub App configuration', async () => {
    let called = false;
    const result = await submitTestFeedback({
      environment: environment({
        GITHUB_APP_ID: '12345',
        GITHUB_APP_INSTALLATION_ID: undefined,
        GITHUB_APP_PRIVATE_KEY: undefined
      }),
      draft,
      fetchImpl: async () => {
        called = true;
        return Response.json({});
      }
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.code).toBe(
        'invalid_github_app_configuration'
      );
      expect(result.error.retryable).toBe(false);
    }
    expect(called).toBe(false);
  });
});