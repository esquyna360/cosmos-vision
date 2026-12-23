import net from 'node:net';
import os from 'node:os';
import path from 'node:path';

export const socketPath = path.join(os.homedir(), 'Library/Application Support/Cosmos Vision/agent.sock');

export class DeskClient {
  constructor() {
    this.socket = null;
    this.pending = new Map();
    this.buffer = '';
    this.nextId = 1;
  }

  connect() {
    if (this.socket && !this.socket.destroyed) return Promise.resolve();
    return new Promise((resolve, reject) => {
      const socket = net.connect(socketPath);
      socket.setEncoding('utf8');
      socket.once('connect', () => { this.socket = socket; resolve(); });
      socket.once('error', (error) => {
        reject(new Error(`Cosmos Vision não está rodando (${error.code}). Abra o app "Cosmos Vision"`));
      });
      socket.on('data', (chunk) => this.receive(chunk));
      socket.on('close', () => {
        for (const { reject: fail } of this.pending.values()) fail(new Error('conexão com o Cosmos Vision caiu'));
        this.pending.clear();
        this.socket = null;
      });
    });
  }

  receive(chunk) {
    this.buffer += chunk;
    let newline;
    while ((newline = this.buffer.indexOf('\n')) >= 0) {
      const line = this.buffer.slice(0, newline);
      this.buffer = this.buffer.slice(newline + 1);
      const reply = JSON.parse(line);
      const waiter = this.pending.get(reply.id);
      if (!waiter) continue;
      this.pending.delete(reply.id);
      if (reply.ok) waiter.resolve({ ...reply.result, _ms: reply.ms });
      else waiter.reject(new Error(reply.error));
    }
  }

  async call(cmd, args = {}) {
    await this.connect();
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.socket.write(JSON.stringify({ id, cmd, args }) + '\n');
    });
  }

  close() { this.socket?.end(); }
}
