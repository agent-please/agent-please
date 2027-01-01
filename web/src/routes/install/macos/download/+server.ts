const installerUrl =
	'https://github.com/agent-please/agent-please/releases/latest/download/AgentPleaseDaemon-macOS.dmg';

export function GET() {
	return new Response(null, {
		status: 302,
		headers: {
			location: installerUrl,
			'cache-control': 'public, max-age=300'
		}
	});
}
