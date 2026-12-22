# Utter

Hold a key, talk, let go. Your words show up, cleaned up, in whatever app you're typing in.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="site/assets/screenshot-dark.png">
  <img alt="Utter's home window: a week of dictation stats and the sentences you've said, each noting which AI cleaned it up" src="site/assets/screenshot.png">
</picture>

Utter turns speech into text on your Mac for free, using Apple's on-device speech model. The cleanup step (removing "um", fixing self-corrections, matching the tone of the app you're in) runs on AI you already pay for. Utter looks for the Claude Code, Codex and Antigravity (Gemini) command-line tools on your Mac and uses whichever one is signed in. You don't need a new account, a key or a card.

It's a native menu bar app plus a `utter` command for the terminal.

## Install

Requires macOS 26 or later on Apple silicon.

```bash
curl -fsSL https://utter.entrypointlabs.xyz/install.sh | sh
```

This puts Utter in `~/Applications`, links the `utter` command into `~/.local/bin` and opens the app. Run it again to update. You can also download `Utter.zip` from the [latest release](https://github.com/Gift-Stack/utter/releases/latest). Utter isn't notarized yet, so the first time you open a downloaded copy, macOS asks you to allow it in System Settings > Privacy & Security.

To build it yourself instead (needs Xcode's command-line tools):

```bash
scripts/bundle.sh
```

This builds a release copy, signs it with your Apple Development certificate (or ad hoc if you don't have one), installs it to `~/Applications/Utter.app`, and links the CLI to `~/.local/bin/utter`. Use `scripts/bundle.sh --no-install` to build `build/Utter.app` without installing it, or `scripts/bundle.sh --release` to build the public download, `build/Utter.zip`, signed ad hoc.

On first launch Utter opens a short setup page that asks for:

1. **Microphone**, so it can hear you. Audio stays on your Mac.
2. **Accessibility**, so it can see the dictation key and paste into other apps. Turn Utter on in the list that opens.
3. **Your dictation key.** fn by default. Click **Change key** and press the key or keys you want: right ⌥ on its own, a combo like ⌃⌥, or a key with a modifier like ⌥ Space. Pick something other than fn if another dictation app (Wispr Flow, Willow Voice, superwhisper) already listens to it; setup warns you when one is running. If you keep fn, set System Settings > Keyboard > "Press 🌐 key to" to "Do Nothing" so macOS's own dictation or emoji picker doesn't open as well.

## Using it

| Do this | To |
|---|---|
| Hold **fn**, talk, let go | Dictate into the focused text box |
| Double-tap **fn**, or press **fn + Space** | Keep listening hands-free; press fn again to stop |
| **Esc** while listening | Cancel (Undo shows for 8 seconds) |
| Hold **fn + Control** | Command Mode: say what to do with the selected text, or ask a question |
| **⌥1** / **⌥2** | Polish the selected text / turn it into a clear prompt for an AI |
| **⌃⌘V** / **⌃⌘C** | Paste / copy your last dictation |
| End with "press enter" | Type the text and press Return (turn it on in Settings) |

If no text box has focus, the text is shown in a card with a Copy button instead of being lost. When you fix a word Utter got wrong, it notices the edit and adds the word to your dictionary.

Speak more than one language? Add the others under Settings, **Other languages**: each dictation is heard in all of them and typed in the one you used. **Whisper mode** boosts soft speech, for when you can't talk at full volume.

The table uses fn; it works the same with whatever key you picked. To change the key later, open Settings, click **Change key** and press the new one. Keys that would type text on their own, like a letter or Space, are refused.

## Which AI cleans your text

Utter checks these in order and uses the first one that's ready. You can also pick one yourself on the AI cleanup page.

| Provider | What it uses | How to get it ready |
|---|---|---|
| Claude Code | Your Claude subscription | Click Sign in on the AI cleanup page, or run `utter signin claudeCode` |
| Codex | Your ChatGPT subscription | Click Sign in on the AI cleanup page, or run `utter signin codex` |
| Antigravity (Gemini) | Your Google AI plan, running Gemini models | Install the Antigravity CLI (`brew install --cask antigravity-cli`), then click Sign in or run `utter signin antigravity` |
| Groq, Anthropic, OpenAI, Gemini, OpenRouter APIs | An API key | Paste it on the AI cleanup page, or export `GROQ_API_KEY` and friends in your shell profile |
| Gemini CLI | A Gemini API key | Google stopped Gemini CLI for personal accounts, so it needs `GEMINI_API_KEY`. Its row is hidden once Antigravity works |
| Ollama, LM Studio | Models on your Mac | Start the app and pull a model |
| Apple Intelligence | The model built into macOS | Turn on Apple Intelligence in System Settings |

Utter runs the official command-line tools with your own sign-in. It never reads their stored tokens. Keys you paste are kept in your login keychain. If the AI doesn't answer in time, Utter falls back to its built-in rules (dictionary, snippets, filler removal) and tells you.

## Terminal

```bash
utter doctor
```

checks the microphone, the speech model and every provider. Everything else:

```
utter listen            Dictate from this terminal (space to start and stop, result is copied)
utter providers         List detected AI providers
utter signin [provider] Sign in to Claude Code, Codex or Antigravity with their own CLI, once
utter test [provider]   Time a sample cleanup through a provider
utter clean [text]      Clean up text (or stdin) like a dictation: --app Slack --level medium
utter transcribe FILE   Transcribe an audio file on-device (--clean to also clean it up)
utter history [-n 20]   Show recent dictations (--json for machine output)
utter dict              Personal dictionary: add WORD [--for MISHEARD], remove WORD
utter snippet           Snippets: add TRIGGER EXPANSION, remove TRIGGER
utter config            Show settings; set KEY VALUE (provider, cleanup, trigger, language, languages, whisper...)
utter open              Open the menu bar app
```

`utter listen` works without the app and without Accessibility access: it copies the result to the clipboard.

## Where things live

Settings, history, dictionary and snippets are plain JSON in `~/Library/Application Support/Utter`. Set `UTTER_HOME` to use another folder. The app and the CLI share it, and each picks up changes the other makes.

## Development

```bash
swift build
swift test
```

The website, including `install.sh`, is in `site/`.

`Sources/UtterCore` holds everything that isn't UI: audio, transcription, providers, cleanup rules, storage. `Sources/UtterApp` is the menu bar app and `Sources/utter` is the CLI. To check the interface without granting permissions, render every screen to PNG:

```bash
UTTER_HOME=/tmp/utter-demo .build/debug/UtterApp --snapshot /tmp/utter-shots
```

To run one real dictation end to end (key press, speech, cleanup, paste) without speaking, quit Utter, put a text editor in front and run:

```bash
say -o /tmp/sample.wav --data-format=LEI16@16000 "um so lets meet at three on Thursday, no wait, Friday"
open -a TextEdit /tmp/empty.txt
open -n -W --env UTTER_HOME=/tmp/utter-selftest --stdout /tmp/selftest.json ~/Applications/Utter.app --args --self-test /tmp/sample.wav --expect-app com.apple.TextEdit --trigger rightOption
```

It presses the key through the same event tap your keyboard uses, plays the file in place of the microphone, and writes what it heard, what it typed and how long that took to `/tmp/selftest.json`. It stops without pressing anything if the app in front isn't the one named. To check only the microphone, `open -n -W --stdout /tmp/mic.json ~/Applications/Utter.app --args --mic-check` opens it for 1.5 s and reports what arrived; nothing is kept. Launch it with `open`, as above: started straight from a terminal, macOS would check the terminal's permissions instead of Utter's.
