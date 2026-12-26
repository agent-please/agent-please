import { createActor, waitFor } from 'xstate';
import { describe, expect, test } from 'vitest';
import {
  feedbackMachine,
  type FeedbackInput
} from './FeedbackMachine.js';
import type { FeedbackToolResponse } from '#lib/feedbackTool.js';

function startMachine(
  overrides: Partial<FeedbackInput> = {}
) {
  return createActor(feedbackMachine, {
    input: {
      userId: 'user-1',
      fetch: async () =>
        Response.json(
          {
            type: 'feedback.submitted',
            payload: {
              issueNumber: 42,
              issueUrl:
                'https://github.com/agent-please/agent-please/issues/42',
              kind: 'feedback',
              supportId: 'test-support-id'
            }
          },
          { status: 200 }
        ),
      ...overrides
    }
  }).start();
}

describe('feedbackMachine', () => {
  test('defaults to general feedback and changes kind', () => {
    const actor = startMachine();
    actor.send({ type: 'opened' });
    expect(actor.getSnapshot().context.kind).toBe('feedback');

    actor.send({ type: 'kind.changed', value: 'feature' });
    expect(actor.getSnapshot().context.kind).toBe('feature');
    actor.stop();
  });

  test('submits the feedback and exposes the issue', async () => {
    const requests: { url: string; body: unknown }[] = [];
    const actor = startMachine({
      fetch: async (url, init) => {
        requests.push({
          url: String(url),
          body: JSON.parse(String(init?.body))
        });
        return Response.json(
          {
            type: 'feedback.submitted',
            payload: {
              issueNumber: 42,
              issueUrl:
                'https://github.com/agent-please/agent-please/issues/42',
              kind: 'bug',
              supportId: 'test-support-id'
            }
          },
          { status: 200 }
        );
      }
    });
    actor.send({
      type: 'opened',
      kind: 'bug',
      title: 'Camera preview is sideways',
      description: 'Switching cameras rotates the preview.'
    });
    actor.send({ type: 'submit.requested' });
    await waitFor(actor, (snapshot) => snapshot.matches('submitted'));

    expect(requests[0]?.url).toBe('/user/user-1/transition');
    expect(requests[0]?.body).toEqual({
      type: 'feedback.submitted',
      payload: {
        kind: 'bug',
        title: 'Camera preview is sideways',
        description: 'Switching cameras rotates the preview.',
        platform: 'web'
      }
    });
    expect(actor.getSnapshot().context.issueNumber).toBe(42);
    expect(actor.getSnapshot().context.issueUrl).toBe(
      'https://github.com/agent-please/agent-please/issues/42'
    );
    expect(actor.getSnapshot().context.supportId).toBe(
      'test-support-id'
    );
    actor.stop();
  });

  test('surfaces the backend error message', async () => {
    const actor = startMachine({
      fetch: async () =>
        Response.json(
          {
            type: 'feedback.failed',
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

  test('returns the tool response after voice-triggered feedback', async () => {
    const responses: FeedbackToolResponse[] = [];
    const actor = startMachine({
      fetch: async () =>
        Response.json(
          {
            type: 'feedback.submitted',
            payload: {
              issueNumber: 42,
              issueUrl:
                'https://github.com/agent-please/agent-please/issues/42',
              kind: 'feature',
              supportId: 'test-support-id'
            }
          },
          { status: 200 }
        ),
      onToolResponse: (response) => responses.push(response)
    });
    actor.send({
      type: 'opened',
      kind: 'feature',
      title: 'Voice feedback',
      description: 'The voice agent collected this feedback.',
      toolCall: {
        name: 'submit_feedback',
        callId: 'call-1',
        contentId: 'content-1',
        arguments: {
          kind: 'feature',
          title: 'Voice feedback',
          description: 'The voice agent collected this feedback.'
        }
      }
    });
    actor.send({ type: 'submit.requested' });
    await waitFor(actor, (snapshot) => snapshot.matches('submitted'));

    expect(responses).toEqual([
      {
        name: 'submit_feedback',
        callId: 'call-1',
        contentId: 'content-1',
        response: {
          status: 'submitted',
          kind: 'feature',
          issueUrl:
            'https://github.com/agent-please/agent-please/issues/42',
          issueNumber: 42,
          supportId: 'test-support-id'
        }
      }
    ]);
    actor.stop();
  });

  test('cancelling returns a tool response so the agent is not left waiting', async () => {
    const responses: FeedbackToolResponse[] = [];
    const actor = startMachine({
      onToolResponse: (response) => responses.push(response)
    });
    actor.send({
      type: 'opened',
      kind: 'bug',
      title: 'Voice feedback',
      description: 'The voice agent collected this feedback.',
      toolCall: {
        name: 'submit_feedback',
        callId: 'call-1',
        arguments: {
          kind: 'bug',
          title: 'Voice feedback',
          description: 'The voice agent collected this feedback.'
        }
      }
    });
    actor.send({ type: 'cancelled' });
    await waitFor(actor, (snapshot) => snapshot.matches('closed'));

    expect(responses).toEqual([
      {
        name: 'submit_feedback',
        callId: 'call-1',
        contentId: undefined,
        response: { status: 'cancelled', kind: 'bug' }
      }
    ]);
    actor.stop();
  });
});