import { expect, test } from '@playwright/test';

async function signIn(page: import('@playwright/test').Page) {
  await page.context().addCookies([
    {
      name: 'agent-please-test-session',
      value: '1',
      domain: '127.0.0.1',
      path: '/'
    }
  ]);
}

test('billing shows the server wallet and read-only history', async ({
  page
}) => {
  await signIn(page);
  const requests: { type: string; payload: unknown }[] = [];
  await page.route('**/user/*/transition', async (route) => {
    const request = route.request().postDataJSON() as {
      type: string;
      payload: unknown;
    };
    requests.push(request);
    if (request.type === 'billing.wallet.read') {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
          type: 'billing.wallet',
          payload: {
            wallet: {
              availableCredits: 250,
              starterCredits: 100,
              starterGrantedAt: 1_000,
              updatedAt: 2_000
            }
          }
        })
      });
      return;
    }
    if (request.type === 'billing.history.read') {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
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
        })
      });
      return;
    }
    await route.continue();
  });

  await page.goto('/settings');
  await page.getByRole('link', { name: 'View balance and usage' }).click();

  await expect(
    page.getByRole('heading', { name: 'Credits and billing' })
  ).toBeVisible();
  await expect(page.getByText('250 credits', { exact: true })).toBeVisible();
  await expect(page.getByText('credits_500')).toBeVisible();
  await expect(page.getByText('Conversation', { exact: true })).toBeVisible();
  expect(requests).toEqual([
    { type: 'billing.wallet.read', payload: {} },
    { type: 'billing.history.read', payload: { limit: 50 } }
  ]);
});