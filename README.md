<img src="docs/assets/icon.png" width="112" alt="Tandem's icon: a white parachute on a blue cloud">

# Tandem

Talk or type, and Tandem works your Mac with you: it looks at the screen, clicks, scrolls and types while you watch. Press Esc to stop it.

![Tandem's website, with the bar at work under the words "Tell your Mac what to do"](docs/assets/preview.jpg)

## Download

**[Download Tandem for Mac](https://github.com/spoonancer/tandem/releases/latest/download/Tandem.dmg)**. It needs a Mac with Apple silicon and macOS 15 or later.

1. Open the download and drag Tandem to Applications.
2. Open Tandem. macOS says it can't check it, because the app isn't registered with Apple. Click **Done**.
3. In System Settings, open **Privacy & Security**, scroll down and click **Open Anyway**.

You only do this once. Tandem then checks GitHub for a new version once a day and installs it while it's hidden and idle. It accepts only versions signed with the same certificate as the one you have. You can turn this off in Settings.

To use Claude, you also need [Claude Code](https://claude.com/product/claude-code) or the Claude desktop app with its Code tab set up. To use ChatGPT, you need the ChatGPT app.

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
| Claude | Signs in through Claude Code | Your Claude plan's limits |
| ChatGPT | Signs in through Codex, from the installed ChatGPT app | Your ChatGPT plan's limits |
| Ollama, LM Studio, your own server | OpenAI-style chat address | Nothing |
| Gemini, OpenRouter, Grok, Mistral, Groq | API key, kept in the keychain | Billed per use |

Claude Code and Codex run with a clean environment and their own settings folder, so API keys set elsewhere on this Mac aren't used. By default, Tandem also refuses to start work if either reports an account that isn't a plan.

Claude Code's other ways to sign in work too, if you want them. Turn on **Allow accounts billed per use** in Settings to use a Claude Console account, your own API key or a cloud provider. It's off by default, because each request then costs money.

**Local models** must be able to see pictures and use tools. Settings marks the ones that can't, where the server says so. Give the model a context length of at least 16K; Ollama's default can be smaller, and it silently drops what doesn't fit:

```sh
OLLAMA_CONTEXT_LENGTH=16384 ollama serve
```

Some models give click positions in pixels and others from 0 to 1000. Tandem guesses from the model's name. If clicks land in the wrong place, change **Click positions** in Settings.

## Speech

Apple's recognizer works right away. Settings can also download Parakeet v3 (about 500 MB, 25 European languages) or Whisper Large v3 Turbo (about 630 MB, most languages). Both come from Hugging Face and then run entirely on this Mac. Until a chosen model is downloaded, Tandem uses Apple's.

## The bar

In voice mode, Tandem is just its icon, glowing as you speak. When you pause, it gets to work and writes its answer under the icon. Then it listens again, so you can keep talking without clicking anything. To end voice mode, click the icon, press Esc or say "stop". Say "stop listening" or "pause listening" to end it and hide Tandem too. It also ends after three minutes without a word. While it's on, Tandem treats any speech it hears as a request, including other people's.

"Pause listening" is your own phrase: change it under **Stop when I say** in Settings, or clear it to turn it off. "Stop listening" always works, and is easier for speech recognizers to hear. It works when it's all you say, so "what does pause listening do?" is still a request. If you put it another way, the AI can end voice mode for you.

In voice mode, Tandem keeps listening while it works:

| Say | What happens |
| --- | --- |
| "Stop" | It drops the task, and anything waiting. |
| "Stop listening" | The microphone goes off, and the task finishes. |
| "Tandem, no, the other tab" | It pauses, then carries on with your correction. |
| "Tandem, then open my calendar" | That waits, and runs next. "Next", "after that" and "when you're done" work too. |

**Videos and music.** While your Mac plays sound out loud, Tandem ignores anything that doesn't start with "Tandem", so a video can't give it orders. Say the name and the request together: "Tandem, open my calendar". The stops still work. To know that something is playing, Tandem measures how loud your Mac's sound is. It doesn't record it. Sound from a TV or another device can't be told apart this way.

It does one task at a time. Only the two stops work without "Tandem", so other voices can't steer it; you can drop the name in Settings. If Tandem asks you to approve something, that still takes a click. It ignores the microphone while reading a reply aloud. Esc stops everything, as always.

To start voice mode without a click, turn on **Start when I say "Tandem"** in Settings. Say "Tandem" and then your request, or both in one breath: "Tandem, open my calendar". It's off by default because the microphone has to stay on to hear you, and macOS shows its orange dot the whole time. What it hears is turned into text on your Mac and is dropped unless it starts with "Tandem".

After a task, the reply stays up long enough to read, then the bar shrinks to its icon. Point at it to keep it open. Click the icon to open it again, or drag it anywhere. Problems and questions stay up. Clicking the icon in the bar shrinks it right away. While Tandem is up, as the bar or just its icon, its menu bar and Dock icons turn into a V. Clicking either one hides it, and clicking again brings it back the way you left it; right-click the menu bar icon for Settings and Quit.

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

## Making a release

`release.sh` builds the download and explains how to publish it. Copies you build with `build.sh` don't update themselves.

## License

Tandem's own code is under the [MIT License](LICENSE). That doesn't cover Claude Code, which belongs to Anthropic. It isn't in this repository; the build copies it from your Mac. An app made with `build.sh` contains it, so read Anthropic's terms before giving that one to other people. The download doesn't contain it. Licenses of the libraries inside are in `Licenses.txt` in the app.

Tandem is an independent project, not made or endorsed by Anthropic or OpenAI.
