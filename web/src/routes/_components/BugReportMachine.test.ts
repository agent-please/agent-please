import { createActor, waitFor } from 'xstate';
import { describe, expect, test } from 'vitest';
import {
  bugReportMachine,
  type BugReportInput
} from './BugReportMachine.js';
import type { BugReportToolResponse } from './bugReportTool.js';

function startMachine(
  overrides: Partial<BugReportInput> = {}
) {
  return createActor(bugReportMachine, {
    input: {
      userId: 'user-1',
      fetch: async () =>
        Response.json(
          {
            type: 'bug.report.submitted',
            payload: {
              issueNumber: 42,
              issueUrl:
                'https://github.com/agent-please/agent-please/issues/42'
            }
          },
          { status: 200 }
        ),
      ...overrides
    }
  }).start();
}

describe('bugReportMachine', () => {
  test('submits the report and exposes the issue', async () => {
    const requests: { url: string; body: unknown }[] = [];
    const actor = startMachine({
      fetch: async (url, init) => {
        requests.push({
          url: String(url),
          body: JSON.parse(String(init?.body))
        });
        return Response.json(
          {
            type: 'bug.report.submitted',
            payload: {
              issueNumber: 42,
              issueUrl:
                'https://github.com/agent-please/agent-please/issues/42'
            }
          },
          { status: 200 }
        );
      }
    });
    actor.send({
      type: 'opened',
      title: 'Camera preview is sideways',
      description: 'Switching cameras rotates the preview.'
    });
    actor.send({ type: 'submit.requested' });
    await waitFor(actor, (snapshot) => snapshot.matches('submitted'));

    expect(requests[0]?.url).toBe('/user/user-1/transition');
    expect(requests[0]?.body).toEqual({
      type: 'bug.report.submitted',
      payload: {
        title: 'Camera preview is sideways',
        description: 'Switching cameras rotates the preview.',
        platform: 'web'
      }
    });
    expect(actor.getSnapshot().context.issueNumber).toBe(42);
    expect(actor.getSnapshot().context.issueUrl).toBe(
      'https://github.com/agent-please/agent-please/issues/42'
    );
    actor.stop();
  });

  test('surfaces the backend error message', async () => {
    const actor = startMachine({
      fetch: async () =>
        Response.json(
          {
            type: 'bug.report.failed',
            payload: {
              error: { message: 'GitHub is unavailable.' }
            }
          },
          { status: 503 }
        )
    });
    actor.send({
      type: 'opened',
      title: 'Bug title',
      description: 'Bug description'
    });
    actor.send({ type: 'submit.requested' });
    await waitFor(actor, (snapshot) => snapshot.matches('failed'));

    expect(actor.getSnapshot().context.errorMessage).toBe(
      'GitHub is unavailable.'
    );
    actor.stop();
  });

  test('returns the tool response after a voice-triggered report', async () => {
    const responses: BugReportToolResponse[] = [];
    const actor = startMachine({
      onToolResponse: (response) => responses.push(response)
    });
    actor.send({
      type: 'opened',
      title: 'Voice report',
      description: 'The voice agent collected this report.',
      toolCall: {
        name: 'report_bug',
        callId: 'call-1',
        contentId: 'content-1',
        arguments: {}
      }
    });
    actor.send({ type: 'submit.requested' });
    await waitFor(actor, (snapshot) => snapshot.matches('submitted'));

    expect(responses).toEqual([
      {
        name: 'report_bug',
        callId: 'call-1',
        contentId: 'content-1',
        response: {
          status: 'submitted',
          issueUrl:
            'https://github.com/agent-please/agent-please/issues/42',
          issueNumber: 42
        }
      }
    ]);
    actor.stop();
  });

  test('cancelling returns a tool response so the agent is not left waiting', async () => {
    const responses: BugReportToolResponse[] = [];
    const actor = startMachine({
      onToolResponse: (response) => responses.push(response)
    });
    actor.send({
      type: 'opened',
      title: 'Voice report',
      description: 'The voice agent collected this report.',
      toolCall: { name: 'report_bug', callId: 'call-1', arguments: {} }
    });
    actor.send({ type: 'cancelled' });
    await waitFor(actor, (snapshot) => snapshot.matches('closed'));

    expect(responses).toEqual([
      {
        name: 'report_bug',
        callId: 'call-1',
        contentId: undefined,
        response: { status: 'cancelled' }
      }
    ]);
    actor.stop();
  });
});