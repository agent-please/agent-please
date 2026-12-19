export const SEARCH_TOOL_NAME = 'web_search';

export const SEARCH_TOOL_DESCRIPTION =
  'Search the web for current information. Use this before answering whenever you do not know something, are uncertain, or the answer may have changed after your training data. Do not guess. Return concise answers grounded in the search results and cite the relevant sources.';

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
