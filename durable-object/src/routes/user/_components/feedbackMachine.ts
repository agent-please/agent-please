import { createAppAuth } from '@octokit/auth-app';
import { assign, createActor, fromPromise, setup, waitFor } from 'xstate';
import type { WorkerEnvironment } from '../../../lib/types.js';
import {
  FEEDBACK_KIND_LABELS,
  FEEDBACK_KINDS,
  type FeedbackKind
} from './feedbackTool.js';

export interface FeedbackDraft {
  kind: FeedbackKind;
  title: string;
  description: string;
  platform: string;
  appVersion?: string;
}

export type FeedbackResult =
  | {
      ok: true;
      issueNumber: number;
      issueUrl: string;
      kind: FeedbackKind;
      supportId: string;
    }
  | {
      ok: false;
      error: { code: string; message: string; retryable: boolean };
    };

export interface FeedbackInput {
  environment: WorkerEnvironment;
  draft: FeedbackDraft;
  supportId: string;
  userId: string;
  fetchImpl?: typeof fetch;
}

type FeedbackContext = {
  environment: WorkerEnvironment;
  draft: FeedbackDraft;
  supportId: string;
  userId: string;
  fetchImpl?: typeof fetch;
  result: FeedbackResult | null;
};

const controlCharacters = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/;

type GitHubAppAuth = ReturnType<typeof createAppAuth>;

type GitHubCredential =
  | { kind: 'app'; auth: GitHubAppAuth }
  | { kind: 'none' }
  | { kind: 'invalid'; message: string };

let cachedGitHubAppAuth: GitHubAppAuth | null = null;
let cachedGitHubAppAuthKey: string | null = null;

function resolveGitHubCredential(
  environment: WorkerEnvironment
): GitHubCredential {
  const appId = environment.GITHUB_APP_ID?.trim();
  const installationId = environment.GITHUB_APP_INSTALLATION_ID?.trim();
  const privateKey = environment.GITHUB_APP_PRIVATE_KEY?.trim();
  const appConfigured = Boolean(appId || installationId || privateKey);

  if (appConfigured) {
    if (!appId || !installationId || !privateKey) {
      return {
        kind: 'invalid',
        message:
          'GitHub App authentication requires GITHUB_APP_ID, GITHUB_APP_INSTALLATION_ID, and GITHUB_APP_PRIVATE_KEY.'
      };
    }
    if (!/^\d+$/.test(installationId)) {
      return {
        kind: 'invalid',
        message:
          'GITHUB_APP_INSTALLATION_ID must be the numeric installation ID.'
      };
    }
    const cacheKey = `${appId}:${installationId}`;
    if (
      cachedGitHubAppAuth === null ||
      cachedGitHubAppAuthKey !== cacheKey
    ) {
      cachedGitHubAppAuth = createAppAuth({
        appId,
        installationId,
        privateKey
      });
      cachedGitHubAppAuthKey = cacheKey;
    }
    return { kind: 'app', auth: cachedGitHubAppAuth };
  }

  return { kind: 'none' };
}

export function buildFeedbackBody(
  draft: FeedbackDraft,
  supportId: string
): string {
  const version = draft.appVersion?.trim();
  const platform = draft.platform.trim();
  const footer = [
    `Type: ${FEEDBACK_KIND_LABELS[draft.kind]}`,
    platform ? `platform: ${platform}` : '',
    version ? `app version: ${version}` : '',
    `support reference: ${supportId}`
  ]
    .filter(Boolean)
    .join(' · ');
  return `${draft.description.trim()}\n\n---\n${footer}`;
}

function feedbackLabels(kind: FeedbackKind): string[] {
  switch (kind) {
    case 'bug':
      return ['bug'];
    case 'feature':
      return ['enhancement'];
    case 'feedback':
      return ['feedback'];
  }
}

function invalidResult(
  code: string,
  message: string
): FeedbackResult {
  return { ok: false, error: { code, message, retryable: false } };
}

const GITHUB_MCP_URL = 'https://api.githubcopilot.com/mcp/x/issues';
const MCP_PROTOCOL_VERSION = '2025-06-18';

type FeedbackError = {
  code: string;
  message: string;
  retryable: boolean;
};

type McpIssueResult =
  | { ok: true; issueNumber: number; issueUrl: string }
  | { ok: false; error: FeedbackError };

type McpIssueInput = {
  token: string;
  owner: string;
  repository: string;
  title: string;
  body: string;
  labels: string[];
  fetchImpl: typeof fetch;
};

function invalidMcpResponse(message: string): McpIssueResult {
  return {
    ok: false,
    error: {
      code: 'github_mcp_invalid_response',
      message,
      retryable: true
    }
  };
}

