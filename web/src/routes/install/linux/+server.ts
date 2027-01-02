import installScript from '../../../../../linux-daemon/install.sh?raw';

export function GET(event?: { request: Request }) {
	if (event?.request.headers.get('accept')?.includes('text/html')) {
		return new Response(null, {
			status: 303,
			headers: { location: '/install#linux' }
		});
	}
	return new Response(installScript, {
		headers: {
			'content-type': 'text/x-shellscript; charset=utf-8',
			'cache-control': 'public, max-age=300'
		}
	});
}