import { fileURLToPath } from 'node:url';

const project = fileURLToPath(new URL('..', import.meta.url)).replace(/\/$/, '');
const finder = (path) => [{ do: 'open', url: path }, { do: 'wait', ms: 1200 }];
const site = (url) => [{ do: 'open', url }, { do: 'wait', ms: 3000 }];
const navigate = (url) => [{ do: 'activate', app: 'Brave Browser' }, { do: 'key', keys: 'cmd+l' }, { do: 'type', text: url }, { do: 'key', keys: 'return' }, { do: 'wait', ms: 2500 }];
const title = (app, part) => (v) => v.front === app && v.window.toLowerCase().includes(part.toLowerCase());
const url = (part) => (v) => v.url.toLowerCase().includes(part.toLowerCase());

export const tasks = [
  { kind: 'abrir app', text: 'abre a calculadora', check: (v) => v.front === 'Calculator', cleanup: [{ do: 'key', keys: 'cmd+q' }] },
  { kind: 'abrir pasta pelo nome', setup: [{ do: 'activate', app: 'Brave Browser' }], text: 'abre a pasta cosmos-vision no Finder', check: title('Finder', 'cosmos-vision') },
  { kind: 'abrir pasta protegida', setup: [{ do: 'activate', app: 'Brave Browser' }], text: 'abre meus downloads', check: title('Finder', 'Downloads') },
  { kind: 'revelar arquivo', setup: [{ do: 'activate', app: 'Brave Browser' }], text: 'mostra o arquivo Package.swift do cosmos-vision no Finder', check: title('Finder', 'cosmos-vision') },
  { kind: 'abrir site', text: 'abre a wikipedia', check: url('wikipedia.org') },
  { kind: 'pesquisa na web', text: 'pesquisa previsão do tempo em Lisboa', check: (v) => url('google.')(v) && /lisboa/i.test(decodeURIComponent(v.url)) },
  { kind: 'busca dentro do site', setup: site('https://en.wikipedia.org/wiki/Main_Page'), text: 'pesquisa Ada Lovelace na wikipedia', check: url('Ada_Lovelace') },
  { kind: 'clicar link na página', setup: site('https://en.wikipedia.org/wiki/Alan_Turing'), text: 'clica no link Bletchley Park', check: url('Bletchley_Park') },
  { kind: 'voltar no navegador', setup: [...site('https://en.wikipedia.org/wiki/Alan_Turing'), ...navigate('https://en.wikipedia.org/wiki/Enigma_machine')], text: 'volta pra página anterior', check: url('Alan_Turing') },
  { kind: 'atalho: nova aba', setup: site('https://en.wikipedia.org/wiki/Alan_Turing'), text: 'abre uma nova aba', check: (v) => !/wikipedia/i.test(v.url) && /new tab|nova aba|nova guia/i.test(v.window) },
  { kind: 'rolar página', setup: site('https://en.wikipedia.org/wiki/Alan_Turing'), text: 'rola a página pra baixo', check: 'changed' },
  { kind: 'barra lateral do Finder', setup: finder(project), text: 'clica em Documents na barra lateral', check: title('Finder', 'Documents') },
  { kind: 'abrir item com duplo clique', setup: finder(project), text: 'abre a pasta Sources', check: title('Finder', 'Sources') },
  { kind: 'subir uma pasta', setup: finder(`${project}/Sources`), text: 'sobe uma pasta', check: title('Finder', 'cosmos-vision') },
  { kind: 'item de app nativo', setup: [{ do: 'open', url: 'x-apple.systempreferences:com.apple.Sound-Settings.extension' }, { do: 'wait', ms: 2500 }], text: 'clica em Bluetooth', check: (v) => v.front === 'System Settings' && /bluetooth/i.test(v.window), cleanup: [{ do: 'key', keys: 'cmd+q' }] },
  { kind: 'painel dos Ajustes', text: 'abre os ajustes de bateria', check: (v) => v.front === 'System Settings' && /battery|bateria/i.test(v.window), cleanup: [{ do: 'key', keys: 'cmd+q' }] }
];
