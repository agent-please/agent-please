import installScript from '../../../../../macos-daemon/install.sh?raw';

export function GET(event?: { request: Request }) {
	if (event?.request.headers.get('accept')?.includes('text/html')) {
		return new Response(null, {
			status: 303,
			headers: { location: '/install#macos' }
		});
	}
	return new Response(installScript, {
		headers: {
			'content-type': 'text/x-shellscript; charset=utf-8',
			'cache-control': 'public, max-age=300'
		}
	});
}