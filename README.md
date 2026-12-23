# Cosmos Vision

Controle o Mac falando em português. Você diz "abre uma nova aba" ou "clica em Bluetooth" e o Claude faz.

O app lê a tela como texto, pela árvore de acessibilidade do macOS, e manda também a imagem da janela ao Claude. A transcrição da voz roda no próprio Mac.

## Instalar

Você precisa de:

- Mac com Apple Silicon (M1 ou mais novo) e macOS 14 ou mais novo
- [Claude Code](https://claude.com/claude-code) instalado e com login na sua assinatura

Cole no Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/esquyna360/cosmos-vision/main/install.sh | bash
```

O comando baixa a última versão pronta, confere o checksum, instala em `~/cosmos-vision` e abre o app. Se faltar o Node, baixa uma cópia só para essa pasta. Não usa `sudo` e não precisa de Xcode nem de chave de API.

Na primeira vez:

1. Em Ajustes > Privacidade e Segurança, libere **Acessibilidade** e **Gravação de Tela** para o Cosmos Vision. Se ele não aparecer na lista, use o `+` e escolha `~/cosmos-vision/build/Cosmos Vision.app`.
2. Feche o app pelo menu (Sair) e abra de novo.
3. Aperte **⌃⌥Espaço** e fale. O Mac pede Microfone e Reconhecimento de Fala, e o app baixa o modelo de voz (~600 MB).

Para atualizar, rode o mesmo comando. Quando o app muda, o macOS pode pedir as permissões de novo.

Para remover, feche o app e apague `~/cosmos-vision`, `~/Library/Application Support/Cosmos Vision` e `~/Library/Logs/CosmosVision`. O modelo de voz fica em `~/Library/Application Support/FluidAudio`.

## Como funciona

```
sua voz → transcrição no Mac → Claude (vê o texto e a imagem da janela) → cliques e teclas no Mac
```

1. O app ouve e transcreve no próprio Mac, com o modelo Parakeet.
2. Quando a frase termina, ele lê a janela da frente: a lista de botões, campos e textos que o macOS oferece para acessibilidade, e uma imagem dela.
3. Isso vai para o Claude pelo comando `claude`, com a sua assinatura. As sessões já ficam abertas, para não perder tempo a cada pedido.
4. O Claude responde com uma lista de ações, e o app executa cada uma assim que ela chega.
5. Se o pedido precisar de mais passos, ele olha a tela de novo e continua.

São dois processos: o app (Swift), que ouve e age, e o "cérebro" (Node), que conversa com o Claude. O app abre e fecha o cérebro sozinho.

## Usar

- **⌃⌥Espaço** ou clique no ícone: liga e desliga o microfone. Ele nunca liga sozinho.
- **Esc duas vezes**: para tudo o que estiver sendo feito.
- **Botão direito no ícone**: menu com modelo, esforço, modo de escuta, microfone e aparência.

O padrão é o Sonnet 5.6 em esforço `low`. O uso conta no limite da sua assinatura.

Para o assistente saber preferências suas (arranjo das janelas, perfis do navegador), escreva em `voice/pessoal.md`. O arquivo fica só no seu Mac.

## Segurança e privacidade

Leia antes de instalar. Este app controla o Mac inteiro em seu nome.

**O que sai do Mac**

- Vão para o Claude, pela sua conta: o pedido, o texto da janela da frente e a imagem dela. Não deixe na frente uma janela que você não quer enviar.
- O áudio é transcrito no próprio Mac. Exceção: se o macOS não tiver reconhecimento de fala local em português, o motor da Apple, usado para achar o fim da frase, pode mandar o áudio para os servidores da Apple.
- O projeto não tem servidor próprio, telemetria nem chave de API. Os downloads vêm do GitHub, do npm, do nodejs.org (se faltar o Node) e do Hugging Face (modelo de voz).

**O que fica gravado no Mac**

- `~/Library/Logs/CosmosVision/brain.log`: seus pedidos e as respostas, em texto. Pode apagar quando quiser.
- `~/Library/Application Support/Cosmos Vision/last-utterance.wav`: a última frase gravada.

**Riscos**

- O Claude é instruído a não enviar, comprar nem apagar nada sem um pedido explícito, e a nunca digitar senhas. Isso é uma instrução ao modelo, não uma trava. Acompanhe o que ele faz.
- Um texto malicioso na tela (um site, um e-mail) pode tentar enganar o modelo.
- O app recebe comandos por um socket local que só o seu usuário acessa. Qualquer programa rodando com o seu usuário pode usá-lo para ler a tela e controlar o Mac enquanto o app estiver aberto.
- O cérebro roda o `claude` com `--dangerously-skip-permissions`, para não pedir confirmação a cada passo. As ferramentas do Claude Code (terminal, arquivos) ficam desligadas: ele só tem as ferramentas `desktop_*` daqui.
- O app da Release não é notarizado pela Apple. Se preferir, leia o código e compile.

**Como parar:** Esc duas vezes para o que está sendo feito. **Pausar agente**, no menu, recusa toda ação. **Sair** encerra tudo.

Campos de senha aparecem como `[oculto]` no texto lido da tela. A imagem da janela vai como está.

Achou uma falha de segurança? Use *Security > Report a vulnerability* neste repositório, sem abrir issue pública.

## Usar no Claude Code

```bash
claude mcp add -s user cosmos-vision -- node ~/cosmos-vision/mcp/server.js
```

## Problemas

- **Ouve, mas não faz nada:** veja `~/Library/Logs/CosmosVision/brain.log` e confira o login com `claude auth status`.
- **`curl` diz 404:** ainda não há versão publicada, ou o repositório está privado. Com acesso ao código, clone e rode `./install.sh`, que compila.
- **Não clica nem digita:** falta Acessibilidade. O menu do app mostra o que está faltando.

# Desenvolvimento

## Partes

- `Sources/CosmosVision`: app de barra de menu em Swift.
  - `Accessibility.swift`: lê a árvore (AXUIElement), deduplica, filtra o que está visível e numera os elementos como `eN`. Campos de senha saem como `[oculto]`. Em apps Chromium e Electron, liga a árvore da página com `AXManualAccessibility` / `AXEnhancedUserInterface`.
  - `Capture.swift`: captura da janela com ScreenCaptureKit e OCR local com Vision (pt-BR, en, es). Cada trecho vira `oN`, com coordenada de tela.
  - `Input.swift`: mouse e teclado por CGEvent.
  - `Agent.swift`: comandos `status`, `apps`, `read`, `find`, `ocr`, `screenshot`, `act`, `look` (árvore + abas + janelas + imagem numa leitura só) e `settle` (espera a tela mudar e parar).
  - `FloatingIcon.swift`: aparência padrão (`panel: icone`). Ícone de 38 px preso à borda esquerda, direita ou de baixo, com um balão curto ao lado. Clique liga ou desliga o microfone, botão direito abre o menu, arrastar muda de borda e passar o mouse mostra o último texto. `panel: completo` traz de volta o painel grande com borda na tela (`Overlay.swift`).
  - `Server.swift`: socket Unix em `~/Library/Application Support/Cosmos Vision/agent.sock` (0600), JSON por linha.
- `mcp/server.js`: servidor MCP que expõe os comandos como ferramentas (`desktop_read`, `desktop_act`…).
- `core/elements.mjs`: transforma a árvore em lista de elementos e escolhe os mais parecidos com o pedido.
- `mcp/cli.mjs`: chamada direta pelo terminal, para testes.
- `bench/bench.mjs`: mede leitura por árvore, OCR e screenshot app a app.

- `core/planner.mjs`: planejador. Manda árvore, abas e imagem da janela ao Claude e executa cada ação assim que ela chega na resposta.
- `core/models.mjs`: modelo e esforço padrão (Sonnet 5.6, `low`) e os argumentos das sessões `claude -p`, que ficam abertas e sem hooks, plugins nem settings do usuário.
- `Parakeet.swift`: transcrição local (Parakeet Ultra pelo FluidAudio, no Neural Engine). O texto ao vivo mostra só as palavras confirmadas por duas leituras seguidas; o motor da Apple decide o fim da frase e serve de reserva. `node mcp/cli.mjs replay '{"path":"x.wav"}'` passa uma gravação pelo mesmo caminho, com o microfone desligado e sem acionar o cérebro.
- `voice/brain.mjs`: cérebro de voz, que recebe cada frase, pergunta ao Claude o que fazer e manda o app executar, com log em `~/Library/Logs/CosmosVision/brain.log`. O app sobe, reabre se cair e encerra (`Brain.swift`); não rode `npm run voice` com o app aberto.
- `Halt.swift`: Esc duas vezes (até 450 ms) para tudo: ação em andamento, fila, planejador e cérebro de voz. Um agente externo tem a próxima ação recusada com aviso. `node mcp/cli.mjs halt` faz o mesmo.
- Microfone: só liga pela mão do usuário (⌃⌥Espaço, clique no ícone ou menu). `listening: true` e `listen` pelo socket são recusados; desligar é aceito.

## Compilar

Precisa do Xcode 26 ou das Command Line Tools com Swift 6.2.

```bash
git clone https://github.com/esquyna360/cosmos-vision.git
cd cosmos-vision
./install.sh                # dentro do clone, compila em vez de baixar
node mcp/cli.mjs read '{"app":"Notes"}'
npm run bench -- "Finder,Safari,Terminal" --launch
```

Para publicar uma versão, crie uma tag `vX.Y.Z`. O GitHub Actions compila (`scripts/package-app.sh`) e cria a Release que o instalador baixa.

Se houver um certificado "Apple Development" no Keychain (ou `COSMOS_VISION_SIGN_IDENTITY`), o build assina com ele e as permissões continuam valendo depois de recompilar.
