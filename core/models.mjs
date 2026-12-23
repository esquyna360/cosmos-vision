export const modelIds = {
  sonnet: 'claude-sonnet-5-6',
  opus: 'claude-opus-5-6',
  haiku: 'claude-haiku-5-5'
};

export const defaultModel = 'sonnet';
export const defaultEffort = 'low';

export function resolveRoute(config = {}) {
  return {
    model: modelIds[config.model] ? config.model : defaultModel,
    effort: config.effort || defaultEffort
  };
}

export function sessionArgs({ model, effort }) {
  return [
    '-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose',
    '--model', modelIds[model] ?? model, '--effort', effort,
    '--setting-sources', '', '--no-session-persistence',
    '--tools', '', '--strict-mcp-config'
  ];
}