function parseMcpMessages(text: string): Record<string, unknown>[] {
  const messages: Record<string, unknown>[] = [];
  for (const line of text.split('\n')) {
    if (!line.startsWith('data: ')) continue;
    try {
      messages.push(JSON.parse(line.slice(6)) as Record<string, unknown>);
    } catch {
      continue;
    }
  }
  if (messages.length === 0) {
    try {
      messages.push(JSON.parse(text) as Record<string, unknown>);
    } catch {
      return [];
    }
  }
  return messages;
}

async function mcpPost(
  fetchImpl: typeof fetch,
  token: string,
  body: Record<string, unknown>,
  sessionId?: string
): Promise<
  | { ok: true; response: Response; text: string }
  | { ok: false; error: FeedbackError }
> {
  try {
    const response = await fetchImpl(GITHUB_MCP_URL, {
      method: 'POST',
      headers: {
        accept: 'application/json, text/event-stream',
        authorization: `Bearer ${token}`,
        'content-type': 'application/json',
        ...(sessionId
          ? {
              'mcp-protocol-version': MCP_PROTOCOL_VERSION,
              'mcp-session-id': sessionId
            }
          : {})
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(15_000)
    });
    const text = await response.text();
    if (!response.ok) {
      return {
        ok: false,
        error: {
          code: 'github_mcp_failed',
          message: `GitHub MCP returned HTTP ${response.status}: ${text.slice(0, 8_000)}`,
          retryable: response.status === 429 || response.status >= 500
        }
      };
    }
    return { ok: true, response, text };
  } catch (error) {
    return {
      ok: false,
      error: {
        code: 'github_mcp_network_error',
        message:
          error instanceof Error
            ? error.message
            : 'The GitHub MCP request failed.',
        retryable: true
      }
    };
  }
}

async function createIssueWithHostedMcp(
  input: McpIssueInput
): Promise<McpIssueResult> {
  const initialized = await mcpPost(input.fetchImpl, input.token, {
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: {
      protocolVersion: MCP_PROTOCOL_VERSION,
      capabilities: {},
      clientInfo: { name: 'agent-please-feedback', version: '1.0' }
    }
  });
  if (!initialized.ok) return initialized;
  const sessionId = initialized.response.headers.get('mcp-session-id');
  if (!sessionId) {
    return invalidMcpResponse('GitHub MCP did not return a session id.');
  }

  const called = await mcpPost(
    input.fetchImpl,
    input.token,
    {
      jsonrpc: '2.0',
      id: 2,
      method: 'tools/call',
      params: {
        name: 'issue_write',
        arguments: {
          method: 'create',
          owner: input.owner,
          repo: input.repository,
          title: input.title,
          body: input.body,
          labels: input.labels
        }
      }
    },
    sessionId
  );
  if (!called.ok) return called;

  const message = parseMcpMessages(called.text).find(
    (candidate) => candidate.id === 2
  );
  if (!message) {
    return invalidMcpResponse('GitHub MCP returned an invalid tool response.');
  }
  if (message.error !== undefined) {
    const error = message.error as { message?: string };
    return {
      ok: false,
      error: {
        code: 'github_mcp_failed',
        message:
          typeof error.message === 'string'
            ? error.message
            : JSON.stringify(message.error),
        retryable: true
      }
    };
  }

  const result = message.result as
    | { content?: unknown; isError?: boolean }
    | undefined;
  const content = Array.isArray(result?.content) ? result.content : [];
  const textItem = content.find(
    (item): item is { type: string; text: string } =>
      typeof item === 'object' &&
      item !== null &&
      (item as { type?: unknown }).type === 'text' &&
      typeof (item as { text?: unknown }).text === 'string'
  );
  if (!textItem) {
    return invalidMcpResponse('GitHub MCP returned no issue result.');
  }
  if (result?.isError === true) {
    return {
      ok: false,
      error: {
        code: 'github_issue_failed',
        message: textItem.text.slice(0, 8_000),
        retryable: false
      }
    };
  }

  let payload: unknown;
  try {
    payload = JSON.parse(textItem.text);
  } catch {
    return invalidMcpResponse('GitHub MCP returned an invalid issue payload.');
  }
  if (typeof payload !== 'object' || payload === null) {
    return invalidMcpResponse('GitHub MCP returned an invalid issue payload.');
  }
  const issue = payload as Record<string, unknown>;
  const issueUrl = typeof issue.url === 'string' ? issue.url : null;
  const issueNumber = issueUrl
    ? Number(/\/issues\/(\d+)\/?$/.exec(issueUrl)?.[1])
    : Number.NaN;
  if (!issueUrl || !Number.isInteger(issueNumber)) {
    return invalidMcpResponse(
      'GitHub MCP returned an issue without a number or URL.'
    );
  }
  return { ok: true, issueNumber, issueUrl };
}

const createFeedbackIssue = fromPromise<
  FeedbackResult,
  FeedbackInput
>(async ({ input }) => {
  const kind = input.draft.kind;
  const title = input.draft.title.trim();
  const description = input.draft.description.trim();
  const platform = input.draft.platform.trim();
  if (!FEEDBACK_KINDS.includes(kind)) {
    return invalidResult(
      'invalid_feedback_kind',
      'The feedback type must be bug, feature, or feedback.'
    );
  }
  if (
    title.length === 0 ||
    title.length > 200 ||
    controlCharacters.test(title)
  ) {
    return invalidResult(
      'invalid_feedback_title',
      'The feedback title must be between 1 and 200 characters.'
    );
  }
  if (
    description.length === 0 ||
    description.length > 20_000 ||
    controlCharacters.test(description)
  ) {
    return invalidResult(
      'invalid_feedback_description',
      'The feedback description must be between 1 and 20,000 characters.'
    );
  }
  if (
    platform.length === 0 ||
    platform.length > 40 ||
    controlCharacters.test(platform)
  ) {
    return invalidResult(
      'invalid_feedback_platform',
      'The feedback platform must be between 1 and 40 characters.'
    );
  }
  if (
    input.draft.appVersion !== undefined &&
    (input.draft.appVersion.trim().length > 40 ||
      controlCharacters.test(input.draft.appVersion))
  ) {
    return invalidResult(
      'invalid_feedback_version',
      'The feedback app version must be at most 40 characters.'
    );
  }

  const repository =
    input.environment.GITHUB_ISSUE_REPOSITORY?.trim() ||
    'agent-please/agent-please';
  if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repository)) {
    return invalidResult(
      'invalid_feedback_repository',
      'The configured GitHub issue repository is invalid.'
    );
  }
  const [owner, repositoryName] = repository.split('/');
  const credential = resolveGitHubCredential(input.environment);
  if (credential.kind === 'invalid') {
    return invalidResult(
      'invalid_github_app_configuration',
      credential.message
    );
  }
  if (credential.kind === 'none') {
    return {
      ok: false,
      error: {
        code: 'feedback_not_configured',
        message: 'Feedback is not configured on this server.',
        retryable: false
      }
    };
  }

  let token: string;
  try {
    const authentication = await credential.auth({
      type: 'installation',
      repositoryNames: [repositoryName],
      permissions: { issues: 'write' }
    });
    token = authentication.token;
  } catch (error) {
    return {
      ok: false,
      error: {
        code: 'github_app_authentication_failed',
        message:
          error instanceof Error
            ? error.message
            : 'GitHub App authentication failed.',
        retryable: true
      }
    };
  }

  const fetchImpl = input.fetchImpl ?? globalThis.fetch.bind(globalThis);
  const issue = await createIssueWithHostedMcp({
    token,
    owner,
    repository: repositoryName,
    title,
    body: buildFeedbackBody(
      {
        ...input.draft,
        kind,
        title,
        description,
        platform
      },
      input.supportId
    ),
    labels: feedbackLabels(kind),
    fetchImpl
  });
  if (!issue.ok) return issue;

  const result = {
    ok: true as const,
    issueNumber: issue.issueNumber,
    issueUrl: issue.issueUrl,
    kind,
    supportId: input.supportId
  };
  console.log(
    JSON.stringify({
      event: 'feedback_submitted',
      supportId: input.supportId,
      userId: input.userId,
      kind,
      issueNumber: issue.issueNumber,
      issueUrl: issue.issueUrl,
      repository
    })
  );
  return result;
});

