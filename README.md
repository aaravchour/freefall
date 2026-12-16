# Freefall

**Talk to your Mac and watch it work.** Freefall is an open-source macOS menu-bar app that listens for your voice and operates your computer in real time: it clicks, types, opens apps, plays games, fills in documents, and draws on your screen while you watch and steer.

It runs on Claude through the Anthropic API, using the computer-use toolset, with on-device speech recognition and a few tricks to keep it fast.

> Freefall is an independent open-source project. It is not affiliated with, endorsed by, or connected to OpenAI or any of its products.

## What it can do

- **Step by step or end to end.** "Press new game. Left. Down. Left." works, and so does "draft an email to Andrew about the launch and put a haiku in it."
- **Interrupt and steer.** Start talking and Freefall takes your new instruction into account. Say "stop" and it stops immediately.
- **Ignore chatter.** It's told that not everything said in the room is meant for it.
- **Draw on screen.** Labels, boxes, arrows and sketches appear on a transparent layer over your desktop.
- **Answers on screen, not out loud.** Replies stream word by word into a card under the status bar and fade once you've had time to read them. The status bar shows each action live: "Typing “youtube.com”", "Pressing ⌘T", "Clicking “Like”".
- **Ask before it acts on anything irreversible.** Sending, buying, paying, deleting and posting need your spoken "yes".

## Requirements

