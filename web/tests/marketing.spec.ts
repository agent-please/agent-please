import { expect, test } from '@playwright/test';
import {
  agentPStory,
  appDownloads,
  capabilities,
  investorPage,
  legalPages,
  marketingSite
} from '../src/lib/marketingContent.ts';

test('the signed-out home page is the indexable product pitch', async ({
  page
}) => {
  await page.goto('/');

  await expect(page).toHaveTitle(marketingSite.title);
  await expect(page.locator('meta[name="description"]')).toHaveCount(1);
  await expect(page.locator('meta[name="description"]')).toHaveAttribute(
    'content',
    marketingSite.description
  );
  await expect(page.locator('link[rel="canonical"]')).toHaveAttribute(
    'href',
    `${marketingSite.url}/`
  );
  await expect(
    page.getByRole('heading', {
      level: 1,
      name: 'Ask kindly. Get things done.'
    })
  ).toBeVisible();
  await expect(page.getByRole('alert')).toHaveCount(0);
  await expect(
    page.getByText('No product or marketing analytics', { exact: true })
  ).toBeVisible();
  await expect(
    page.getByText('no behavioral profile built from your conversations', {
      exact: false
    })
  ).toBeVisible();

  const structuredData = await page
    .locator('script[type="application/ld+json"]')
    .textContent();
  expect(JSON.parse(structuredData ?? '')).toMatchObject({
    '@context': 'https://schema.org'
  });
});

test('the public homepage includes the PeerPush verification link without JavaScript', async ({
  browser
}) => {
  const page = await browser.newPage({ javaScriptEnabled: false });
  try {
    await page.goto('/');
    const badgeLink = page.getByRole('link', { name: 'Agent Please on PeerPush' });
    await expect(badgeLink).toHaveAttribute('href', 'https://peerpush.com/p/agent-please');
    await expect(badgeLink.getByRole('img')).toHaveAttribute(
      'src',
      'https://peerpush.com/p/agent-please/badge.png'
    );

    await page.goto('/privacy');
    await expect(badgeLink).toHaveCount(0);
  } finally {
    await page.close();
  }
});

test('the landing page tells the Agent P name story', async ({ page }) => {
  await page.goto('/');

  await expect(
    page.getByRole('heading', { name: agentPStory.title })
  ).toBeVisible();
  await expect(
    page.getByText('AP on the business card.', { exact: false })
  ).toBeVisible();
  await expect(
    page.getByRole('img', { name: 'Agent P adjusting a very small bow tie' })
  ).toBeVisible();
});

