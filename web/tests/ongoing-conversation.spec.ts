import { expect, test } from '@playwright/test';

test.use({ viewport: { width: 390, height: 844 } });

test('history returns to the ongoing conversation instead of its transcript', async ({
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
  await page.addInitScript(() => {
    class TestWebSocket {
      static readonly CONNECTING = 0;
      static readonly OPEN = 1;
      static readonly CLOSING = 2;
      static readonly CLOSED = 3;

      readyState = 0;
      binaryType = 'blob';
      onopen: ((event: Event) => void) | null = null;
      onmessage: ((event: MessageEvent) => void) | null = null;
      onerror: ((event: Event) => void) | null = null;
      onclose: ((event: CloseEvent) => void) | null = null;

      constructor() {
        Object.assign(window, { __agentPleaseTestSocket: this });
        setTimeout(() => {
          this.readyState = TestWebSocket.OPEN;
          this.onopen?.(new Event('open'));
        }, 0);
      }

      send() {}

      close() {
        if (this.readyState === TestWebSocket.CLOSED) return;
        this.readyState = TestWebSocket.CLOSED;
        this.onclose?.(new CloseEvent('close'));
      }
    }

    Object.defineProperty(window, 'WebSocket', {
      configurable: true,
      value: TestWebSocket
    });
    Object.defineProperty(navigator, 'mediaDevices', {
      configurable: true,
      value: {
        getUserMedia: async () => {
          const audioContext = new AudioContext();
          return audioContext.createMediaStreamDestination().stream;
        }
      }
    });
  });

  await page.goto('/live');
  await page.getByTestId('live-start-button').click();
  await expect
    .poll(() =>
      page.evaluate(
        () =>
          typeof (
            window as typeof window & {
              __agentPleaseTestSocket?: {
                onmessage: ((event: MessageEvent) => void) | null;
              };
            }
          ).__agentPleaseTestSocket?.onmessage === 'function'
      )
    )
    .toBe(true);
  await page.evaluate(() => {
    const socket = (
      window as typeof window & {
        __agentPleaseTestSocket?: {
          onmessage: ((event: MessageEvent) => void) | null;
        };
      }
    ).__agentPleaseTestSocket;
    if (!socket?.onmessage) {
      throw new Error('The test relay socket is not connected.');
    }
    socket.onmessage(
      new MessageEvent('message', {
        data: JSON.stringify({
          type: 'transcript',
          role: 'user',
          text: 'Keep this conversation running'
        })
      })
    );
    socket.onmessage(
      new MessageEvent('message', {
        data: JSON.stringify({
          type: 'transcript',
          role: 'assistant',
          text: 'It is still running.'
        })
      })
    );
  });

  await page.getByRole('link', { name: 'History', exact: true }).click();
  await expect(page).toHaveURL(/\/conversations$/);
  const ongoingLink = page.getByRole('link', {
    name: /Keep this conversation running/
  });
  await expect(ongoingLink).toBeVisible();
  await expect(ongoingLink).toContainText('Ongoing');

  await ongoingLink.click();

  await expect(page).toHaveURL(/\/live$/);
  await expect(
    page.getByTestId('live-conversation-state')
  ).not.toHaveAttribute('data-state', 'idle');
});
