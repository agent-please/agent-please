import { expect, test } from '@playwright/test';

for (const [route, section, heading] of [
  ['/install/macos', 'macos', 'macOS'],
  ['/install/linux', 'linux', 'Linux'],
  ['/install/windows', 'windows', 'Windows']
] as const) {
  test(`the ${section} installer opens browser instructions`, async ({ page }) => {
    await page.goto(route);

    await expect(page).toHaveURL(new RegExp(`/install#${section}$`));
    await expect(
      page.getByRole('heading', { name: 'Install Agent Please Daemon' })
    ).toBeVisible();
    await expect(
      page.getByRole('heading', { name: heading, exact: true })
    ).toBeVisible();
  });
}

test('the install page links to the macOS DMG', async ({ page }) => {
  await page.goto('/install');

  await expect(
    page.getByRole('link', { name: 'Download for macOS' })
  ).toHaveAttribute('href', '/install/macos/download');
  await expect(page.getByText('agent-please-daemon-windows')).toHaveCount(0);
});
