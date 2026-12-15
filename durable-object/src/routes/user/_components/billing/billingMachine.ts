import { assign, fromPromise, setup } from 'xstate';
import type { WorkerEnvironment } from '../../../../lib/types.js';

export const BILLING_REGISTRY_OBJECT_NAME = 'billing-registry';

export const BILLING_PRODUCTS = [
  { id: 'credits_100', credits: 100, amountCents: 100 },
  { id: 'credits_500', credits: 500, amountCents: 500 },
  { id: 'credits_1000', credits: 1000, amountCents: 1000 },
  { id: 'credits_10000', credits: 10000, amountCents: 10000 }
] as const;

export type BillingOperation = 'live' | 'thinking' | 'vision' | 'decision';
export type BillingStore = 'apple' | 'google';
export type BillingProduct = (typeof BILLING_PRODUCTS)[number];

export type BillingWallet = {
  availableCredits: number;
  starterCredits: number;
  starterGrantedAt: number;
  updatedAt: number;
};

export type BillingPurchase = {
  id: string;
  store: BillingStore;
  productId: string;
  credits: number;
  amountCents: number;
  currency: string;
  status: 'completed' | 'refunded';
  purchasedAt: number;
  refundedAt: number | null;
};

export type BillingSessionReceipt = {
  id: string;
  operation: BillingOperation;
  credits: number;
  status: 'charged' | 'refunded';
  createdAt: number;
  refundedAt: number | null;
};

export type BillingError = {
  code: string;
  message: string;
  retryable: boolean;
};

export type BillingResult =
  | { ok: true; kind: 'billingWallet'; wallet: BillingWallet }
  | {
      ok: true;
      kind: 'billingHistory';
      purchases: BillingPurchase[];
      sessions: BillingSessionReceipt[];
    }
  | {
      ok: true;
      kind: 'billingPurchase';
      purchase: BillingPurchase;
      wallet: BillingWallet;
    }
  | {
      ok: true;
      kind: 'billingCharge';
      charge: BillingSessionReceipt;
      wallet: BillingWallet;
    }
  | { ok: true; kind: 'billingRefund'; wallet: BillingWallet }
  | { ok: false; error: BillingError };

export type BillingPurchaseInput =
  | { store: 'apple'; productId: string; transactionId: string }
  | { store: 'google'; productId: string; purchaseToken: string };

export type BillingCommand =
  | {
      type: 'billing.wallet.read';
      commandId: string;
      userId: string;
      sessionId: string;
      currentTime: number;
    }
  | {
      type: 'billing.history.read';
      commandId: string;
      userId: string;
      sessionId: string;
      currentTime: number;
      limit?: number;
    }
  | {
      type: 'billing.purchase.verify';
      commandId: string;
      userId: string;
      sessionId: string;
      currentTime: number;
      purchase: BillingPurchaseInput;
    }
  | {
      type: 'billing.session.charge';
      commandId: string;
      userId: string;
      sessionId: string;
      currentTime: number;
      operation: BillingOperation;
    }
  | {
      type: 'billing.session.refund';
      commandId: string;
      userId: string;
      currentTime: number;
      chargeId: string;
      reason: string;
    }
  | {
      type: 'billing.purchase.refund';
      commandId: string;
      userId: string;
      currentTime: number;
      store: BillingStore;
      externalId: string;
    };

export function isBillingCommand(command: {
  type: string;
}): command is BillingCommand {
  return command.type.startsWith('billing.');
}

type WalletRow = {
  available_credits: number;
  starter_credits: number;
  starter_granted_at: number;
  updated_at: number;
};

type PurchaseRow = {
  id: string;
  store: BillingStore;
  external_id: string;
  product_id: string;
  credits: number;
  amount_cents: number;
  currency: string;
  status: 'completed' | 'refunded';
  purchased_at: number;
  refunded_at: number | null;
  created_at: number;
};

type SessionReceiptRow = {
  id: string;
  operation: BillingOperation;
  credits: number;
  status: 'charged' | 'refunded';
  created_at: number;
  refunded_at: number | null;
};

type AppleTransaction = {
  transactionId?: string;
  bundleId?: string;
  productId?: string;
  type?: string;
  appAccountToken?: string;
  purchaseDate?: number;
  revocationDate?: number;
};

type GooglePurchase = {
  purchaseState?: number;
  consumptionState?: number;
  productId?: string;
  purchaseTimeMillis?: string;
  obfuscatedExternalAccountId?: string;
};

type VerifiedPurchase = {
  store: BillingStore;
  externalId: string;
  productId: string;
  credits: number;
  amountCents: number;
  purchasedAt: number;
  needsConsumption: boolean;
};

type BillingContext = {
  storage: DurableObjectStorage;
  environment: WorkerEnvironment;
  command: BillingCommand;
  authError: BillingError | null;
  wallet: BillingWallet | null;
  existingReceipt: BillingSessionReceipt | null;
  chargeCredits: number | null;
  verifiedPurchase: VerifiedPurchase | null;
  storeAccountId: string | null;
  appleTransaction: AppleTransaction | null;
  googlePurchase: GooglePurchase | null;
  refundProductId: string | null;
  result: BillingResult | null;
};

type RateCard = Record<BillingOperation, number>;

type AppleTransactionInput = {
  environment: WorkerEnvironment;
  transactionId: string;
  currentTime: number;
};

type GooglePurchaseInput = {
  environment: WorkerEnvironment;
  productId: string;
  purchaseToken: string;
  currentTime: number;
  userId: string;
};

type ConsumeGooglePurchaseInput = {
  environment: WorkerEnvironment;
  productId: string;
  purchaseToken: string;
  currentTime: number;
};

type RegisterPurchaseInput = {
  environment: WorkerEnvironment;
  store: BillingStore;
  externalId: string;
  userId: string;
};

type StoreActorInput<T> = {
  storage: DurableObjectStorage;
  environment: WorkerEnvironment;
  command: T;
};

const defaultRateCard: RateCard = {
  live: 100,
  thinking: 20,
  vision: 20,
  decision: 5
};
const defaultStarterCredits = 100;
const maximumHistoryLimit = 100;
const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

let googleAccessTokenCache: {
  accessToken: string;
  expiresAt: number;
} | null = null;

function billingError(
  code: string,
  message: string,
  retryable = false
): BillingError {
  return { code, message, retryable };
}

