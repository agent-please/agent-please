import installScript from '../../../../../windows-daemon/install.ps1?raw';

export function GET(event?: { request: Request }) {
	if (event?.request.headers.get('accept')?.includes('text/html')) {
		return new Response(null, {
			status: 303,
			headers: { location: '/install#windows' }
		});
	}
	return new Response(installScript, {
		headers: {
			'content-type': 'text/plain; charset=utf-8',
			'cache-control': 'public, max-age=300'
		}
	});
}