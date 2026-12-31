import { defineEnvVars } from '@sveltejs/kit/env';

export const variables = defineEnvVars({
  AGENT_PLEASE_AUTH_API_URL: {
    description: 'The Agent Please Durable Object transition API base URL.',
    schema: (value) => {
      if (value === undefined || value === '') {
        return 'http://localhost:8787';
      }
      const url = new URL(value);
      if (url.protocol !== 'https:' && url.protocol !== 'http:') {
        throw new Error('AGENT_PLEASE_AUTH_API_URL must be an HTTP or HTTPS URL');
      }
      return value;
    }
  },
  AGENT_PLEASE_PUBLIC_API_URL: {
    public: true,
    description:
      'The browser-reachable Agent Please API base URL used for signaling WebSockets.',
    schema: (value) => {
      if (value === undefined || value === '') {
        return 'http://localhost:8787';
      }
      const url = new URL(value);
      if (url.protocol !== 'https:' && url.protocol !== 'http:') {
        throw new Error(
          'AGENT_PLEASE_PUBLIC_API_URL must be an HTTP or HTTPS URL'
        );
      }
      return value;
    }
  },
  AGENT_PLEASE_SESSION_COOKIE_DOMAIN: {
    description:
      'The parent domain that receives the session cookie so the browser can open the signaling WebSocket on the API subdomain.',
    schema: (value) => (value === '' ? undefined : value)
  }
});