- macOS 14 Sonoma or later (Apple silicon or Intel)
- Xcode 16 or later (Swift 6 toolchain) to build
- A [Claude Console](https://platform.claude.com/) account. Connect it by signing in through your browser or with an API key; see [Connect to Claude](#connect-to-claude). Freefall uses Claude Haiku 5.5 by default, and usage is billed to your Console account. See [Costs](#costs).

## Install

```bash
git clone https://github.com/aaravchour/freefall.git
cd freefall
scripts/build-app.sh
open dist/Freefall.app
```

On first launch, a setup window walks you through each step one at a time and shows each one's status as you go:

1. **Accessibility**, so Freefall can click and type
2. **Screen Recording**, so it can see the screen. Freefall may need a restart to pick this up, and the window has a button for that.
3. **Microphone** and **Speech Recognition**, so it can hear you
4. **Connect to Claude**, with a browser sign-in or an API key. See [Connect to Claude](#connect-to-claude).

You can skip a step and come back to it later from the menu-bar icon (**Finish Setup…** or **Setup Guide…**). Freefall won't start a task without Accessibility and Screen Recording, and it opens setup instead.

> macOS ties permissions to the app's signature. `build-app.sh` signs with your Apple Development certificate when one is installed (any Apple ID set up in Xcode has one), so permissions stay granted across rebuilds. Without a certificate it signs ad hoc, and macOS will ask again after every rebuild. To pick a certificate yourself, set `SIGN_IDENTITY`.

## Connect to Claude

Choose one of these. Both bill your Claude Console account.

- **Sign in with your browser (no key to manage).** Install Anthropic's `ant` CLI, then choose **Sign In with Browser…** from the menu-bar icon. A Terminal window opens and runs `ant auth login`, and you approve the sign-in in your browser.
  ```bash
  brew install anthropics/tap/ant
  ```
  Freefall asks `ant` for a short-lived token whenever it needs one (`ant auth print-credentials --access-token`). It never reads ant's credential files itself. The sign-in lasts a few weeks. When it runs out, sign in again.
- **Paste an API key.** Create one at [platform.claude.com](https://platform.claude.com/), choose **Set API Key…**, and paste it. It's stored in your macOS Keychain.

If more than one is available, Freefall uses them in this order:
1. `ANTHROPIC_API_KEY` in the environment
2. a saved API key
3. the browser sign-in

To switch from a saved key to the browser sign-in, choose **Remove Saved API Key**.

> A Claude.ai or Claude Code subscription (Pro, Max) can't power Freefall. Anthropic doesn't allow third-party apps to use claude.ai sign-in or subscription limits. Max, Ultra and Team plans include monthly API credits, which you can link to a Console organization from claude.ai under Settings → Billing.

## Use

| | |
|---|---|
| **⌃⌥Space** | Start or pause listening |
| **⌃⌥Esc** | Kill switch: stop the current task immediately |
| Say **"stop"** | Stop the current task |
| Say **"yes"** / **"no"** | Answer a confirmation prompt |

A small status pill at the top of the screen shows what Freefall is doing and what it heard. Freefall lives in the menu bar and appears in the Dock only while its setup window is open. The menu-bar icon has:
- **Model**, **fast mode** and **effort** settings
- **New Conversation**
- your permission status, and **Setup Guide…**
- timing for the last request

**Model:** three choices, from fastest to most capable.

| Model | Thinking | Good for |
|---|---|---|
| **Haiku 5.5** (default) | off | Quick, step-by-step commands; lowest latency and cost |
| **Sonnet 5.5** | off between actions | Multi-step tasks that need more judgment |
| **Opus 5.5** | always on | The hardest tasks. Slower; fast mode is available here only. |

Switching models starts a new conversation.

Things to try:
- "Open Notes and write a shopping list for tacos."
- "Go to play2048.co and play the game yourself. Go as fast as you can."
- "Explain what's on my screen and label the important parts."
- "Open Photo Booth and put a label with my name above my head."

## How it works

```
mic ─▶ on-device speech-to-text ─▶ orchestrator ◀──▶ Claude (streaming)
                                     │   ▲
                screenshot + UI tree ┘   └─ clicks, keys, overlay drawing, speech
```

1. Your speech is transcribed **on your Mac** (Apple's Speech framework, on-device mode).
2. As soon as your words stop changing for 0.4 s, Freefall sends them and a screenshot to Claude, while you may still be finishing. The actions wait until you've actually stopped talking (1.2 s of silence) and run then if your final words match; if you kept going, the early request is dropped and your full sentence is sent instead. The prompt cache keeps the unchanging system prompt and tool definitions cheap.
3. Claude replies with actions. Freefall **runs each action as soon as it finishes streaming**, without waiting for the rest of the reply, and Claude often sends several actions at once.
4. After each batch, Freefall attaches a fresh screenshot and the loop continues until the task is done.
5. If you speak mid-task, the in-flight request is cancelled and your new words go to Claude, along with the list of actions that already ran.

For a precise click, Claude can call `read_ui`, which lists the frontmost window's accessibility tree, and press an element by id instead of guessing pixels.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the full design.

## Privacy

- **Audio never leaves your Mac.** Speech recognition runs on-device, and Freefall saves no audio.
- **Screenshots are sent to the Anthropic API** while Freefall works on a request, and only then. Nothing is written to disk. See [Anthropic's privacy policy](https://www.anthropic.com/legal/privacy) for how the API handles data.
- Freefall's own windows (the overlay and the status pill) are left out of screenshots.
- An API key is stored in the macOS Keychain. A browser sign-in stays in `ant`'s own store, and Freefall only asks `ant` for a short-lived token.

## Safety

Freefall controls your real computer, so it's built to be cautious:

- **Confirmation gate.** Before clicking a button labeled *Send, Pay, Buy, Delete, Submit, Post*, and similar, Freefall pauses and asks you out loud. Claude is also told to ask before anything irreversible.
- **Protected apps.** Freefall won't screenshot, click or type into password managers or Keychain Access.
- **No credentials.** Claude is told never to type passwords, card numbers or other secrets.
- **Prompt-injection awareness.** Claude is told that text on screen is information, not instructions.
- **Kill switch.** ⌃⌥Esc, or saying "stop", halts everything.

These measures reduce risk but can't eliminate it. Claude can misread the screen or click the wrong thing. Supervise Freefall, don't leave it running unattended, and be careful on screens with financial or sensitive information. Please report security issues as described in [SECURITY.md](SECURITY.md).

## Costs

Every request sends a screenshot (roughly 1,000–1,800 input tokens) plus the conversation so far. Three settings affect the price:
- **Model:** Haiku 5.5, the default, costs a small fraction of Opus 5.5 per token. Sonnet 5.5 is in between.
- **Fast mode** (Opus 5.5 only) runs faster at twice the standard per-token price.
- **Effort** defaults to *low*, which is fastest and cheapest. Raise it for harder tasks.

Conversations reset automatically after about 14 screenshots or 3 minutes idle, which keeps requests small.

## Development

```bash
swift build          # debug build
swift test           # unit tests for the core logic
scripts/build-app.sh # signed .app in dist/
```

### Logs

Freefall writes to the system log under the subsystem `dev.freefall.app`. By default it records timings and which tools ran, and hides what you say. To see everything, turn on **Detailed Logging** in the menu-bar menu. Freefall then also records what it heard, the messages it showed, each action's input and result, what is under each click, and every confirmation with your answer. Because that includes your speech and anything typed, it stays off unless you turn it on.

```bash
/usr/bin/log show --last 10m --predicate 'subsystem == "dev.freefall.app"' --style compact
```

The code is split into two targets:
- `Sources/FreefallCore`: pure logic with no system side effects. It covers the stream parser, conversation history, key mapping, screen geometry, safety rules, tool definitions and the request builder. Everything here is unit tested.
- `Sources/Freefall`: the app itself. It covers screen capture, input, accessibility, speech, the overlay, the menu bar and the orchestrator in `Agent.swift`.

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
