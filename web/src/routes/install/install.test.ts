import { describe, expect, it } from 'vitest';

import { GET as macInstaller } from './macos/+server';
import { GET as macDownload } from './macos/download/+server';
import { GET as linuxInstaller } from './linux/+server';
import { GET as windowsInstaller } from './windows/+server';

describe('daemon installers', () => {
	it('serves the macOS installer as a shell script', async () => {
		const response = macInstaller();

		expect(response.headers.get('content-type')).toBe('text/x-shellscript; charset=utf-8');
		const script = await response.text();
		expect(script).toContain('agent-please-daemon-macos-${architecture}.tar.gz');
		expect(script).toContain('agent-please-daemon" login');
		expect(script).toContain('agent-please-daemon" approve-remote-access');
		expect(script).toContain('agent-please-daemon" install');
	});

	it('redirects browsers to the install page while curl receives scripts', async () => {
		for (const [handler, fragment] of [
			[macInstaller, 'macos'],
			[linuxInstaller, 'linux'],
			[windowsInstaller, 'windows']
		] as const) {
			const response = handler({
				request: new Request('https://agentp.lease/install', {
					headers: { accept: 'text/html' }
				})
			});
			expect(response.status).toBe(303);
			expect(response.headers.get('location')).toBe(`/install#${fragment}`);
		}
	});

	it('redirects the macOS download to the latest signed installer', () => {
		const response = macDownload();

		expect(response.status).toBe(302);
		expect(response.headers.get('location')).toBe(
			'https://github.com/agent-please/agent-please/releases/latest/download/AgentPleaseDaemon-macOS.dmg'
		);
	});

	it('serves the Linux installer as a shell script', async () => {
		const response = linuxInstaller();

		expect(response.headers.get('content-type')).toBe('text/x-shellscript; charset=utf-8');
		const script = await response.text();
		expect(script).toContain('agent-please-daemon-linux-${architecture}.tar.gz');
		expect(script).toContain('agent-please-daemon" login');
		expect(script).toContain('agent-please-daemon" approve-remote-access');
		expect(script).toContain('agent-please-daemon" install');
	});

	it('serves the Windows installer as PowerShell', async () => {
		const response = windowsInstaller();

		expect(response.headers.get('content-type')).toBe('text/plain; charset=utf-8');
		const script = await response.text();
		expect(script).toContain('agent-please-daemon-windows-$architecture.zip');
		expect(script).toContain('& $executable install');
	});
});