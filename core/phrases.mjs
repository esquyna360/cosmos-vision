const phrases = {
  pt: { done: 'Feito.', stopped: 'Parei.', stoppedStatus: 'parado', understanding: 'entendendo', thinking: 'pensando', doing: 'fazendo' },
  en: { done: 'Done.', stopped: 'Stopped.', stoppedStatus: 'stopped', understanding: 'reading', thinking: 'thinking', doing: 'doing' },
  es: { done: 'Hecho.', stopped: 'Me detuve.', stoppedStatus: 'detenido', understanding: 'entendiendo', thinking: 'pensando', doing: 'haciendo' }
};

let current = phrases.en;

export function useLanguageOf(config = {}) {
  current = phrases[config.language_in_use] ?? current;
  return config;
}

export function phrase(name) {
  return current[name];
}