export const feedbackMachine = setup({
  types: {
    context: {} as FeedbackContext,
    input: {} as FeedbackInput,
    output: {} as FeedbackResult
  },
  actors: {
    createFeedbackIssue
  }
}).createMachine({
  id: 'feedback',
  context: ({ input }) => ({
    environment: input.environment,
    draft: input.draft,
    supportId: input.supportId,
    userId: input.userId,
    fetchImpl: input.fetchImpl,
    result: null
  }),
  initial: 'creating',
  states: {
    creating: {
      invoke: {
        src: 'createFeedbackIssue',
        input: ({ context }) => ({
          environment: context.environment,
          draft: context.draft,
          supportId: context.supportId,
          userId: context.userId,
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
                code: 'feedback_failed',
                message:
                  event.error instanceof Error
                    ? event.error.message
                    : 'The feedback could not be submitted.',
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
        code: 'feedback_failed',
        message: 'The feedback did not produce a result.',
        retryable: true
      }
    }
});

export async function submitFeedback(
  input: FeedbackInput
): Promise<FeedbackResult> {
  const actor = createActor(feedbackMachine, { input }).start();
  try {
    const snapshot = await waitFor(
      actor,
      (current) => current.status === 'done',
      { timeout: 20_000 }
    );
    return snapshot.output ?? {
      ok: false,
      error: {
        code: 'feedback_failed',
        message: 'The feedback did not produce a result.',
        retryable: true
      }
    };
  } finally {
    actor.stop();
  }
}