import installScript from '../../../../../windows-daemon/install.ps1?raw';

export const prerender = true;

export function GET() {
	return new Response(installScript, {
		headers: {
			'content-type': 'text/plain; charset=utf-8',
			'cache-control': 'public, max-age=300'
		}
	});
}