import {
  AGENT_PLEASE_AUTH_API_URL,
  AGENT_PLEASE_SESSION_COOKIE_DOMAIN
} from '$app/env/private';
import { createActor, waitFor } from 'xstate';
import type { RequestHandler } from './$types';
import { transitionProxyMachine } from '#lib/TransitionProxyMachine.js';

export const POST: RequestHandler = async ({ params, request, fetch }) => {
  const actor = createActor(transitionProxyMachine, {
    input: {
      authApiUrl: AGENT_PLEASE_AUTH_API_URL,
      actorType: 'pairing',
      actorId: params.pairingId,
      request,
      fetch,
      sessionCookieDomain: AGENT_PLEASE_SESSION_COOKIE_DOMAIN
    }
  }).start();
  const snapshot = await waitFor(actor, (state) => state.status === 'done');
  const output = snapshot.output;
  if (!output) {
    throw new Error('The transition proxy did not produce a response.');
  }
  if (output.kind === 'failed') {
    throw output.error;
  }
  return output.response;
};