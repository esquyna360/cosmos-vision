# Development

## Build

Needs Xcode 26 or the Command Line Tools with Swift 6.2.

```bash
git clone https://github.com/esquyna360/cosmos-vision.git
cd cosmos-vision
./install.sh     # inside a clone it compiles instead of downloading
```

If the Keychain has an "Apple Development" certificate (or `COSMOS_VISION_SIGN_IDENTITY` is set), the build signs with it and the permissions survive a rebuild. Without one, the signature is ad hoc and macOS asks again after each build.

To publish, push a tag `vX.Y.Z`. GitHub Actions runs `scripts/package-app.sh` and creates the Release the installer downloads.

## Parts

- `Sources/CosmosVision`: the menu bar app.
  - `Accessibility.swift`: reads the accessibility tree and numbers elements as `eN`.
  - `Capture.swift`: window capture and local OCR (`oN`).
  - `Input.swift`: mouse and keyboard events.
  - `Agent.swift`: the commands. `Server.swift`: the local socket (0600, one JSON per line).
  - `Voice.swift`, `Parakeet.swift`: listening. The live text shows only words confirmed by two readings in a row, and a sentence ends when the text stops changing. `ModernSpeech.swift` (Apple) and `Whisper.swift` are the fallback.
  - `VoiceDetector.swift`: tells speech from room noise (Silero), which starts and holds a sentence.
  - `SpokenLanguage.swift`: interface language and texts. `Setup.swift`: permission report.
  - `Halt.swift`: Esc twice. `Brain.swift`: starts, restarts and stops the brain.
  - `FloatingIcon.swift`, `Overlay.swift`: what appears on the screen.
- `voice/brain.mjs`: takes each sentence, asks Claude and tells the app what to do.
- `core/planner.mjs`: the fast path. Sends tree, tabs and image, and runs each action as it arrives. `core/models.mjs`: default model and session arguments.
- `mcp/server.js`: the `desktop_*` tools. `mcp/cli.mjs`: the same commands in the terminal. `mcp/setup.mjs`: `setup` and `doctor`.

The prompts are written in Portuguese and answer in the language of the request.

## Test

```bash
node mcp/cli.mjs read '{"app":"Notes"}'
node mcp/cli.mjs plan '{"text":"which app is open? just answer"}'
node mcp/cli.mjs replay '{"path":"/path/to/speech.wav"}'   # same path as the microphone, brain not involved
npm run bench -- "Finder,Safari,Terminal" --launch
```
