import { expect, test } from '@playwright/test';

test('signed-in home shows the server credit balance', async ({
  context,
  page
}) => {
  await context.addCookies([
    {
      name: 'agent-please-test-session',
      value: '1',
      url: 'http://127.0.0.1:4180'
    }
  ]);
  await page.route('**/user/*/transition', async (route) => {
    const request = route.request().postDataJSON() as {
      type: string;
      payload: unknown;
    };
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
          payload: { purchases: [], sessions: [] }
        })
      });
      return;
    }
    await route.continue();
  });

  await page.goto('/');

  await expect(
    page.getByRole('link', {
      name: '250 credits available. Open credits and billing'
    })
  ).toBeVisible();
});