function walletFromRow(row: WalletRow): BillingWallet {
  return {
    availableCredits: row.available_credits,
    starterCredits: row.starter_credits,
    starterGrantedAt: row.starter_granted_at,
    updatedAt: row.updated_at
  };
}

function purchaseFromRow(row: PurchaseRow): BillingPurchase {
  return {
    id: row.id,
    store: row.store,
    productId: row.product_id,
    credits: row.credits,
    amountCents: row.amount_cents,
    currency: row.currency,
    status: row.status,
    purchasedAt: row.purchased_at,
    refundedAt: row.refunded_at
  };
}

function receiptFromRow(row: SessionReceiptRow): BillingSessionReceipt {
  return {
    id: row.id,
    operation: row.operation,
    credits: row.credits,
    status: row.status,
    createdAt: row.created_at,
    refundedAt: row.refunded_at
  };
}

function starterCredits(environment: WorkerEnvironment): number {
  const raw = environment.BILLING_STARTER_CREDITS?.trim();
  if (!raw) return defaultStarterCredits;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 0 || value > 1_000_000) {
    throw new Error('BILLING_STARTER_CREDITS must be a non-negative integer.');
  }
  return value;
}

function rateCard(environment: WorkerEnvironment): RateCard {
  const raw = environment.BILLING_RATE_CARD_JSON?.trim();
  if (!raw) return defaultRateCard;
  const parsed = JSON.parse(raw) as Partial<Record<BillingOperation, unknown>>;
  const resolved = { ...defaultRateCard };
  for (const operation of [
    'live',
    'thinking',
    'vision',
    'decision'
  ] as const) {
    const value = parsed[operation];
    if (value === undefined) continue;
    if (!Number.isInteger(value) || (value as number) < 1) {
      throw new Error(
        `BILLING_RATE_CARD_JSON.${operation} must be a positive integer.`
      );
    }
    resolved[operation] = value as number;
  }
  return resolved;
}

function productForId(productId: string): BillingProduct | null {
  return BILLING_PRODUCTS.find((product) => product.id === productId) ?? null;
}

function base64UrlEncode(value: string | ArrayBuffer): string {
  const bytes =
    typeof value === 'string' ? textEncoder.encode(value) : new Uint8Array(value);
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary)
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/g, '');
}

function base64UrlDecode(value: string): Uint8Array {
  const base64 = value.replace(/-/g, '+').replace(/_/g, '/');
  const padded = base64.padEnd(Math.ceil(base64.length / 4) * 4, '=');
  const binary = atob(padded);
  return Uint8Array.from(binary, (character) => character.charCodeAt(0));
}

function decodeJwsPayload<T>(jws: string): T {
  const parts = jws.split('.');
  if (parts.length !== 3 || !parts[1]) {
    throw new Error('The store returned a malformed signed payload.');
  }
  return JSON.parse(textDecoder.decode(base64UrlDecode(parts[1]))) as T;
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const normalized = pem.replace(/-----[^-]+-----/g, '').replace(/\s/g, '');
  const binary = atob(normalized);
  return Uint8Array.from(binary, (character) => character.charCodeAt(0)).buffer;
}

async function appleServerToken(
  environment: WorkerEnvironment,
  currentTime: number
): Promise<string> {
  const issuerId = environment.BILLING_APPLE_ISSUER_ID?.trim();
  const keyId = environment.BILLING_APPLE_KEY_ID?.trim();
  const privateKey = environment.BILLING_APPLE_PRIVATE_KEY?.trim();
  const bundleId =
    environment.BILLING_APPLE_BUNDLE_ID?.trim() ||
    'com.atmzaiinformationtechnologyltd.agentpleaseios';
  if (!issuerId || !keyId || !privateKey) {
    throw new Error('Apple billing credentials are not configured.');
  }
  const header = base64UrlEncode(
    JSON.stringify({ alg: 'ES256', kid: keyId, typ: 'JWT' })
  );
  const payload = base64UrlEncode(
    JSON.stringify({
      iss: issuerId,
      iat: Math.floor(currentTime / 1000),
      exp: Math.floor(currentTime / 1000) + 3600,
      aud: 'appstoreconnect-v1',
      bid: bundleId
    })
  );
  const signingInput = `${header}.${payload}`;
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToArrayBuffer(privateKey),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign']
  );
  const signature = await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' },
    key,
    textEncoder.encode(signingInput)
  );
  return `${signingInput}.${base64UrlEncode(signature)}`;
}

async function googleAccessToken(
  environment: WorkerEnvironment,
  currentTime: number
): Promise<string> {
  if (
    googleAccessTokenCache &&
    googleAccessTokenCache.expiresAt > currentTime + 60_000
  ) {
    return googleAccessTokenCache.accessToken;
  }
  const raw = environment.BILLING_GOOGLE_SERVICE_ACCOUNT_JSON?.trim();
  if (!raw) {
    throw new Error('Google Play billing credentials are not configured.');
  }
  const serviceAccount = JSON.parse(raw) as {
    client_email?: string;
    private_key?: string;
  };
  if (!serviceAccount.client_email || !serviceAccount.private_key) {
    throw new Error('The Google Play service account JSON is invalid.');
  }
  const issuedAt = Math.floor(currentTime / 1000);
  const header = base64UrlEncode(
    JSON.stringify({ alg: 'RS256', typ: 'JWT' })
  );
  const payload = base64UrlEncode(
    JSON.stringify({
      iss: serviceAccount.client_email,
      scope: 'https://www.googleapis.com/auth/androidpublisher',
      aud: 'https://oauth2.googleapis.com/token',
      iat: issuedAt,
      exp: issuedAt + 3600
    })
  );
  const signingInput = `${header}.${payload}`;
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToArrayBuffer(serviceAccount.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign']
  );
  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    key,
    textEncoder.encode(signingInput)
  );
  const response = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: `${signingInput}.${base64UrlEncode(signature)}`
    })
  });
  const responseText = await response.text();
  if (!response.ok) {
    throw new Error(
      `Google OAuth token request failed with HTTP ${response.status}: ${responseText}`
    );
  }
  const body = JSON.parse(responseText) as {
    access_token?: string;
    expires_in?: number;
  };
  if (!body.access_token) {
    throw new Error('Google OAuth token response had no access token.');
  }
  googleAccessTokenCache = {
    accessToken: body.access_token,
    expiresAt: currentTime + (body.expires_in ?? 3600) * 1000
  };
  return body.access_token;
}

