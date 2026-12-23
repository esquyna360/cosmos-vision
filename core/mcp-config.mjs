import { fileURLToPath } from 'node:url';

const server = fileURLToPath(new URL('../mcp/server.js', import.meta.url));

export const mcpConfig = JSON.stringify({ mcpServers: { 'cosmos-vision': { command: process.execPath, args: [server] } } });
