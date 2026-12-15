import { assign, fromPromise, setup } from 'xstate';
import type { PasskeyUser } from '#lib/authTypes.js';

export type BillingWallet = {
  availableCredits: number;
  starterCredits: number;
  starterGrantedAt: number;
  updatedAt: number;
};

export type BillingPurchase = {
  id: string;
  store: 'apple' | 'google';
  productId: string;
  credits: number;
  amountCents: number;
  currency: string;
  status: 'completed' | 'refunded';
  purchasedAt: number;
  refundedAt: number | null;
};

export type BillingSession = {
  id: string;
  operation: 'live' | 'thinking' | 'vision' | 'decision';
  credits: number;
  status: 'charged' | 'refunded';
  createdAt: number;
  refundedAt: number | null;
};

export type BillingInput = {
  user: PasskeyUser;
  fetch?: typeof fetch;
};

type BillingContext = {
  user: PasskeyUser;
  fetch: typeof fetch;
  wallet: BillingWallet | null;
  purchases: BillingPurchase[];
  sessions: BillingSession[];
  errorMessage: string | null;
};

type BillingEvent = { type: 'refresh' };

type BillingLoadResult =
  | {
      ok: true;
      wallet: BillingWallet;
      purchases: BillingPurchase[];
      sessions: BillingSession[];
    }
  | { ok: false; message: string };

type BillingLoadInput = {
  user: PasskeyUser;
  fetch: typeof fetch;
};

export const billingMachine = setup({
  types: {
    context: {} as BillingContext,
    input: {} as BillingInput,
    events: {} as BillingEvent
  },
  actors: {
    loadBilling: fromPromise<BillingLoadResult, BillingLoadInput>(
      async ({ input }) => {
        const headers = {
          accept: 'application/json',
          'content-type': 'application/json'
        };
        const post = async (
          type: 'billing.wallet.read' | 'billing.history.read',
          payload: Record<string, unknown>
        ): Promise<{
          response: Response;
          body: {
            type?: string;
            payload?: {
              wallet?: BillingWallet;
              purchases?: BillingPurchase[];
              sessions?: BillingSession[];
              error?: { message?: string };
            };
          };
        }> => {
          const response = await input.fetch(
            `/user/${encodeURIComponent(input.user.id)}/transition`,
            {
              method: 'POST',
              headers,
              body: JSON.stringify({ type, payload })
            }
          );
          return {
            response,
            body: (await response.json()) as {
              type?: string;
              payload?: {
                wallet?: BillingWallet;
                purchases?: BillingPurchase[];
                sessions?: BillingSession[];
                error?: { message?: string };
              };
            }
          };
        };
        const walletResult = await post('billing.wallet.read', {});
        if (!walletResult.response.ok) {
          return {
            ok: false,
            message:
              walletResult.body.payload?.error?.message ??
              `Billing wallet returned HTTP ${walletResult.response.status}`
          };
        }
        const wallet = walletResult.body.payload?.wallet;
        if (walletResult.body.type !== 'billing.wallet' || !wallet) {
          return {
            ok: false,
            message: 'The billing wallet response was invalid.'
          };
        }
        const historyResult = await post('billing.history.read', {
          limit: 50
        });
        if (!historyResult.response.ok) {
          return {
            ok: false,
            message:
              historyResult.body.payload?.error?.message ??
              `Billing history returned HTTP ${historyResult.response.status}`
          };
        }
        if (historyResult.body.type !== 'billing.history') {
          return {
            ok: false,
            message: 'The billing history response was invalid.'
          };
        }
        return {
          ok: true,
          wallet,
          purchases: historyResult.body.payload?.purchases ?? [],
          sessions: historyResult.body.payload?.sessions ?? []
        };
      }
    )
  }
}).createMachine({
  id: 'billing',
  context: ({ input }) => ({
    user: input.user,
    fetch: input.fetch ?? globalThis.fetch.bind(globalThis),
    wallet: null,
    purchases: [],
    sessions: [],
    errorMessage: null
  }),
  initial: 'loading',
  states: {
    loading: {
      invoke: {
        src: 'loadBilling',
        input: ({ context }) => ({
          user: context.user,
          fetch: context.fetch
        }),
        onDone: [
          {
            guard: ({ event }) => event.output.ok,
            target: 'ready',
            actions: assign({
              wallet: ({ event }) =>
                event.output.ok ? event.output.wallet : null,
              purchases: ({ event }) =>
                event.output.ok ? event.output.purchases : [],
              sessions: ({ event }) =>
                event.output.ok ? event.output.sessions : [],
              errorMessage: () => null
            })
          },
          {
            target: 'failed',
            actions: assign({
              errorMessage: ({ event }) =>
                event.output.ok ? null : event.output.message
            })
          }
        ],
        onError: {
          target: 'failed',
          actions: assign({
            errorMessage: ({ event }) =>
              event.error instanceof Error
                ? event.error.message
                : 'The billing request failed.'
          })
        }
      }
    },
    ready: {
      on: {
        refresh: { target: 'loading' }
      }
    },
    failed: {
      on: {
        refresh: { target: 'loading' }
      }
    }
  }
});