test('the landing page links directly to the live mobile apps', async ({
  page
}) => {
  await page.goto('/');

  await page.getByRole('link', { name: 'Download for iPhone, iPad, or Android' }).click();
  await expect(page).toHaveURL(/#download$/);
  const downloads = page.locator('#download');
  for (const appDownload of appDownloads) {
    const storeLink = downloads.getByRole('link', {
      name: appDownload.linkLabel,
      exact: true
    });
    await expect(storeLink).toBeVisible();
    await expect(storeLink).toHaveAttribute('href', appDownload.url);
    await expect(storeLink).toHaveAttribute('target', '_blank');
    await expect(storeLink).toHaveAttribute('rel', 'noopener noreferrer');
    await expect(storeLink.locator('img')).toHaveAttribute(
      'src',
      appDownload.badge.src
    );
  }
  await expect(page.locator('.store-badge-link')).toHaveCount(
    appDownloads.length
  );

  await expect(
    page.getByRole('heading', { name: 'Take Agent P with you.' })
  ).toBeVisible();
  await expect(
    page.getByRole('link', { name: /investment overview/i })
  ).toHaveCount(0);
  await expect(
    page.getByRole('link', { name: 'Our thesis', exact: true })
  ).toHaveCount(0);
});

test('the hero and download section link to all three daemon installers', async ({ page }) => {
  await page.goto('/');

  for (const section of ['.hero', '#download']) {
    const installers = page.locator(section).getByRole('group', {
      name: 'Install Agent Please Daemon'
    });
    for (const [name, path] of [
      [/^macOS/, '/install/macos/download'],
      [/^Linux/, '/install/linux'],
      [/^Windows/, '/install/windows']
    ] as const) {
      const link = installers.getByRole('link', { name });
      await expect(link).toBeVisible();
      await expect(link).toHaveAttribute('href', path);
    }
  }
});

test('visitors can move from the pitch to the capability index', async ({
  page
}) => {
  await page.goto('/');
  await page.getByRole('link', { name: 'Explore all capabilities' }).click();

  await expect(page).toHaveURL(/\/capabilities$/);
  await expect(
    page.getByRole('heading', {
      level: 1,
      name: 'A personal agent, built around you.'
    })
  ).toBeVisible();
});

for (const capability of capabilities) {
  test(`the ${capability.shortTitle} page has unique search metadata`, async ({
    page
  }) => {
    const path = `/capabilities/${capability.slug}`;
    await page.goto(path);

    await expect(page).toHaveTitle(`${capability.title} — Agent Please`);
    await expect(page.locator('meta[name="description"]')).toHaveAttribute(
      'content',
      capability.metaDescription
    );
    await expect(page.locator('link[rel="canonical"]')).toHaveAttribute(
      'href',
      `${marketingSite.url}${path}`
    );
    await expect(
      page.getByRole('heading', { level: 1, name: capability.title })
    ).toBeVisible();
    await expect(page.locator('time')).toHaveAttribute(
      'datetime',
      capability.updatedAt
    );
  });
}

test('the investor overview is available only as an unlisted direct-share page', async ({
  page
}) => {
  await page.goto('/investors');

  await expect(page).toHaveTitle(investorPage.title);
  await expect(page.locator('meta[name="robots"]')).toHaveAttribute(
    'content',
    'noindex,follow'
  );
  await expect(page.locator('meta[name="description"]')).toHaveAttribute(
    'content',
    investorPage.description
  );
  await expect(page.locator('link[rel="canonical"]')).toHaveAttribute(
    'href',
    `${marketingSite.url}/investors`
  );
  await expect(
    page.getByRole('heading', {
      level: 1,
      name: 'Personal AI should work for the person.'
    })
  ).toBeVisible();
});

for (const page of Object.values(legalPages)) {
  test(`the ${page.path} trust page is public and has unique metadata`, async ({
    page: browserPage
  }) => {
    await browserPage.goto(page.path);

    await expect(browserPage).toHaveTitle(page.title);
    await expect(
      browserPage.locator('meta[name="description"]')
    ).toHaveAttribute('content', page.description);
    await expect(
      browserPage.locator('link[rel="canonical"]')
    ).toHaveAttribute('href', `${marketingSite.url}${page.path}`);
    await expect(
      browserPage.locator('main h1')
    ).toBeVisible();
    await expect(
      browserPage.getByRole('navigation', { name: 'On this page' })
    ).toBeVisible();
    await expect(
      browserPage.locator('footer').getByRole('link', {
        name: 'Privacy policy'
      })
    ).toBeVisible();
  });
}

test('the privacy policy states the analytics position', async ({
  page
}) => {
  await page.goto('/privacy');

  await expect(
    page.getByText('we do not run third-party product or marketing analytics', {
      exact: false
    })
  ).toBeVisible();
  await expect(
    page.getByText(
      'We do not promise that provider processing is end-to-end encrypted',
      { exact: false }
    )
  ).toBeVisible();
});

test('the account-deletion resource is reachable without the mobile app', async ({
  page
}) => {
  await page.goto('/account-deletion');

  await expect(
    page.getByRole('heading', {
      level: 1,
      name: 'Delete your account and your data.'
    })
  ).toBeVisible();
  await expect(
    page.getByRole('link', { name: 'Open Agent Please settings' })
  ).toHaveAttribute('href', '/settings');
  await expect(
    page.getByRole('link', { name: 'Sign in to Agent Please' })
  ).toHaveAttribute('href', '/login');
  await expect(
    page.getByRole('link', { name: 'Email a deletion request' })
  ).toHaveAttribute(
    'href',
    'mailto:agent-please@atmz.ai?subject=Agent%20Please%20account%20deletion'
  );
});

test('the sitemap covers every public capability without exposing app routes', async ({
  request
}) => {
  const response = await request.get('/sitemap.xml');

  expect(response.ok()).toBe(true);
  expect(response.headers()['content-type']).toMatch(/xml/);

  const sitemap = await response.text();
  const publicPaths = [
    '/',
    '/capabilities',
    ...capabilities.map(
      (capability) => `/capabilities/${capability.slug}`
    ),
    ...Object.values(legalPages).map((page) => page.path)
  ];

  for (const path of publicPaths) {
    expect(sitemap).toContain(`<loc>${marketingSite.url}${path}</loc>`);
  }
  expect(sitemap).not.toContain(
    `<loc>${marketingSite.url}/investors</loc>`
  );
  expect(sitemap).not.toContain(`<loc>${marketingSite.url}/live</loc>`);
  expect(sitemap).not.toContain(
    `<loc>${marketingSite.url}/link-device</loc>`
  );
});

test('robots points crawlers to the sitemap', async ({ request }) => {
  const response = await request.get('/robots.txt');

  expect(response.ok()).toBe(true);
  expect(await response.text()).toContain(
    `Sitemap: ${marketingSite.url}/sitemap.xml`
  );
});