import { expect, test, type Page } from '@playwright/test';

test.use({ viewport: { width: 390, height: 844 } });

async function installLiveTestBrowser(page: Page) {
  await page.addInitScript(() => {
    const srcObjectDescriptor = Object.getOwnPropertyDescriptor(
      HTMLMediaElement.prototype,
      'srcObject'
    );
    if (srcObjectDescriptor?.get && srcObjectDescriptor.set) {
      Object.defineProperty(HTMLMediaElement.prototype, 'srcObject', {
        configurable: true,
        get() {
          return srcObjectDescriptor.get?.call(this);
        },
        set(value: MediaProvider | null) {
          const state = window as typeof window & {
            __visualPreviewAssignments?: number;
          };
          if (value) {
            state.__visualPreviewAssignments =
              (state.__visualPreviewAssignments ?? 0) + 1;
          }
          srcObjectDescriptor.set?.call(this, value);
        }
      });
    }

    class TestWebSocket {
      static readonly CONNECTING = 0;
      static readonly OPEN = 1;
      static readonly CLOSING = 2;
      static readonly CLOSED = 3;

      readyState = 0;
      binaryType = 'blob';
      sent: string[] = [];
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

      send(data: string) {
        this.sent.push(data);
      }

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
        getUserMedia: async (constraints: MediaStreamConstraints) => {
          if (constraints.video) {
            const canvas = document.createElement('canvas');
            canvas.width = 640;
            canvas.height = 480;
            const context = canvas.getContext('2d');
            if (context) {
              context.fillStyle = '#3867d6';
              context.fillRect(0, 0, canvas.width, canvas.height);
            }
            return canvas.captureStream(1);
          }
          const audioContext = new AudioContext();
          return audioContext.createMediaStreamDestination().stream;
        },
        getDisplayMedia: async () => {
          const canvas = document.createElement('canvas');
          canvas.width = 640;
          canvas.height = 480;
          const context = canvas.getContext('2d');
          if (context) {
            context.fillStyle = '#3867d6';
            context.fillRect(0, 0, canvas.width, canvas.height);
          }
          return canvas.captureStream(1);
        }
      }
    });
  });
}

