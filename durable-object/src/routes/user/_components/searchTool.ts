export const SEARCH_TOOL_NAME = 'web_search';

export const SEARCH_TOOL_DESCRIPTION =
  'Search the web for current information. Use this when the user asks about recent events, current facts, products, documentation, or anything that may have changed after your training data. Return concise answers grounded in the search results and cite the relevant sources.';

export const SEARCH_TOOL_PARAMETERS = {
  type: 'object',
  properties: {
    query: {
      type: 'string',
      description: 'A concise web search query.'
    }
  },
  required: ['query']
} as const;
