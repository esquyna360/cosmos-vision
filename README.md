# Cosmos Vision

Control your Mac by talking to Claude, in English, Portuguese or Spanish. Say "open a new tab" or "click on Bluetooth" and it happens, usually in one or two seconds.

It runs on your Claude subscription. There is no API key and no server of ours.

## Install

You need a Mac with Apple Silicon (M1 or newer), macOS 14 or newer, and [Claude Code](https://claude.com/claude-code) logged in to your subscription.

### Let Claude do it

Open Claude Code and paste:

```text
Install Cosmos Vision on this Mac and set it up for me: https://github.com/esquyna360/cosmos-vision
Read its README.md and AGENTS.md first and tell me what it will be able to see and do.
If I agree, follow AGENTS.md until "doctor" says it is ready. Do everything you can yourself
and tell me exactly what to click when macOS needs me. Then ask me about my preferences.
```

### Or do it yourself

```bash
curl -fsSL https://raw.githubusercontent.com/esquyna360/cosmos-vision/main/install.sh | bash
```

It downloads the latest release, checks its checksum, installs to `~/cosmos-vision` and walks you through the permissions. It doesn't use `sudo`. If Node is missing, it downloads a private copy into that folder.

macOS asks for three permissions, and only you can grant them: **Accessibility** (click and type), **Screen Recording** (see the window) and **Microphone**. The first time, it also downloads the voice model (~600 MB).

To update, run the same command. macOS may ask for the permissions again.

## Use

- **Control + Option + Space**, or click the icon: turns the microphone on and off. It never turns on by itself.
- **Esc twice**: stops everything it is doing.
- **Right-click the icon**: language, model, listening mode, microphone, appearance.

You can also change settings by asking: "use the large panel", "speak Spanish".

To teach it your habits (what you call each app, how you arrange windows), write them in `voice/pessoal.md`. That file stays on your Mac.

## How it works

```text
your voice → transcribed on the Mac → Claude sees the window → clicks and keys on the Mac
```

1. The app listens and transcribes on your Mac with the Parakeet model, which recognizes the language by itself.
2. When you finish a sentence, it reads the front window: the buttons, fields and text macOS exposes for accessibility, plus an image of the window.
3. That goes to Claude through the `claude` command, on your subscription. The default is Sonnet 5.6 at `low` effort.
4. Claude answers with a list of actions, and the app runs each one as soon as it arrives.
5. If more steps are needed, it looks at the screen again and continues.

There are two processes: the app (Swift) listens and acts, and the "brain" (Node) talks to Claude. The app starts and stops the brain.

## Security and privacy

Read this before installing. This app controls your whole Mac on your behalf.

**What leaves your Mac**

- To Claude, through your account: your request, the text of the front window and an image of it. Don't leave in front a window you don't want to send.
- Audio is transcribed on the Mac. Only if the Parakeet model fails to load, Apple's speech recognition takes over, and it may send audio to Apple if your Mac has no local recognition for your language.
- There is no telemetry. Downloads come from GitHub, npm, Hugging Face (voice model) and nodejs.org (if Node is missing).

**What is stored on your Mac**

- `~/Library/Logs/CosmosVision/brain.log`: your requests and the answers, as text.
- `~/Library/Application Support/Cosmos Vision/last-utterance.wav`: the last recorded sentence.

**Risks**

- Claude is told not to send, buy or delete anything without an explicit request, and never to type passwords. That is an instruction to the model, not a lock. Watch what it does.
- Malicious text on the screen (a website, an e-mail) can try to trick the model.
- The app takes commands through a local socket that only your user can open. Any program running as your user can use it to read the screen and control the Mac while the app is open.
- The brain runs `claude` with `--dangerously-skip-permissions`, so it doesn't ask before each step. Claude Code's own tools (terminal, files) are off; it only has the `desktop_*` tools from this project.
- The released app is not notarized by Apple. If you prefer, read the code and compile it.

Password fields show as `[oculto]` (hidden) in the text it reads. The window image is sent as it is.

Found a security problem? Use *Security > Report a vulnerability* in this repository instead of a public issue.

## Problems

Paste into Claude Code: `Fix my Cosmos Vision in ~/cosmos-vision, following its AGENTS.md`. Or run the check yourself:

```bash
cd ~/cosmos-vision && node mcp/cli.mjs doctor
```

## Uninstall

Ask Claude Code to uninstall it following `~/cosmos-vision/AGENTS.md`, or run the commands in its [Uninstall](AGENTS.md#uninstall) section.

## Develop

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
