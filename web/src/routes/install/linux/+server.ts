import installScript from '../../../../../linux-daemon/install.sh?raw';

export const prerender = true;

export function GET() {
	return new Response(installScript, {
		headers: {
			'content-type': 'text/x-shellscript; charset=utf-8',
			'cache-control': 'public, max-age=300'
		}
	});
}