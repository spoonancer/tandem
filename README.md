<img src="docs/assets/icon.png" width="112" alt="Tandem's icon: a white parachute on a blue cloud">

# Tandem

Talk or type, and Tandem works your Mac with you: it looks at the screen, clicks, scrolls and types while you watch. Press Esc to stop it.

![Tandem's website, with the bar at work under the words "Tell your Mac what to do"](docs/assets/preview.jpg)

## Build

```sh
git clone https://github.com/spoonancer/tandem.git
cd tandem
./build.sh
open dist/Tandem.app
```

This makes `dist/Tandem.app`. It needs macOS 15 or later and Apple's Command Line Tools; Xcode isn't required. The build includes an unmodified copy of Claude Code, taken from the Claude desktop app if it's installed. Set `CLAUDE_CODE=/path/to/claude.app` to use another copy.

macOS ties permissions to an app's signature. The build signs with a certificate named "Tandem Local Signing" if your keychain has one, so permissions survive rebuilds. Without it, each rebuild asks again. Set `SIGN_ID` to use a different identity.

## First run

1. Choose an AI in Settings and sign in, or pick a local model.
2. Turn on Screen Recording and Accessibility. Microphone is optional.
3. Press ⌃⌥Space, or click Tandem in the Dock or menu bar.

## Choosing an AI

| | How it connects | What it costs |
|---|---|---|
| Claude | Signs in through the included Claude Code | Your Claude plan's limits |
| ChatGPT | Signs in through Codex, from the installed ChatGPT app | Your ChatGPT plan's limits |
| Ollama, LM Studio, your own server | OpenAI-style chat address | Nothing |
| Gemini, OpenRouter, Grok, Mistral, Groq | API key, kept in the keychain | Billed per use |

Claude Code and Codex run with a clean environment and their own settings folder, so API keys set elsewhere on this Mac are never used. Tandem also refuses to start work if either reports an account that isn't a plan.

**Local models** must be able to see pictures and use tools. Settings marks the ones that can't, where the server says so. Give the model a context length of at least 16K; Ollama's default can be smaller, and it silently drops what doesn't fit:

```sh
OLLAMA_CONTEXT_LENGTH=16384 ollama serve
```

Some models give click positions in pixels and others from 0 to 1000. Tandem guesses from the model's name. If clicks land in the wrong place, change **Click positions** in Settings.

## Speech

Apple's recognizer works right away. Settings can also download Parakeet v3 (about 500 MB, 25 European languages) or Whisper Large v3 Turbo (about 630 MB, most languages). Both come from Hugging Face and then run entirely on this Mac. Until a chosen model is downloaded, Tandem uses Apple's.

## The bar

While you speak, Tandem is just its icon, glowing with your voice. Click it when you're finished, or just stop talking.

After a task, the reply stays up long enough to read, then the bar shrinks to its icon. Point at it to keep it open. Click the icon to open it again, or drag it anywhere. Problems and questions stay up. Clicking the icon in the bar shrinks it right away. Clicking Tandem in the menu bar or Dock hides or shows it, and the Dock icon turns into a V while the chat is open; right-click the menu bar icon for Settings and Quit.

## Safety

- It asks before sending, buying, deleting and similar steps, and checks the button again after you say yes. Password fields and a few system areas are off limits.
- Claude Code gets only Tandem's five tools: no terminal, files or web. Codex also runs in a read-only sandbox.
- Pictures of your whole screen go to the AI you chose while it works. Speech is turned into text on this Mac.
- Local addresses may be unencrypted only on this Mac or a private network.

These checks reduce mistakes; they don't rule them out. Text on the screen can try to mislead a model, so keep an eye on it.

## Website

The site is at [tandem.mrgray.online](https://tandem.mrgray.online). It is plain HTML, CSS and JavaScript in `docs/`, with nothing to build. To see it locally, run `python3 -m http.server -d docs` and open http://localhost:8000.

## Tests

```sh
swift test
```

The tests for Claude Code and Codex run the real programs against a pretend server on this Mac, using no account:

```sh
TANDEM_CLAUDE=/path/to/claude TANDEM_CODEX=/path/to/codex TANDEM_HELPER=/path/to/Tandem TANDEM_PICTURE=/path/to/screenshot.jpg swift test
```

## License

Tandem's own code is under the [MIT License](LICENSE). That doesn't cover Claude Code, which belongs to Anthropic. It isn't in this repository; the build copies it from your Mac. A finished build contains it, so read Anthropic's terms before giving the app to other people.

Tandem is an independent project, not made or endorsed by Anthropic or OpenAI.
