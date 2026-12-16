import { env } from 'cloudflare:workers';
import { runInDurableObject } from 'cloudflare:test';
import { createActor, fromPromise, waitFor } from 'xstate';
import { describe, expect, test, vi } from 'vitest';
import type { User } from '../../user.js';
import {
  billingMachine,
  fetchAppleTransaction,
  type BillingCommand,
  type BillingResult
} from './billingMachine.js';

const userId = 'user-id';
const sessionId = 'session-id';

function prepareStorage(storage: DurableObjectStorage): void {
  storage.transactionSync(() => {
    storage.sql.exec(`
      CREATE TABLE IF NOT EXISTS user_profile (
        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
        id TEXT NOT NULL UNIQUE,
        webauthn_user_id TEXT NOT NULL UNIQUE,
        name TEXT NOT NULL,
        display_name TEXT NOT NULL,
        created_at INTEGER NOT NULL
      ) STRICT
    `);
    storage.sql.exec(`
      CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL REFERENCES user_profile(id) ON DELETE CASCADE,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      ) STRICT
    `);
    storage.sql.exec(
      `INSERT OR REPLACE INTO user_profile (
         singleton, id, webauthn_user_id, name, display_name, created_at
       ) VALUES (1, ?, ?, ?, ?, ?)`,
      userId,
      'webauthn-user-id',
      'ada@example.com',
      'Ada Lovelace',
      1_000
    );
    storage.sql.exec(
      `INSERT OR REPLACE INTO sessions (
         id, user_id, created_at, expires_at
       ) VALUES (?, ?, ?, ?)`,
      sessionId,
      userId,
      1_000,
      2_000_000_000_000
    );
  });
}

async function runBilling(
  storage: DurableObjectStorage,
  command: BillingCommand,
  overrides: Record<string, unknown> = {}
): Promise<BillingResult> {
  const actor = createActor(
    billingMachine.provide({ actors: overrides as never }),
    {
      input: {
        storage,
        environment: env,
        command
      }
    }
  ).start();
  const snapshot = await waitFor(
    actor,
    (current) => current.status === 'done',
    { timeout: 10_000 }
  );
  actor.stop();
  if (!snapshot.output) {
    throw new Error('The billing machine did not produce a result.');
  }
  return snapshot.output;
}

function walletCommand(
  overrides: Partial<Extract<BillingCommand, { type: 'billing.wallet.read' }>> = {}
): BillingCommand {
  return {
    type: 'billing.wallet.read',
    commandId: 'wallet-read',
    userId,
    sessionId,
    currentTime: 2_000,
    ...overrides
  };
}

function chargeCommand(
  overrides: Partial<
    Extract<BillingCommand, { type: 'billing.session.charge' }>
  > = {}
): BillingCommand {
  return {
    type: 'billing.session.charge',
    commandId: 'charge-1',
    userId,
    sessionId,
    currentTime: 2_000,
    operation: 'live',
    ...overrides
  };
}

function signedTransaction(transactionId: string): string {
  const payload = btoa(JSON.stringify({ transactionId }))
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/g, '');
  return `header.${payload}.signature`;
}

describe('Apple transaction lookup', () => {
  test.each([401, 404])(
    'falls back to sandbox when production returns HTTP %i',
    async (status) => {
      const requestedHosts: string[] = [];
      vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
        const host = new URL(String(input)).hostname;
        requestedHosts.push(host);
        if (host === 'api.storekit.itunes.apple.com') {
          return new Response('production unavailable', { status });
        }
        return Response.json({
          signedTransactionInfo: signedTransaction('apple-transaction')
        });
      });

      try {
        const transaction = await fetchAppleTransaction(
          { BILLING_APPLE_ENVIRONMENT: 'production' } as never,
          'token',
          'apple-transaction'
        );

        expect(transaction.transactionId).toBe('apple-transaction');
        expect(requestedHosts).toEqual([
          'api.storekit.itunes.apple.com',
          'api.storekit-sandbox.itunes.apple.com'
        ]);
      } finally {
        vi.unstubAllGlobals();
      }
    }
  );

  test('does not query sandbox after a successful production lookup', async () => {
    const requestedHosts: string[] = [];
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      requestedHosts.push(new URL(String(input)).hostname);
      return Response.json({
        signedTransactionInfo: signedTransaction('apple-transaction')
      });
    });

    try {
      await fetchAppleTransaction(
        { BILLING_APPLE_ENVIRONMENT: 'production' } as never,
        'token',
        'apple-transaction'
      );

      expect(requestedHosts).toEqual(['api.storekit.itunes.apple.com']);
    } finally {
      vi.unstubAllGlobals();
    }
  });
});

