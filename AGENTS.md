# Guide for Claude (and other coding agents)

Someone asked you to install, set up, fix or change Cosmos Vision. Talk to them in their language. Do everything you can yourself and ask them only for what macOS requires a person to do.

## Install and set up

1. Tell the user in two or three sentences what this is: an app that sees the screen and controls the mouse and keyboard through their Claude subscription. The text and an image of the front window go to Claude; audio stays on the Mac. The README section "Security and privacy" has the details. Go on if they agree.
2. Install. No `sudo`, Xcode or API key needed:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/esquyna360/cosmos-vision/main/install.sh | bash
   ```
   If you are inside a clone, run `./install.sh` instead; it compiles the app.
   The app goes to `~/cosmos-vision`. Run the next commands from that folder (or from the clone).
3. Run the setup. It opens each System Settings pane, waits for the user and restarts the app when needed:
   ```bash
   node mcp/cli.mjs setup --wait 100
   ```
   If `node` is not found, use `.runtime/node/bin/node`.
   - Before you run it, tell the user what will appear: **Accessibility** and **Screen Recording** are switches in System Settings, **Microphone** is a dialog. macOS does not let any program turn these on, so do not try to click them or edit the permissions database.
   - Exit code 2 means it is still waiting. Tell the user the one thing that is missing and run the same command again. It continues from where it stopped.
   - The voice model (~600 MB) downloads in the background while the user grants the permissions.
4. Ask whether they want Claude Code to control the Mac too. If yes: `node mcp/cli.mjs setup --tools`. It takes effect in new Claude Code sessions.
5. Ask about preferences and apply them (next section).
6. Check with `node mcp/cli.mjs doctor`. Done means `"ready": true`. Then ask the user to press **Control + Option + Space** and say something harmless, such as "which app is open?".

## Settings

```bash
node mcp/cli.mjs config                                  # read
node mcp/cli.mjs config '{"set":{"language":"es"}}'      # change
```

| Key | Values | Meaning |
|---|---|---|
| `language` | `auto`, `pt`, `en`, `es` | Language of the interface. `auto` follows the Mac. Speech in the three languages is always understood. |
| `model` | `auto`, `haiku`, `sonnet`, `opus` | Default `sonnet` |
| `effort` | `low`, `medium`, `high` | Default `low`, the fastest |
| `voice_mode` | `continuo`, `palavra`, `segurar` | Always listening while the mic is on; only sentences starting with "Cosmos"; only while the shortcut is held |
| `silence_ms` | 500 to 2500 | Pause that ends a sentence. Raise it if sentences are cut |
| `microphone` | part of the name, or `default` | Which microphone to use |
| `panel` | `icone`, `completo` | Small floating icon, or the large panel |
| `effects` | `true`, `false` | Cursor and target drawn on the screen |

Free-form preferences (what the user calls each app, window layout, browser profiles) go in `voice/pessoal.md`. Git ignores it. Restart the app after editing it.

You cannot turn the microphone on. Only the user can, with the shortcut, the icon or the menu. This is on purpose.

## Fix

`node mcp/cli.mjs doctor` gives a `fix` for each failed check.

| Symptom | What to do |
|---|---|
| A permission looks on in System Settings but doctor says `missing` | Common after an update, because the app's signature changed. Run `node mcp/cli.mjs setup --ask-again` and have the user turn it on again |
| Cosmos Vision is not in the permission list | Press **+** in that pane and choose `build/Cosmos Vision.app` in the install folder. Command + Shift + G lets the user paste the path |
| It hears but does nothing | Read the end of `~/Library/Logs/CosmosVision/brain.log`; check `claude auth status` |
| Sentences are cut | Raise `silence_ms` |
| It hears nothing | Check `microphone` in the settings and that the icon shows it is listening |

## Uninstall

Only when the user asks. Show them the list first.

```bash
pkill -x CosmosVision
claude mcp remove -s user cosmos-vision
for s in Accessibility ScreenCapture Microphone SpeechRecognition; do tccutil reset $s local.deskagent; done
defaults delete local.deskagent
rm -rf ~/cosmos-vision ~/Library/Logs/CosmosVision "$HOME/Library/Application Support/Cosmos Vision"
```

The voice model is in `~/Library/Application Support/FluidAudio`. Other apps may use that folder, so remove only `Models/parakeet*` and only if the user wants the space back.

## Change the code

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). Never commit `voice/pessoal.md`, logs, recordings or keys. Do not run `voice/brain.mjs` by hand while the app is open.
