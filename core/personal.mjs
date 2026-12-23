import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const personalFile = fileURLToPath(new URL('../voice/pessoal.md', import.meta.url));

export const personalPreferences = existsSync(personalFile) ? `\n\nPreferências do usuário:\n${readFileSync(personalFile, 'utf8')}` : '';