describe('billing machine', () => {
  test('grants the one-time starter credit on the first wallet read', async () => {
    const stub = env.USER.getByName(`billing-wallet-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      const first = await runBilling(state.storage, walletCommand());
      const second = await runBilling(
        state.storage,
        walletCommand({ commandId: 'wallet-read-2' })
      );

      expect(first).toMatchObject({
        ok: true,
        kind: 'billingWallet',
        wallet: { availableCredits: 100, starterCredits: 100 }
      });
      expect(second).toMatchObject({
        ok: true,
        kind: 'billingWallet',
        wallet: { availableCredits: 100 }
      });
    });
  });

  test('charges one credit per conversation and rejects a new conversation when the balance is exhausted', async () => {
    const stub = env.USER.getByName(`billing-charge-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      await runBilling(state.storage, walletCommand());
      const first = await runBilling(
        state.storage,
        chargeCommand({ commandId: 'first-conversation' })
      );
      state.storage.sql.exec(
        'UPDATE billing_wallet SET available_credits = 0 WHERE singleton = 1'
      );
      const second = await runBilling(
        state.storage,
        chargeCommand({ commandId: 'resumed-conversation' })
      );

      expect(first).toMatchObject({
        ok: true,
        kind: 'billingCharge',
        charge: { operation: 'live', credits: 1, status: 'charged' },
        wallet: { availableCredits: 99 }
      });
      expect(second).toMatchObject({
        ok: false,
        error: {
          code: 'insufficient_credits',
          message:
            'This conversation requires 1 credit. Your balance is 0 credits.'
        }
      });
    });
  });

  test('does not double-charge a repeated command id', async () => {
    const stub = env.USER.getByName(`billing-repeat-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      await runBilling(state.storage, walletCommand());
      const first = await runBilling(state.storage, chargeCommand());
      const second = await runBilling(state.storage, chargeCommand());

      expect(first).toMatchObject({
        ok: true,
        kind: 'billingCharge',
        wallet: { availableCredits: 99 }
      });
      expect(second).toMatchObject({
        ok: true,
        kind: 'billingCharge',
        wallet: { availableCredits: 99 }
      });
    });
  });

  test('refunds a failed provider session exactly once', async () => {
    const stub = env.USER.getByName(`billing-refund-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      await runBilling(state.storage, walletCommand());
      await runBilling(state.storage, chargeCommand());
      const refund = await runBilling(state.storage, {
        type: 'billing.session.refund',
        commandId: 'refund-1',
        userId,
        currentTime: 3_000,
        chargeId: 'charge-1',
        reason: 'provider_session_failed'
      });
      const repeated = await runBilling(state.storage, {
        type: 'billing.session.refund',
        commandId: 'refund-2',
        userId,
        currentTime: 3_001,
        chargeId: 'charge-1',
        reason: 'provider_session_failed'
      });

      expect(refund).toMatchObject({
        ok: true,
        kind: 'billingRefund',
        wallet: { availableCredits: 100 }
      });
      expect(repeated).toMatchObject({
        ok: true,
        kind: 'billingRefund',
        wallet: { availableCredits: 100 }
      });
    });
  });

  test('rejects a charge with an invalid session', async () => {
    const stub = env.USER.getByName(`billing-auth-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      const result = await runBilling(
        state.storage,
        chargeCommand({ sessionId: 'missing-session' })
      );

      expect(result).toMatchObject({
        ok: false,
        error: { code: 'session_invalid' }
      });
    });
  });

  test('credits a verified Apple purchase once and records it in history', async () => {
    const stub = env.USER.getByName(`billing-apple-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      await runBilling(state.storage, walletCommand());
      const command: BillingCommand = {
        type: 'billing.purchase.verify',
        commandId: 'apple-purchase',
        userId,
        sessionId,
        currentTime: 2_000,
        purchase: {
          store: 'apple',
          productId: 'credits_500',
          transactionId: 'apple-transaction-1'
        }
      };
      const overrides = {
        verifyStorePurchase: fromPromise(async () => ({
          appleTransaction: {
            transactionId: 'apple-transaction-1',
            bundleId: 'com.atmzaiinformationtechnologyltd.agentpleaseios',
            productId: 'credits_500',
            type: 'Consumable',
            appAccountToken: userId,
            purchaseDate: 1_500
          }
        })),
        registerPurchase: fromPromise(async () => {})
      };
      const first = await runBilling(state.storage, command, overrides);
      const second = await runBilling(state.storage, command, overrides);
      const history = await runBilling(state.storage, {
        type: 'billing.history.read',
        commandId: 'history-1',
        userId,
        sessionId,
        currentTime: 3_000
      });

      expect(first).toMatchObject({
        ok: true,
        kind: 'billingPurchase',
        purchase: {
          productId: 'credits_500',
          credits: 500,
          status: 'completed'
        },
        wallet: { availableCredits: 600 }
      });
      expect(second).toMatchObject({
        ok: true,
        kind: 'billingPurchase',
        wallet: { availableCredits: 600 }
      });
      expect(history).toMatchObject({
        ok: true,
        kind: 'billingHistory',
        purchases: [{ productId: 'credits_500', credits: 500 }],
        sessions: []
      });
    });
  });

  test('credits and consumes a verified Google Play purchase', async () => {
    const stub = env.USER.getByName(`billing-google-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      await runBilling(state.storage, walletCommand());
      const accountId = [
        ...new Uint8Array(
          await crypto.subtle.digest(
            'SHA-256',
            new TextEncoder().encode(userId)
          )
        )
      ]
        .map((byte) => byte.toString(16).padStart(2, '0'))
        .join('');
      let consumed = false;
      const command: BillingCommand = {
        type: 'billing.purchase.verify',
        commandId: 'google-purchase',
        userId,
        sessionId,
        currentTime: 2_000,
        purchase: {
          store: 'google',
          productId: 'credits_100',
          purchaseToken: 'google-token-1'
        }
      };
      const result = await runBilling(state.storage, command, {
        verifyStorePurchase: fromPromise(async () => ({
          googlePurchase: {
            purchaseState: 0,
            consumptionState: 0,
            productId: 'credits_100',
            purchaseTimeMillis: '1500',
            obfuscatedExternalAccountId: accountId
          },
          accountId
        })),
        consumeGooglePurchase: fromPromise(async () => {
          consumed = true;
        }),
        registerPurchase: fromPromise(async () => {})
      });

      expect(consumed).toBe(true);
      expect(result).toMatchObject({
        ok: true,
        kind: 'billingPurchase',
        purchase: { productId: 'credits_100', credits: 100 },
        wallet: { availableCredits: 200 }
      });
    });
  });

  test('rejects a Google Play purchase for another account', async () => {
    const stub = env.USER.getByName(`billing-google-bad-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      await runBilling(state.storage, walletCommand());
      const result = await runBilling(
        state.storage,
        {
          type: 'billing.purchase.verify',
          commandId: 'google-purchase-bad',
          userId,
          sessionId,
          currentTime: 2_000,
          purchase: {
            store: 'google',
            productId: 'credits_100',
            purchaseToken: 'google-token-2'
          }
        },
        {
          verifyStorePurchase: fromPromise(async () => ({
            googlePurchase: {
              purchaseState: 0,
              consumptionState: 0,
              productId: 'credits_100',
              obfuscatedExternalAccountId: 'other-account'
            }
          })),
          registerPurchase: fromPromise(async () => {})
        }
      );

      expect(result).toMatchObject({
        ok: false,
        error: { code: 'purchase_verification_failed' }
      });
    });
  });

  test('refunds a verified store purchase and allows the balance to go negative', async () => {
    const stub = env.USER.getByName(`billing-void-${crypto.randomUUID()}`);
    await runInDurableObject(stub, async (_instance: User, state) => {
      prepareStorage(state.storage);
      await runBilling(state.storage, walletCommand());
      const verifyCommand: BillingCommand = {
        type: 'billing.purchase.verify',
        commandId: 'apple-purchase',
        userId,
        sessionId,
        currentTime: 2_000,
        purchase: {
          store: 'apple',
          productId: 'credits_100',
          transactionId: 'apple-transaction-2'
        }
      };
      await runBilling(state.storage, verifyCommand, {
        verifyStorePurchase: fromPromise(async () => ({
          appleTransaction: {
            transactionId: 'apple-transaction-2',
            bundleId: 'com.atmzaiinformationtechnologyltd.agentpleaseios',
            productId: 'credits_100',
            type: 'Consumable',
            appAccountToken: userId,
            purchaseDate: 1_500
          }
        })),
        registerPurchase: fromPromise(async () => {})
      });
      await runBilling(
        state.storage,
        chargeCommand({ commandId: 'live-charge', operation: 'live' })
      );
      const refund = await runBilling(
        state.storage,
        {
          type: 'billing.purchase.refund',
          commandId: 'refund-purchase',
          userId,
          currentTime: 4_000,
          store: 'apple',
          externalId: 'apple-transaction-2'
        },
        {
          verifyStoreRefund: fromPromise(async () => ({
            appleTransaction: {
              transactionId: 'apple-transaction-2',
              appAccountToken: userId,
              revocationDate: 3_500
            }
          }))
        }
      );

      expect(refund).toMatchObject({
        ok: true,
        kind: 'billingRefund',
        wallet: { availableCredits: 99 }
      });
    });
  });
});