import { createActor, waitFor } from 'xstate';
import { describe, expect, test } from 'vitest';
import type { PasskeyUser } from '#lib/authTypes.js';
import { billingMachine } from './BillingMachine.js';

const user: PasskeyUser = {
  id: '7d2d2b74-0b8f-4c31-a924-60c312d5f58a',
  name: 'ada@example.com',
  displayName: 'Ada Lovelace'
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' }
  });
}

describe('billing machine', () => {
  test('loads the wallet and read-only history', async () => {
    const requests: { type: string; payload: unknown }[] = [];
    const actor = createActor(billingMachine, {
      input: {
        user,
        fetch: async (_url, init) => {
          const body = JSON.parse(String(init?.body)) as {
            type: string;
            payload: unknown;
          };
          requests.push(body);
          if (body.type === 'billing.wallet.read') {
            return jsonResponse({
              type: 'billing.wallet',
              payload: {
                wallet: {
                  availableCredits: 250,
                  starterCredits: 100,
                  starterGrantedAt: 1_000,
                  updatedAt: 2_000
                }
              }
            });
          }
          return jsonResponse({
            type: 'billing.history',
            payload: {
              purchases: [
                {
                  id: 'purchase-1',
                  store: 'apple',
                  productId: 'credits_500',
                  credits: 500,
                  amountCents: 500,
                  currency: 'USD',
                  status: 'completed',
                  purchasedAt: 1_500,
                  refundedAt: null
                }
              ],
              sessions: [
                {
                  id: 'session-1',
                  operation: 'live',
                  credits: 100,
                  status: 'charged',
                  createdAt: 1_700,
                  refundedAt: null
                }
              ]
            }
          });
        }
      }
    }).start();

    await waitFor(actor, (snapshot) => snapshot.matches('ready'));
    expect(requests).toEqual([
      { type: 'billing.wallet.read', payload: {} },
      { type: 'billing.history.read', payload: { limit: 50 } }
    ]);
    expect(actor.getSnapshot().context.wallet?.availableCredits).toBe(250);
    expect(actor.getSnapshot().context.purchases).toHaveLength(1);
    expect(actor.getSnapshot().context.sessions).toHaveLength(1);
    actor.stop();
  });

  test('surfaces the server billing error', async () => {
    const actor = createActor(billingMachine, {
      input: {
        user,
        fetch: async () =>
          jsonResponse(
            {
              type: 'billing.failed',
              payload: {
                error: { message: 'Billing is not configured.' }
              }
            },
            503
          )
      }
    }).start();

    await waitFor(actor, (snapshot) => snapshot.matches('failed'));
    expect(actor.getSnapshot().context.errorMessage).toBe(
      'Billing is not configured.'
    );
    actor.stop();
  });
});