async function obfuscatedBillingAccountId(
  userId: string
): Promise<string> {
  const digest = await crypto.subtle.digest(
    'SHA-256',
    textEncoder.encode(userId)
  );
  return [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
}

function readAuthentication(
  storage: DurableObjectStorage,
  command: BillingCommand
): BillingError | null {
  if (
    command.type !== 'billing.wallet.read' &&
    command.type !== 'billing.history.read' &&
    command.type !== 'billing.purchase.verify' &&
    command.type !== 'billing.session.charge'
  ) {
    return null;
  }
  const session = storage.sql
    .exec<{ user_id: string; expires_at: number }>(
      'SELECT user_id, expires_at FROM sessions WHERE id = ?',
      command.sessionId
    )
    .toArray()[0];
  if (
    !session ||
    session.user_id !== command.userId ||
    session.expires_at <= command.currentTime
  ) {
    return billingError(
      'session_invalid',
      'The session is invalid or has expired.'
    );
  }
  const user = storage.sql
    .exec<{ id: string }>(
      'SELECT id FROM user_profile WHERE id = ?',
      command.userId
    )
    .toArray()[0];
  return user
    ? null
    : billingError('user_not_found', 'The user is not registered.');
}

function readWalletRow(storage: DurableObjectStorage): WalletRow | null {
  return (
    storage.sql
      .exec<WalletRow>(
        `SELECT available_credits, starter_credits, starter_granted_at,
                updated_at
         FROM billing_wallet WHERE singleton = 1`
      )
      .toArray()[0] ?? null
  );
}

function readReceipt(
  storage: DurableObjectStorage,
  chargeId: string
): BillingSessionReceipt | null {
  const row = storage.sql
    .exec<SessionReceiptRow>(
      `SELECT id, operation, credits, status, created_at, refunded_at
       FROM billing_sessions WHERE id = ?`,
      chargeId
    )
    .toArray()[0];
  return row ? receiptFromRow(row) : null;
}

function readPurchase(
  storage: DurableObjectStorage,
  store: BillingStore,
  externalId: string
): BillingPurchase | null {
  const row = storage.sql
    .exec<PurchaseRow>(
      `SELECT id, store, external_id, product_id, credits, amount_cents,
              currency, status, purchased_at, refunded_at, created_at
       FROM billing_purchases WHERE store = ? AND external_id = ?`,
      store,
      externalId
    )
    .toArray()[0];
  return row ? purchaseFromRow(row) : null;
}

function writeDailyUsage(
  storage: DurableObjectStorage,
  operation: BillingOperation,
  credits: number,
  currentTime: number
): void {
  const day = new Date(currentTime).toISOString().slice(0, 10);
  storage.sql.exec(
    `INSERT INTO billing_daily_usage (day, operation, sessions, credits)
     VALUES (?, ?, 1, ?)
     ON CONFLICT(day, operation) DO UPDATE SET
       sessions = sessions + 1,
       credits = credits + excluded.credits`,
    day,
    operation,
    credits
  );
}

export const billingMachine = setup({
  types: {
    context: {} as BillingContext,
    input: {} as {
      storage: DurableObjectStorage;
      environment: WorkerEnvironment;
      command: BillingCommand;
    },
    output: {} as BillingResult
  },
  actors: {
    initializeStorage: fromPromise<void, { storage: DurableObjectStorage }>(
      async ({ input }) => {
        input.storage.transactionSync(() => {
          const { sql } = input.storage;
          sql.exec(`
            CREATE TABLE IF NOT EXISTS billing_wallet (
              singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
              user_id TEXT NOT NULL UNIQUE REFERENCES user_profile(id) ON DELETE CASCADE,
              available_credits INTEGER NOT NULL,
              starter_credits INTEGER NOT NULL,
              starter_granted_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            ) STRICT
          `);
          sql.exec(`
            CREATE TABLE IF NOT EXISTS billing_purchases (
              id TEXT PRIMARY KEY,
              user_id TEXT NOT NULL REFERENCES user_profile(id) ON DELETE CASCADE,
              store TEXT NOT NULL CHECK (store IN ('apple', 'google')),
              external_id TEXT NOT NULL,
              product_id TEXT NOT NULL,
              credits INTEGER NOT NULL,
              amount_cents INTEGER NOT NULL,
              currency TEXT NOT NULL,
              status TEXT NOT NULL CHECK (status IN ('completed', 'refunded')),
              purchased_at INTEGER NOT NULL,
              refunded_at INTEGER,
              created_at INTEGER NOT NULL,
              UNIQUE (store, external_id)
            ) STRICT
          `);
          sql.exec(`
            CREATE TABLE IF NOT EXISTS billing_sessions (
              id TEXT PRIMARY KEY,
              user_id TEXT NOT NULL REFERENCES user_profile(id) ON DELETE CASCADE,
              operation TEXT NOT NULL CHECK (operation IN ('live', 'thinking', 'vision', 'decision')),
              credits INTEGER NOT NULL,
              status TEXT NOT NULL CHECK (status IN ('charged', 'refunded')),
              refund_reason TEXT,
              created_at INTEGER NOT NULL,
              refunded_at INTEGER
            ) STRICT
          `);
          sql.exec(`
            CREATE TABLE IF NOT EXISTS billing_daily_usage (
              day TEXT NOT NULL,
              operation TEXT NOT NULL CHECK (operation IN ('live', 'thinking', 'vision', 'decision')),
              sessions INTEGER NOT NULL,
              credits INTEGER NOT NULL,
              PRIMARY KEY (day, operation)
            ) STRICT
          `);
        });
      }
    ),
    readWalletState: fromPromise<
      { authError: BillingError | null; wallet: WalletRow | null },
      StoreActorInput<BillingCommand>
    >(async ({ input }) =>
      input.storage.transactionSync(() => ({
        authError: readAuthentication(input.storage, input.command),
        wallet: readWalletRow(input.storage)
      }))
    ),
    writeStarterWallet: fromPromise<
      BillingWallet,
      StoreActorInput<BillingCommand>
    >(async ({ input }) =>
      input.storage.transactionSync(() => {
        const credits = starterCredits(input.environment);
        const now = input.command.currentTime;
        input.storage.sql.exec(
          `INSERT INTO billing_wallet (
             singleton, user_id, available_credits, starter_credits,
             starter_granted_at, updated_at
           ) VALUES (1, ?, ?, ?, ?, ?)`,
          input.command.userId,
          credits,
          credits,
          now,
          now
        );
        return {
          availableCredits: credits,
          starterCredits: credits,
          starterGrantedAt: now,
          updatedAt: now
        };
      })
    ),
    readChargeState: fromPromise<
      {
        authError: BillingError | null;
        wallet: WalletRow | null;
        existingReceipt: BillingSessionReceipt | null;
      },
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.session.charge' }>
      >
    >(async ({ input }) =>
      input.storage.transactionSync(() => ({
        authError: readAuthentication(input.storage, input.command),
        wallet: readWalletRow(input.storage),
        existingReceipt: readReceipt(input.storage, input.command.commandId)
      }))
    ),
    writeCharge: fromPromise<
      { wallet: BillingWallet; charge: BillingSessionReceipt },
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.session.charge' }>
      > & { credits: number }
    >(async ({ input }) =>
      input.storage.transactionSync(() => {
        const { command } = input;
        input.storage.sql.exec(
          `UPDATE billing_wallet
           SET available_credits = available_credits - ?, updated_at = ?
           WHERE singleton = 1`,
          input.credits,
          command.currentTime
        );
        input.storage.sql.exec(
          `INSERT INTO billing_sessions (
             id, user_id, operation, credits, status, refund_reason,
             created_at, refunded_at
           ) VALUES (?, ?, ?, ?, 'charged', NULL, ?, NULL)`,
          command.commandId,
          command.userId,
          command.operation,
          input.credits,
          command.currentTime
        );
        writeDailyUsage(
          input.storage,
          command.operation,
          input.credits,
          command.currentTime
        );
        const wallet = readWalletRow(input.storage);
        if (!wallet) throw new Error('The billing wallet is missing.');
        return {
          wallet: walletFromRow(wallet),
          charge: {
            id: command.commandId,
            operation: command.operation,
            credits: input.credits,
            status: 'charged',
            createdAt: command.currentTime,
            refundedAt: null
          }
        };
      })
    ),
    readAuthentication: fromPromise<
      BillingError | null,
      StoreActorInput<BillingCommand>
    >(async ({ input }) =>
      input.storage.transactionSync(() =>
        readAuthentication(input.storage, input.command)
      )
    ),
    verifyStorePurchase: fromPromise<
      {
        appleTransaction?: AppleTransaction;
        googlePurchase?: GooglePurchase;
        accountId?: string;
      },
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.purchase.verify' }>
      >
    >(async ({ input }) => {
      const { command } = input;
      if (command.purchase.store === 'apple') {
        const token = await appleServerToken(
          input.environment,
          command.currentTime
        );
        const host =
          input.environment.BILLING_APPLE_ENVIRONMENT === 'sandbox'
            ? 'https://api.storekit-sandbox.itunes.apple.com'
            : 'https://api.storekit.itunes.apple.com';
        const response = await fetch(
          `${host}/inApps/v1/transactions/${encodeURIComponent(command.purchase.transactionId)}`,
          { headers: { Authorization: `Bearer ${token}` } }
        );
        const responseText = await response.text();
        if (!response.ok) {
          throw new Error(
            `Apple transaction lookup failed with HTTP ${response.status}: ${responseText}`
          );
        }
        const body = JSON.parse(responseText) as {
          signedTransactionInfo?: string;
        };
        if (!body.signedTransactionInfo) {
          throw new Error(
            'Apple transaction lookup returned no signed transaction.'
          );
        }
        // * The lookup is authenticated by our App Store Server API JWT and HTTPS.
        return {
          appleTransaction: decodeJwsPayload<AppleTransaction>(
            body.signedTransactionInfo
          )
        };
      }
      const accessToken = await googleAccessToken(
        input.environment,
        command.currentTime
      );
      const packageName =
        input.environment.BILLING_GOOGLE_PACKAGE_NAME?.trim() ||
        'com.atmzaiinformationtechnologyltd.agentplease';
      const path = [
        'https://androidpublisher.googleapis.com/androidpublisher/v3/applications',
        encodeURIComponent(packageName),
        'purchases/products',
        encodeURIComponent(command.purchase.productId),
        'tokens',
        encodeURIComponent(command.purchase.purchaseToken)
      ].join('/');
      const response = await fetch(path, {
        headers: { Authorization: `Bearer ${accessToken}` }
      });
      const responseText = await response.text();
      if (!response.ok) {
        throw new Error(
          `Google Play purchase lookup failed with HTTP ${response.status}: ${responseText}`
        );
      }
      return {
        googlePurchase: JSON.parse(responseText) as GooglePurchase,
        accountId: await obfuscatedBillingAccountId(command.userId)
      };
    }),
    consumeGooglePurchase: fromPromise<void, ConsumeGooglePurchaseInput>(
      async ({ input }) => {
        const accessToken = await googleAccessToken(
          input.environment,
          input.currentTime
        );
        const packageName =
          input.environment.BILLING_GOOGLE_PACKAGE_NAME?.trim() ||
          'com.atmzaiinformationtechnologyltd.agentplease';
        const path = [
          'https://androidpublisher.googleapis.com/androidpublisher/v3/applications',
          encodeURIComponent(packageName),
          'purchases/products',
          encodeURIComponent(input.productId),
          'tokens',
          `${encodeURIComponent(input.purchaseToken)}:consume`
        ].join('/');
        const response = await fetch(path, {
          method: 'POST',
          headers: { Authorization: `Bearer ${accessToken}` }
        });
        if (!response.ok) {
          const responseText = await response.text();
          throw new Error(
            `Google Play purchase consumption failed with HTTP ${response.status}: ${responseText}`
          );
        }
      }
    ),
    registerPurchase: fromPromise<void, RegisterPurchaseInput>(
      async ({ input }) => {
        await input.environment.USER.getByName(
          BILLING_REGISTRY_OBJECT_NAME
        ).registerBillingPurchase(
          input.store,
          input.externalId,
          input.userId
        );
      }
    ),
    recordPurchase: fromPromise<
      { purchase: BillingPurchase; wallet: BillingWallet },
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.purchase.verify' }>
      > & { verified: VerifiedPurchase }
    >(async ({ input }) =>
      input.storage.transactionSync(() => {
        const { command, verified } = input;
        const existing = readPurchase(
          input.storage,
          verified.store,
          verified.externalId
        );
        if (existing) {
          const wallet = readWalletRow(input.storage);
          if (!wallet) throw new Error('The billing wallet is missing.');
          return { purchase: existing, wallet: walletFromRow(wallet) };
        }
        const purchase: BillingPurchase = {
          id: crypto.randomUUID(),
          store: verified.store,
          productId: verified.productId,
          credits: verified.credits,
          amountCents: verified.amountCents,
          currency: 'USD',
          status: 'completed',
          purchasedAt: verified.purchasedAt,
          refundedAt: null
        };
        input.storage.sql.exec(
          `INSERT INTO billing_purchases (
             id, user_id, store, external_id, product_id, credits,
             amount_cents, currency, status, purchased_at, refunded_at,
             created_at
           ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'completed', ?, NULL, ?)`,
          purchase.id,
          command.userId,
          purchase.store,
          verified.externalId,
          purchase.productId,
          purchase.credits,
          purchase.amountCents,
          purchase.currency,
          purchase.purchasedAt,
          command.currentTime
        );
        input.storage.sql.exec(
          `UPDATE billing_wallet
           SET available_credits = available_credits + ?, updated_at = ?
           WHERE singleton = 1`,
          purchase.credits,
          command.currentTime
        );
        const wallet = readWalletRow(input.storage);
        if (!wallet) throw new Error('The billing wallet is missing.');
        return { purchase, wallet: walletFromRow(wallet) };
      })
    ),
    readRefundPurchase: fromPromise<
      string | null,
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.purchase.refund' }>
      >
    >(async ({ input }) => {
      const row = input.storage.sql
        .exec<{ product_id: string }>(
          `SELECT product_id FROM billing_purchases
           WHERE store = ? AND external_id = ?`,
          input.command.store,
          input.command.externalId
        )
        .toArray()[0];
      return row?.product_id ?? null;
    }),
    verifyStoreRefund: fromPromise<
      {
        appleTransaction?: AppleTransaction;
        googlePurchase?: GooglePurchase;
        accountId?: string;
      },
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.purchase.refund' }>
      > & { productId: string }
    >(async ({ input }) => {
      const { command } = input;
      if (command.store === 'apple') {
        const token = await appleServerToken(
          input.environment,
          command.currentTime
        );
        const host =
          input.environment.BILLING_APPLE_ENVIRONMENT === 'sandbox'
            ? 'https://api.storekit-sandbox.itunes.apple.com'
            : 'https://api.storekit.itunes.apple.com';
        const response = await fetch(
          `${host}/inApps/v1/transactions/${encodeURIComponent(command.externalId)}`,
          { headers: { Authorization: `Bearer ${token}` } }
        );
        const responseText = await response.text();
        if (!response.ok) {
          throw new Error(
            `Apple transaction lookup failed with HTTP ${response.status}: ${responseText}`
          );
        }
        const body = JSON.parse(responseText) as {
          signedTransactionInfo?: string;
        };
        if (!body.signedTransactionInfo) {
          throw new Error(
            'Apple transaction lookup returned no signed transaction.'
          );
        }
        // * The lookup is authenticated by our App Store Server API JWT and HTTPS.
        return {
          appleTransaction: decodeJwsPayload<AppleTransaction>(
            body.signedTransactionInfo
          )
        };
      }
      const accessToken = await googleAccessToken(
        input.environment,
        command.currentTime
      );
      const packageName =
        input.environment.BILLING_GOOGLE_PACKAGE_NAME?.trim() ||
        'com.atmzaiinformationtechnologyltd.agentplease';
      const path = [
        'https://androidpublisher.googleapis.com/androidpublisher/v3/applications',
        encodeURIComponent(packageName),
        'purchases/products',
        encodeURIComponent(input.productId),
        'tokens',
        encodeURIComponent(command.externalId)
      ].join('/');
      const response = await fetch(path, {
        headers: { Authorization: `Bearer ${accessToken}` }
      });
      const responseText = await response.text();
      if (!response.ok) {
        throw new Error(
          `Google Play purchase lookup failed with HTTP ${response.status}: ${responseText}`
        );
      }
      return {
        googlePurchase: JSON.parse(responseText) as GooglePurchase,
        accountId: await obfuscatedBillingAccountId(command.userId)
      };
    }),
    refundPurchase: fromPromise<
      BillingWallet,
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.purchase.refund' }>
      >
    >(async ({ input }) =>
      input.storage.transactionSync(() => {
        const purchase = readPurchase(
          input.storage,
          input.command.store,
          input.command.externalId
        );
        if (!purchase) throw new Error('The purchase was not found.');
        if (purchase.status === 'refunded') {
          const wallet = readWalletRow(input.storage);
          if (!wallet) throw new Error('The billing wallet is missing.');
          return walletFromRow(wallet);
        }
        input.storage.sql.exec(
          `UPDATE billing_purchases
           SET status = 'refunded', refunded_at = ?
           WHERE id = ?`,
          input.command.currentTime,
          purchase.id
        );
        input.storage.sql.exec(
          `UPDATE billing_wallet
           SET available_credits = available_credits - ?, updated_at = ?
           WHERE singleton = 1`,
          purchase.credits,
          input.command.currentTime
        );
        const wallet = readWalletRow(input.storage);
        if (!wallet) throw new Error('The billing wallet is missing.');
        return walletFromRow(wallet);
      })
    ),
    refundSession: fromPromise<
      BillingWallet,
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.session.refund' }>
      >
    >(async ({ input }) =>
      input.storage.transactionSync(() => {
        const receipt = readReceipt(input.storage, input.command.chargeId);
        if (!receipt) throw new Error('The billing session charge was not found.');
        if (receipt.status === 'charged') {
          input.storage.sql.exec(
            `UPDATE billing_sessions
             SET status = 'refunded', refunded_at = ?, refund_reason = ?
             WHERE id = ?`,
            input.command.currentTime,
            input.command.reason,
            input.command.chargeId
          );
          input.storage.sql.exec(
            `UPDATE billing_wallet
             SET available_credits = available_credits + ?, updated_at = ?
             WHERE singleton = 1`,
            receipt.credits,
            input.command.currentTime
          );
        }
        const wallet = readWalletRow(input.storage);
        if (!wallet) throw new Error('The billing wallet is missing.');
        return walletFromRow(wallet);
      })
    ),
    readHistory: fromPromise<
      {
        authError: BillingError | null;
        purchases: BillingPurchase[];
        sessions: BillingSessionReceipt[];
      },
      StoreActorInput<
        Extract<BillingCommand, { type: 'billing.history.read' }>
      >
    >(async ({ input }) =>
      input.storage.transactionSync(() => {
        const authError = readAuthentication(input.storage, input.command);
        if (authError) return { authError, purchases: [], sessions: [] };
        const limit = Math.max(
          1,
          Math.min(maximumHistoryLimit, input.command.limit ?? maximumHistoryLimit)
        );
        const purchases = input.storage.sql
          .exec<PurchaseRow>(
            `SELECT id, store, external_id, product_id, credits, amount_cents,
                    currency, status, purchased_at, refunded_at, created_at
             FROM billing_purchases
             ORDER BY purchased_at DESC, created_at DESC
             LIMIT ?`,
            limit
          )
          .toArray()
          .map(purchaseFromRow);
        const sessions = input.storage.sql
          .exec<SessionReceiptRow>(
            `SELECT id, operation, credits, status, created_at, refunded_at
             FROM billing_sessions
             ORDER BY created_at DESC
             LIMIT ?`,
            limit
          )
          .toArray()
          .map(receiptFromRow);
        return { authError: null, purchases, sessions };
      })
    )
  }
}).createMachine({
  id: 'billing',
  context: ({ input }) => ({
    storage: input.storage,
    environment: input.environment,
    command: input.command,
    authError: null,
    wallet: null,
    existingReceipt: null,
    chargeCredits: null,
    verifiedPurchase: null,
    storeAccountId: null,
    appleTransaction: null,
    googlePurchase: null,
    refundProductId: null,
    result: null
  }),
  output: ({ context }) =>
    context.result ?? {
      ok: false,
      error: billingError(
        'billing_failed',
        'The billing command did not produce a result.',
        true
      )
    },
  initial: 'initializing',
  states: {
    initializing: {
      invoke: {
        src: 'initializeStorage',
        input: ({ context }) => ({ storage: context.storage }),
        onDone: { target: 'dispatching' },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_storage_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'Billing storage could not be initialized.',
                true
              )
            })
          })
        }
      }
    },
    dispatching: {
      always: [
        {
          guard: ({ context }) =>
            context.command.type === 'billing.wallet.read',
          target: 'loadingWallet'
        },
        {
          guard: ({ context }) =>
            context.command.type === 'billing.history.read',
          target: 'loadingHistory'
        },
        {
          guard: ({ context }) =>
            context.command.type === 'billing.purchase.verify',
          target: 'authenticatingPurchase'
        },
        {
          guard: ({ context }) =>
            context.command.type === 'billing.session.charge',
          target: 'loadingCharge'
        },
        {
          guard: ({ context }) =>
            context.command.type === 'billing.session.refund',
          target: 'refundingSession'
        },
        {
          guard: ({ context }) =>
            context.command.type === 'billing.purchase.refund',
          target: 'loadingRefundPurchase'
        }
      ]
    },
    loadingWallet: {
      invoke: {
        src: 'readWalletState',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command
        }),
        onDone: {
          target: 'evaluatingWallet',
          actions: assign({
            authError: ({ event }) => event.output.authError,
            wallet: ({ event }) =>
              event.output.wallet
                ? walletFromRow(event.output.wallet)
                : null
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_wallet_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The billing wallet could not be read.',
                true
              )
            })
          })
        }
      }
    },
    evaluatingWallet: {
      always: [
        {
          guard: ({ context }) => context.authError !== null,
          target: 'done',
          actions: assign({
            result: ({ context }): BillingResult => ({
              ok: false,
              error: context.authError as BillingError
            })
          })
        },
        {
          guard: ({ context }) => context.wallet !== null,
          target: 'done',
          actions: assign({
            result: ({ context }): BillingResult => ({
              ok: true,
              kind: 'billingWallet',
              wallet: context.wallet as BillingWallet
            })
          })
        },
        { target: 'grantingStarterWallet' }
      ]
    },
    grantingStarterWallet: {
      invoke: {
        src: 'writeStarterWallet',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command
        }),
        onDone: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: true,
              kind: 'billingWallet',
              wallet: event.output
            })
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_wallet_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The starter credit could not be granted.',
                true
              )
            })
          })
        }
      }
    },
    loadingCharge: {
      invoke: {
        src: 'readChargeState',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.session.charge' }
          >
        }),
        onDone: {
          target: 'evaluatingCharge',
          actions: assign({
            authError: ({ event }) => event.output.authError,
            wallet: ({ event }) =>
              event.output.wallet
                ? walletFromRow(event.output.wallet)
                : null,
            existingReceipt: ({ event }) => event.output.existingReceipt
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_charge_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The billing session could not be authorized.',
                true
              )
            })
          })
        }
      }
    },
    evaluatingCharge: {
      always: [
        {
          guard: ({ context }) => context.authError !== null,
          target: 'done',
          actions: assign({
            result: ({ context }): BillingResult => ({
              ok: false,
              error: context.authError as BillingError
            })
          })
        },
        {
          guard: ({ context }) => context.wallet === null,
          target: 'grantingChargeStarter'
        },
        {
          guard: ({ context }) => context.existingReceipt !== null,
          target: 'done',
          actions: assign({
            result: ({ context }): BillingResult => {
              const receipt = context.existingReceipt as BillingSessionReceipt;
              if (receipt.status === 'refunded') {
                return {
                  ok: false,
                  error: billingError(
                    'charge_already_refunded',
                    'This billing session has already been refunded.'
                  )
                };
              }
              return {
                ok: true,
                kind: 'billingCharge',
                charge: receipt,
                wallet: context.wallet as BillingWallet
              };
            }
          })
        },
        {
          guard: ({ context }) => {
            if (context.command.type !== 'billing.session.charge') return false;
            const required = rateCard(context.environment)[
              context.command.operation
            ];
            return (
              (context.wallet as BillingWallet).availableCredits < required
            );
          },
          target: 'done',
          actions: assign({
            result: ({ context }): BillingResult => {
              const command = context.command as Extract<
                BillingCommand,
                { type: 'billing.session.charge' }
              >;
              const required = rateCard(context.environment)[command.operation];
              return {
                ok: false,
                error: billingError(
                  'insufficient_credits',
                  `This ${command.operation} session requires ${required} credits. Your balance is ${Math.max(0, (context.wallet as BillingWallet).availableCredits)} credits.`
                )
              };
            }
          })
        },
        {
          target: 'charging',
          actions: assign({
            chargeCredits: ({ context }) =>
              context.command.type === 'billing.session.charge'
                ? rateCard(context.environment)[context.command.operation]
                : null
          })
        }
      ]
    },
    grantingChargeStarter: {
      invoke: {
        src: 'writeStarterWallet',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command
        }),
        onDone: {
          target: 'evaluatingCharge',
          actions: assign({ wallet: ({ event }) => event.output })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_charge_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The starter credit could not be granted.',
                true
              )
            })
          })
        }
      }
    },
    charging: {
      invoke: {
        src: 'writeCharge',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.session.charge' }
          >,
          credits: context.chargeCredits as number
        }),
        onDone: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: true,
              kind: 'billingCharge',
              charge: event.output.charge,
              wallet: event.output.wallet
            })
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_charge_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The session could not be charged.',
                true
              )
            })
          })
        }
      }
    },
    authenticatingPurchase: {
      invoke: {
        src: 'readAuthentication',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command
        }),
        onDone: {
          target: 'evaluatingPurchaseAuthentication',
          actions: assign({ authError: ({ event }) => event.output })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'purchase_verification_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The purchase could not be authenticated.',
                true
              )
            })
          })
        }
      }
    },
    evaluatingPurchaseAuthentication: {
      always: [
        {
          guard: ({ context }) => context.authError !== null,
          target: 'done',
          actions: assign({
            result: ({ context }): BillingResult => ({
              ok: false,
              error: context.authError as BillingError
            })
          })
        },
        { target: 'verifyingStorePurchase' }
      ]
    },
    verifyingStorePurchase: {
      invoke: {
        src: 'verifyStorePurchase',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.purchase.verify' }
          >
        }),
        onDone: {
          target: 'validatingStorePurchase',
          actions: assign({
            appleTransaction: ({ event }) => event.output.appleTransaction ?? null,
            googlePurchase: ({ event }) => event.output.googlePurchase ?? null,
            storeAccountId: ({ event }) => event.output.accountId ?? null
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'store_verification_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The store purchase could not be verified.',
                true
              )
            })
          })
        }
      }
    },
    validatingStorePurchase: {
      always: [
        {
          guard: ({ context }) =>
            context.command.type === 'billing.purchase.verify' &&
            context.command.purchase.store === 'apple',
          target: 'validatingApplePurchase'
        },
        { target: 'validatingGooglePurchase' }
      ]
    },
    validatingApplePurchase: {
      always: [
        {
          guard: ({ context }) => {
            const command = context.command;
            const transaction = context.appleTransaction;
            if (
              command.type !== 'billing.purchase.verify' ||
              command.purchase.store !== 'apple' ||
              !transaction
            ) {
              return false;
            }
            const product = productForId(command.purchase.productId);
            return (
              product !== null &&
              transaction.transactionId === command.purchase.transactionId &&
              transaction.bundleId ===
                (context.environment.BILLING_APPLE_BUNDLE_ID?.trim() ||
                  'com.atmzaiinformationtechnologyltd.agentpleaseios') &&
              transaction.productId === product.id &&
              transaction.type === 'Consumable' &&
              typeof transaction.revocationDate !== 'number' &&
              transaction.appAccountToken?.toLowerCase() ===
                command.userId.toLowerCase()
            );
          },
          target: 'registeringPurchase',
          actions: assign({
            verifiedPurchase: ({ context }) => {
              const command = context.command as Extract<
                BillingCommand,
                { type: 'billing.purchase.verify' }
              >;
              const product = productForId(
                command.purchase.productId
              ) as BillingProduct;
              const transaction = context.appleTransaction as AppleTransaction;
              return {
                store: 'apple',
                externalId: transaction.transactionId as string,
                productId: product.id,
                credits: product.credits,
                amountCents: product.amountCents,
                purchasedAt:
                  typeof transaction.purchaseDate === 'number'
                    ? transaction.purchaseDate
                    : command.currentTime,
                needsConsumption: false
              };
            }
          })
        },
        {
          target: 'done',
          actions: assign({
            result: (): BillingResult => ({
              ok: false,
              error: billingError(
                'purchase_verification_failed',
                'The App Store transaction does not belong to this account.'
              )
            })
          })
        }
      ]
    },
    validatingGooglePurchase: {
      always: [
        {
          guard: ({ context }) => {
            const command = context.command;
            const purchase = context.googlePurchase;
            if (
              command.type !== 'billing.purchase.verify' ||
              command.purchase.store !== 'google' ||
              !purchase
            ) {
              return false;
            }
            const product = productForId(command.purchase.productId);
            return (
              product !== null &&
              purchase.purchaseState === 0 &&
              (purchase.productId === undefined ||
                purchase.productId === product.id) &&
              purchase.obfuscatedExternalAccountId === context.storeAccountId
            );
          },
          target: 'consumingGooglePurchase',
          actions: assign({
            verifiedPurchase: ({ context }) => {
              const command = context.command as Extract<
                BillingCommand,
                { type: 'billing.purchase.verify' }
              >;
              const product = productForId(
                command.purchase.productId
              ) as BillingProduct;
              const purchase = context.googlePurchase as GooglePurchase;
              return {
                store: 'google',
                externalId:
                  command.purchase.store === 'google'
                    ? command.purchase.purchaseToken
                    : '',
                productId: product.id,
                credits: product.credits,
                amountCents: product.amountCents,
                purchasedAt:
                  Number(purchase.purchaseTimeMillis ?? 0) ||
                  command.currentTime,
                needsConsumption: purchase.consumptionState !== 1
              };
            }
          })
        },
        {
          target: 'done',
          actions: assign({
            result: (): BillingResult => ({
              ok: false,
              error: billingError(
                'purchase_verification_failed',
                'The Google Play purchase does not belong to this account.'
              )
            })
          })
        }
      ]
    },
    consumingGooglePurchase: {
      always: [
        {
          guard: ({ context }) =>
            context.verifiedPurchase?.needsConsumption !== true,
          target: 'registeringPurchase'
        },
        { target: 'consumingGooglePurchaseWithStore' }
      ]
    },
    consumingGooglePurchaseWithStore: {
      invoke: {
        src: 'consumeGooglePurchase',
        input: ({ context }) => {
          const command = context.command as Extract<
            BillingCommand,
            { type: 'billing.purchase.verify' }
          >;
          const purchase = context.verifiedPurchase as VerifiedPurchase;
          return {
            environment: context.environment,
            productId: purchase.productId,
            purchaseToken:
              command.purchase.store === 'google'
                ? command.purchase.purchaseToken
                : '',
            currentTime: command.currentTime
          };
        },
        onDone: { target: 'registeringPurchase' },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'store_verification_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The Google Play purchase could not be consumed.',
                true
              )
            })
          })
        }
      }
    },
    registeringPurchase: {
      invoke: {
        src: 'registerPurchase',
        input: ({ context }) => ({
          environment: context.environment,
          store: (context.verifiedPurchase as VerifiedPurchase).store,
          externalId: (context.verifiedPurchase as VerifiedPurchase).externalId,
          userId: context.command.userId
        }),
        onDone: { target: 'recordingPurchase' },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'purchase_registration_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The purchase could not be registered.',
                true
              )
            })
          })
        }
      }
    },
    recordingPurchase: {
      invoke: {
        src: 'recordPurchase',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.purchase.verify' }
          >,
          verified: context.verifiedPurchase as VerifiedPurchase
        }),
        onDone: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: true,
              kind: 'billingPurchase',
              purchase: event.output.purchase,
              wallet: event.output.wallet
            })
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'purchase_persistence_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The purchase could not be credited.',
                true
              )
            })
          })
        }
      }
    },
    loadingRefundPurchase: {
      invoke: {
        src: 'readRefundPurchase',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.purchase.refund' }
          >
        }),
        onDone: {
          target: 'evaluatingRefundPurchase',
          actions: assign({ refundProductId: ({ event }) => event.output })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'refund_verification_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The purchase could not be read.',
                true
              )
            })
          })
        }
      }
    },
    evaluatingRefundPurchase: {
      always: [
        {
          guard: ({ context }) => context.refundProductId === null,
          target: 'done',
          actions: assign({
            result: (): BillingResult => ({
              ok: false,
              error: billingError(
                'purchase_not_found',
                'The purchase was not found.'
              )
            })
          })
        },
        { target: 'verifyingStoreRefund' }
      ]
    },
    verifyingStoreRefund: {
      invoke: {
        src: 'verifyStoreRefund',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.purchase.refund' }
          >,
          productId: context.refundProductId as string
        }),
        onDone: {
          target: 'validatingStoreRefund',
          actions: assign({
            appleTransaction: ({ event }) => event.output.appleTransaction ?? null,
            googlePurchase: ({ event }) => event.output.googlePurchase ?? null,
            storeAccountId: ({ event }) => event.output.accountId ?? null
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'refund_verification_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The store refund could not be verified.',
                true
              )
            })
          })
        }
      }
    },
    validatingStoreRefund: {
      always: [
        {
          guard: ({ context }) =>
            context.command.type === 'billing.purchase.refund' &&
            context.command.store === 'apple',
          target: 'validatingAppleRefund'
        },
        { target: 'validatingGoogleRefund' }
      ]
    },
    validatingAppleRefund: {
      always: [
        {
          guard: ({ context }) => {
            const command = context.command;
            const transaction = context.appleTransaction;
            return (
              command.type === 'billing.purchase.refund' &&
              transaction !== null &&
              transaction.transactionId === command.externalId &&
              typeof transaction.revocationDate === 'number' &&
              transaction.appAccountToken?.toLowerCase() ===
                command.userId.toLowerCase()
            );
          },
          target: 'refundingPurchase'
        },
        {
          target: 'done',
          actions: assign({
            result: (): BillingResult => ({
              ok: false,
              error: billingError(
                'refund_not_found',
                'The App Store transaction is not revoked for this account.'
              )
            })
          })
        }
      ]
    },
    validatingGoogleRefund: {
      always: [
        {
          guard: ({ context }) => {
            const command = context.command;
            const purchase = context.googlePurchase;
            return (
              command.type === 'billing.purchase.refund' &&
              purchase !== null &&
              purchase.purchaseState === 1 &&
              purchase.obfuscatedExternalAccountId === context.storeAccountId
            );
          },
          target: 'refundingPurchase'
        },
        {
          target: 'done',
          actions: assign({
            result: (): BillingResult => ({
              ok: false,
              error: billingError(
                'refund_not_found',
                'The Google Play purchase is not voided for this account.'
              )
            })
          })
        }
      ]
    },
    refundingPurchase: {
      invoke: {
        src: 'refundPurchase',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.purchase.refund' }
          >
        }),
        onDone: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: true,
              kind: 'billingRefund',
              wallet: event.output
            })
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'refund_verification_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The store refund could not be applied.',
                true
              )
            })
          })
        }
      }
    },
    refundingSession: {
      invoke: {
        src: 'refundSession',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.session.refund' }
          >
        }),
        onDone: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: true,
              kind: 'billingRefund',
              wallet: event.output
            })
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_refund_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The session charge could not be refunded.',
                true
              )
            })
          })
        }
      }
    },
    loadingHistory: {
      invoke: {
        src: 'readHistory',
        input: ({ context }) => ({
          storage: context.storage,
          environment: context.environment,
          command: context.command as Extract<
            BillingCommand,
            { type: 'billing.history.read' }
          >
        }),
        onDone: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => {
              if (event.output.authError) {
                return { ok: false, error: event.output.authError };
              }
              return {
                ok: true,
                kind: 'billingHistory',
                purchases: event.output.purchases,
                sessions: event.output.sessions
              };
            }
          })
        },
        onError: {
          target: 'done',
          actions: assign({
            result: ({ event }): BillingResult => ({
              ok: false,
              error: billingError(
                'billing_history_failed',
                event.error instanceof Error
                  ? event.error.message
                  : 'The billing history could not be read.',
                true
              )
            })
          })
        }
      }
    },
    done: {
      type: 'final'
    }
  }
});