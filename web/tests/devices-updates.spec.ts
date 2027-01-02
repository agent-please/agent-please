import { expect, test } from '@playwright/test';

const daemonId = 'mac-1';

function updateFrame(
  sequence: number,
  event: Record<string, unknown>
): string {
  return JSON.stringify({
    type: 'agent.event',
    from: {
      id: daemonId,
      role: 'desktop',
      name: 'Studio Mac',
      hostname: 'studio-mac.local'
    },
    payload: {
      version: 1,
      sequence,
      task_id: null,
      occurred_at_ms: sequence * 1000,
      event
    }
  });
}

async function installTestSocket(page: import('@playwright/test').Page) {
  await page.addInitScript(() => {
    class TestWebSocket {
      static readonly CONNECTING = 0;
      static readonly OPEN = 1;
      static readonly CLOSING = 2;
      static readonly CLOSED = 3;

      readyState = 0;
      binaryType = 'blob';
      sent: string[] = [];
      private listeners = new Map<string, Set<(event: Event) => void>>();

      constructor() {
        Object.assign(window, { __agentPleaseTestSocket: this });
        setTimeout(() => {
          this.readyState = TestWebSocket.OPEN;
          this.dispatch('open', new Event('open'));
        }, 0);
      }

      addEventListener(type: string, listener: (event: Event) => void) {
        const listeners = this.listeners.get(type) ?? new Set();
        listeners.add(listener);
        this.listeners.set(type, listeners);
      }

      removeEventListener(type: string, listener: (event: Event) => void) {
        this.listeners.get(type)?.delete(listener);
      }

      send(data: string) {
        this.sent.push(data);
      }

      emitMessage(payload: string) {
        this.dispatch('message', new MessageEvent('message', { data: payload }));
      }

      close() {
        if (this.readyState === TestWebSocket.CLOSED) return;
        this.readyState = TestWebSocket.CLOSED;
        this.dispatch('close', new CloseEvent('close'));
      }

      private dispatch(type: string, event: Event) {
        for (const listener of this.listeners.get(type) ?? []) {
          listener(event);
        }
      }
    }

    Object.defineProperty(window, 'WebSocket', {
      configurable: true,
      value: TestWebSocket
    });
  });
}

async function signIn(page: import('@playwright/test').Page) {
  await page.context().addCookies([
    {
      name: 'agent-please-test-session',
      value: '1',
      url: 'http://127.0.0.1:4180'
    }
  ]);
}

async function waitForSocket(page: import('@playwright/test').Page) {
  await page.waitForFunction(() => {
    const socket = (
      window as typeof window & {
        __agentPleaseTestSocket?: { readyState: number };
      }
    ).__agentPleaseTestSocket;
    return socket?.readyState === 1;
  });
}

async function emitUpdate(
  page: import('@playwright/test').Page,
  frame: string
) {
  await waitForSocket(page);
  await page.evaluate((payload) => {
    const socket = (
      window as typeof window & {
        __agentPleaseTestSocket: { emitMessage: (payload: string) => void };
      }
    ).__agentPleaseTestSocket;
    socket.emitMessage(payload);
  }, frame);
}

test('the remote device page prompts for and installs a daemon update', async ({
  page
}) => {
  await installTestSocket(page);
  await signIn(page);
  await page.goto(
    `/devices/${daemonId}?name=Studio%20Mac&hostname=studio-mac.local`
  );
  await waitForSocket(page);

  await emitUpdate(
    page,
    updateFrame(1, {
      update_available: {
        version: '79',
        tag: 'daemon-v79',
        release_url:
          'https://github.com/agent-please/agent-please/releases/tag/daemon-v79'
      }
    })
  );

  await expect(page.getByText('Version 79')).toBeVisible();
  await expect(
    page.getByRole('button', { name: 'Update now' })
  ).toBeVisible();

  await page.getByRole('button', { name: 'Update now' }).click();
  const command = await page.evaluate(() => {
    const socket = (
      window as typeof window & {
        __agentPleaseTestSocket: { sent: string[] };
      }
    ).__agentPleaseTestSocket;
    return JSON.parse(socket.sent.at(-1) ?? '{}') as Record<string, unknown>;
  });
  expect(command).toMatchObject({
    type: 'agent.command',
    to: daemonId,
    payload: {
      command: { update_install: { tag: 'daemon-v79' } }
    }
  });

  await emitUpdate(
    page,
    updateFrame(2, { update_installing: { version: 'daemon-v79' } })
  );
  await expect(
    page.getByRole('button', { name: 'Installing…' })
  ).toBeDisabled();

  await emitUpdate(
    page,
    updateFrame(3, { update_installed: { version: 'daemon-v79' } })
  );
  await expect(
    page.getByText('Update installed. Reconnecting…')
  ).toBeVisible();
});

test('the remote device page shows update failures and dismisses them', async ({
  page
}) => {
  await installTestSocket(page);
  await signIn(page);
  await page.goto(
    `/devices/${daemonId}?name=Studio%20Mac&hostname=studio-mac.local`
  );
  await waitForSocket(page);

  await emitUpdate(
    page,
    updateFrame(1, {
      update_available: {
        version: '79',
        tag: 'daemon-v79',
        release_url:
          'https://github.com/agent-please/agent-please/releases/tag/daemon-v79'
      }
    })
  );
  await emitUpdate(
    page,
    updateFrame(2, {
      update_failed: {
        version: 'daemon-v79',
        message: 'Checksum verification failed.'
      }
    })
  );

  await expect(
    page.getByText('Checksum verification failed.')
  ).toBeVisible();
  await page.getByRole('button', { name: 'Later' }).click();
  await expect(page.getByText('Version 79')).not.toBeVisible();
});

test('offline device list explains how to reconnect instead of assuming no install', async ({
  page
}) => {
  await installTestSocket(page);
  await signIn(page);
  await page.goto('/devices');
  await waitForSocket(page);

  await expect(
    page.getByRole('heading', { name: 'No daemons online' })
  ).toBeVisible();
  const setupLink = page.getByRole('link', {
    name: 'Install or reconnect a daemon'
  });
  await expect(setupLink).toBeVisible();
  await expect(setupLink).toHaveAttribute('href', '/install');
});
