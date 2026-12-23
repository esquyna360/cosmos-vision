const actionable = new Set(['button', 'link', 'tab', 'row', 'cell', 'menuitem', 'menubaritem', 'checkbox', 'radiobutton', 'popupbutton', 'menubutton', 'textfield', 'searchfield', 'textarea', 'combobox', 'disclosuretriangle', 'switch', 'slider', 'incrementor', 'image']);
const stopwords = new Set('a o as os de do da dos das em no na nos nas um uma uns umas e é pra para por com que me te se eu vc você abre abrir abra clica clicar clique vai ir mostra mostrar mostre aperta apertar entra entrar seleciona selecionar quero agora ali aqui lá esse essa este esta isso isto canal conversa aba botão botao'.split(' '));

export function normalize(text) {
  return String(text).toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
}

export function parseTree(tree) {
  const out = [];
  for (const line of String(tree).split('\n')) {
    const match = line.match(/^\s*\[(e\d+)\]\s+(\S+)(?:\s+"([^"]*)")?(?:\s+=\s+"([^"]*)")?/);
    if (!match) continue;
    const [, ref, role, label = '', value = ''] = match;
    if (!actionable.has(role)) continue;
    const name = (label || value).trim();
    if (!name || /desabilitado/.test(line)) continue;
    out.push({ ref, role, label: name.slice(0, 90) });
  }
  return out;
}

export function candidates(text, elements, limit = 60) {
  const words = normalize(text).split(' ').filter((word) => word.length > 1 && !stopwords.has(word));
  const scored = elements.map((element, order) => {
    const label = normalize(element.label);
    let score = 0;
    for (const word of words) {
      if (label.split(' ').includes(word)) score += 3;
      else if (label.includes(word)) score += 2;
      else if (word.length >= 4 && label.includes(word.slice(0, 4))) score += 1;
    }
    return { element, score, order };
  });
  const seen = new Set();
  const unique = scored.filter(({ element }) => {
    const key = normalize(element.label);
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
  const matched = unique.filter((item) => item.score > 0).sort((a, b) => b.score - a.score || a.order - b.order);
  const rest = unique.filter((item) => item.score === 0);
  return [...matched, ...rest].slice(0, limit).map((item) => item.element);
}