test('publishes live conversation media session metadata', async ({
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
  await installLiveTestBrowser(page);

  await page.goto('/live');
  await page.getByTestId('live-start-button').click();

  await expect
    .poll(() =>
      page.evaluate(() =>
        'mediaSession' in navigator
          ? navigator.mediaSession.metadata?.title ?? null
          : 'unsupported'
      )
    )
    .toBe('Agent P is in a live conversation');
});

test('transcript bubbles follow speaker turns and controls stay visible', async ({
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
  await installLiveTestBrowser(page);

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
    const send = (role: 'user' | 'assistant', text: string) => {
      socket.onmessage?.(
        new MessageEvent('message', {
          data: JSON.stringify({ type: 'transcript', role, text })
        })
      );
    };

    send('user', 'Hello there.');
    send('user', 'This is one turn.');
    send('assistant', 'Hi.');
    send('assistant', 'This is one response.');
    for (let turn = 0; turn < 5; turn += 1) {
      send(
        'user',
        `Question ${turn} with enough words to wrap onto another line.`
      );
      send('user', 'This is still the same question.');
      send(
        'assistant',
        `Answer ${turn} with enough words to wrap onto another line.`
      );
      send('assistant', 'This is still the same answer.');
    }
  });

  await expect(page.locator('.transcript li')).toHaveCount(12);
  await expect(page.locator('.transcript li').first()).toContainText(
    'Hello there. This is one turn.'
  );
  await expect(page.locator('.transcript li').nth(1)).toContainText(
    'Hi. This is one response.'
  );
  await expect
    .poll(() =>
      page.locator('.transcript').evaluate(
        (element) => element.scrollHeight > element.clientHeight
      )
    )
    .toBe(true);
  await expect
    .poll(() =>
      page.locator('.transcript').evaluate(
        (element) =>
          Math.abs(
            element.scrollTop -
              (element.scrollHeight - element.clientHeight)
          ) < 2
      )
    )
    .toBe(true);

  const controls = page.locator('.conversation-controls');
  await expect(controls).toBeVisible();
  const bounds = await controls.boundingBox();
  expect(bounds).not.toBeNull();
  expect(bounds!.y + bounds!.height).toBeLessThanOrEqual(844);
  await expect(page.getByRole('button', { name: 'Mute' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Interrupt' })).toHaveCount(0);
  await expect(
    page.getByRole('button', { name: 'End', exact: true })
  ).toBeVisible();
  await expect(
    page.getByRole('button', { name: 'Share screen' })
  ).toBeVisible();
  await expect(
    page.getByRole('button', { name: 'Share camera' })
  ).toBeVisible();

  for (const name of [
    'Mute',
    'Share screen',
    'Share camera',
    'Send feedback',
    'End'
  ]) {
    const button = page.getByRole('button', {
      name,
      exact: name === 'End'
    });
    const bounds = await button.boundingBox();
    expect(bounds).not.toBeNull();
    expect(bounds!.width).toBeLessThanOrEqual(96);
    expect(bounds!.height).toBeLessThanOrEqual(96);
    const visibleText = (await button.textContent())?.trim() ?? '';
    expect(visibleText.split(/\s+/)).toHaveLength(1);
  }

  await page.getByRole('button', { name: 'Share screen' }).click();
  await expect(page.locator('.visual-preview')).toBeVisible();

  await page.evaluate(() => {
    const state = window as typeof window & {
      __visualPreviewAssignments?: number;
      __agentPleaseTestSocket?: {
        onmessage: ((event: MessageEvent) => void) | null;
      };
    };
    state.__visualPreviewAssignments = 0;
    state.__agentPleaseTestSocket?.onmessage?.(
      new MessageEvent('message', {
        data: JSON.stringify({
          type: 'transcript',
          role: 'assistant',
          text: 'A state update must not reload the preview.'
        })
      })
    );
  });
  await expect(
    page.locator('.transcript li').last()
  ).toContainText('A state update must not reload the preview.');
  expect(
    await page.evaluate(
      () =>
        (
          window as typeof window & {
            __visualPreviewAssignments?: number;
          }
        ).__visualPreviewAssignments
    )
  ).toBe(0);

  await page.getByRole('button', { name: 'Stop screen' }).click();
  await expect(page.locator('.visual-preview')).toHaveCount(0);

  await page.getByRole('button', { name: 'Share camera' }).click();
  await expect(page.locator('.visual-preview')).toBeVisible();
  await page.getByRole('button', { name: 'Switch camera' }).click();
  await expect(page.locator('.visual-preview')).toBeVisible();
  await page.getByRole('button', { name: 'Stop camera' }).click();
  await expect(page.locator('.visual-preview')).toHaveCount(0);

  await page.getByRole('link', { name: 'History', exact: true }).click();
  await expect(page.getByText('Ongoing', { exact: true })).toBeVisible();
  const globalMute = page.getByRole('button', {
    name: 'Mute microphone'
  });
  await expect(globalMute).toBeVisible();
  await globalMute.click();
  const globalUnmute = page.getByRole('button', {
    name: 'Unmute microphone'
  });
  await expect(globalUnmute).toBeVisible();
  await globalUnmute.click();
  await page.getByRole('link', { name: 'Live conversation', exact: true }).click();
  await expect(
    page.getByRole('button', { name: 'End', exact: true })
  ).toBeVisible();
  await expect(
    page.getByTestId('live-start-button')
  ).toHaveCount(0);
});

test('an artifact request asks for folder access and Not now returns cancellation', async ({ context, page }) => {
  await context.addCookies([{ name: 'agent-please-test-session', value: '1', url: 'http://127.0.0.1:4180' }]);
  await installLiveTestBrowser(page);
  await page.goto('/live');
  await page.getByTestId('live-start-button').click();
  await expect.poll(() => page.evaluate(() => typeof Reflect.get(window, '__agentPleaseTestSocket')?.onmessage)).toBe('function');
  await page.evaluate(() => {
    Reflect.get(window, '__agentPleaseTestSocket').onmessage(new MessageEvent('message', {
      data: JSON.stringify({ type: 'tool_call', name: 'save_artifact', callId: 'artifact-1', arguments: { filename: 'summary.md', content: '# Summary' } })
    }));
  });
  await expect(page.getByRole('region', { name: 'Working folder access' })).toContainText('summary.md');
  await expect(page.getByText('save artifact — started')).toBeVisible();
  await page.getByRole('button', { name: 'Not now' }).click();
  await expect(page.getByRole('region', { name: 'Working folder access' })).toHaveCount(0);
  await expect.poll(() => page.evaluate(() => Reflect.get(window, '__agentPleaseTestSocket').sent.some((message: string) => {
    const payload = JSON.parse(message);
    return payload.callId === 'artifact-1' && payload.response?.status === 'cancelled';
  }))).toBe(true);
  await expect(page.getByText('save artifact — cancelled')).toBeVisible();
  await page.getByRole('button', { name: 'End', exact: true }).click();
  await page.goto('/conversations');
  await page.locator('a[href^="/conversations/"]').click();
  await expect(page.getByText('save artifact — started')).toBeVisible();
  await expect(page.getByText('save artifact — cancelled')).toBeVisible();
});

test('voice feedback opens a confirmation form and submits', async ({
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
  await installLiveTestBrowser(page);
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
          type: 'tool_call',
          name: 'submit_feedback',
          callId: 'call-1',
          arguments: {
            kind: 'bug',
            title: 'Camera preview is sideways',
            description:
              'Switching cameras rotates the preview.'
          }
        })
      })
    );
  });

  await expect(page.getByTestId('feedback-kind')).toHaveValue('bug');
  await expect(page.getByTestId('feedback-title')).toHaveValue(
    'Camera preview is sideways'
  );
  await expect(
    page.getByTestId('feedback-description')
  ).toHaveValue('Switching cameras rotates the preview.');

  await page.getByTestId('feedback-submit').click();
  await expect(
    page.getByText('Feedback submitted')
  ).toBeVisible();
  await expect(
    page.getByRole('link', { name: 'View issue #42' })
  ).toHaveAttribute(
    'href',
    'https://github.com/agent-please/agent-please/issues/42'
  );
  await expect(
    page.getByText('Support reference: test-support-id')
  ).toBeVisible();

  const toolResponse = await page.evaluate(() => {
    const socket = (
      window as typeof window & {
        __agentPleaseTestSocket?: { sent: string[] };
      }
    ).__agentPleaseTestSocket;
    return socket?.sent.find((value) =>
      value.includes('"type":"tool_response"')
    );
  });
  expect(toolResponse).toContain('"callId":"call-1"');
  expect(toolResponse).toContain('"status":"submitted"');
  expect(toolResponse).toContain('"kind":"bug"');
  expect(toolResponse).toContain('"supportId":"test-support-id"');
});