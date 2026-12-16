# Freefall architecture

Goal: talk to your Mac and watch it act in real time. You can give it one step at a time or a whole task, interrupt or steer it mid-action, and have it draw on your screen.

No public API takes audio and screen video in as one continuous stream. Freefall gets close with **very short, overlapping turns**:
- Speech is transcribed on-device as it arrives.
- Each model reply can contain several actions.
- Actions run while the reply is still streaming in.
- New speech cancels the current turn immediately.

## Overview

```mermaid
flowchart LR
  subgraph Mac["Freefall.app (Swift)"]
    MIC[Mic] --> STT[On-device speech-to-text]
    SCR[ScreenCaptureKit] --> ORCH
    AX[Accessibility tree] --> ORCH
    STT --> ORCH[Agent: turn loop]
    ORCH --> GATE[Safety gate]
    GATE --> ACT[CGEvent + AX actions]
    ORCH --> OVL[Overlay + status pill]
    ORCH --> TTS[Speech out]
  end
  ORCH <-->|SSE over HTTPS| API[(Claude Messages API<br/>Haiku / Sonnet / Opus 5.5<br/>computer_toolset_20260801)]
```

## Code layout

| Path | What it does |
|---|---|
| `Sources/FreefallCore/` | Logic with no side effects, all unit tested |
| `SSEParser.swift`, `StreamAccumulator.swift` | Parse the event stream and rebuild content blocks: text, thinking with signatures, tool input JSON, unknown block types. They report each block as soon as it finishes. |
| `Conversation.swift` | Append-only history. Answers any unanswered tool calls when the user interrupts, merges a new utterance into an unanswered user turn, and counts images. Resets the conversation and carries over recent utterances. |
| `RequestBuilder.swift`, `ToolCatalog.swift`, `SystemPrompt.swift` | The request body: tools, cached system prompt, effort, fast mode, fallbacks. |
| `ToolResults.swift` | Results in the shape the toolset needs: `toolset_name` echoed back, "Not executed" for skipped actions. |
| `KeyMap.swift`, `ScreenGeometry.swift`, `SafetyRules.swift` | Key names to macOS key codes, screenshot↔screen coordinates, risky labels and protected apps. |
| `Sources/Freefall/` | The app |
| `Agent.swift` | The orchestrator: turn loop, interruption, executing actions, confirmation gate, retries, timing. |
| `AnthropicClient.swift` | `URLSession` streaming client. There's no official Swift SDK. |
| `Credentials.swift` | Picks the credential for each request: `ANTHROPIC_API_KEY`, then a key saved in the Keychain, then a browser sign-in from `ant auth login`. A sign-in's short-lived token comes from `ant auth print-credentials --access-token`, is cached for 5 minutes, sent as `Authorization: Bearer`, and fetched again after a 401. |
| `ScreenCapturer.swift` | `SCScreenshotManager` capture that leaves out Freefall's own windows. Also produces zoomed captures. |
| `UITreeReader.swift` | Turns the AX tree into a compact text list for `read_ui`. Also hit-tests clicks for the safety gate. |
| `Actuator.swift` | CGEvent mouse, scroll, typing, key combos. |
| `Speech.swift` | `SFSpeechRecognizer` (on-device) with partial results and end-of-speech detection. |
| `ReplyBubble.swift` | Freefall's replies, written in a card under the status pill (it never speaks). The card stays up long enough to read, then fades. |
| `SetupWindow.swift` | SwiftUI first-run setup: one page per permission, then the Claude connection. Shows live status (checked every second) and can relaunch Freefall so Screen Recording takes effect. |
| `Overlay.swift`, `StatusPill.swift` | Click-through drawing layer and the status bubble. |
| `MenuBarController.swift`, `HotKeys.swift`, `Permissions.swift`, `Storage.swift` | App shell: menu, global hotkeys, permission checks, API key in Keychain, settings. |

## The turn loop

```
utterance arrives
  → cancel any in-flight turn, noting which actions already ran
  → user message: time + overlay state + "The user says: …" + screenshot
  loop (≤ 60 requests):
    stream request
      each tool_use block that finishes → run it now (stop at the first failure;
      answer later calls "Not executed: …")
    if the batch didn't end with a screenshot or zoom → attach a fresh screenshot to the last result
    append assistant message + results together
    stop_reason: tool_use → continue; refusal → show a message; end_turn → done
```

Key rules:
- **Every tool call gets an answer.** When a turn is cancelled, the next user message first answers any unanswered calls with "Not executed: the user interrupted before this ran."
- **History is append-only.** Claude 5.5 models check that earlier thinking still matches the conversation, so Freefall never edits or prunes past messages. To keep requests small it **starts a new conversation** instead, after about 14 images or 3 minutes idle, and carries the last few utterances over as text.
- **Prompt caching:** the system prompt and tools are byte-for-byte stable, with a cache breakpoint on the system block, and top-level automatic caching covers the growing history. Changing values such as the time and the overlay state go in the user message.
- **Coordinates** are in the pixel space of the most recent screenshot. `ScreenGeometry` converts them in exactly one place.

## Speed

- **Model** defaults to Claude Haiku 5.5 with `thinking: {type: "disabled"}`, the shortest pause before acting. Sonnet 5.5 sends `thinking: {type: "between_tools"}`. Opus 5.5 always thinks, so for it effort is the latency control. Haiku 5.5 has no server-side refusal fallback, so `fallbacks` is only sent to Sonnet and Opus.
- **Fast mode** (`speed: "fast"`, Opus 5.5 only). On a 429 or a speed error, Freefall turns it off for 5 minutes.
- **Effort** defaults to `low`.
- **Several actions per reply**, each run as soon as its block finishes streaming. The prompt asks the model to plan the whole sequence up front.
- **`task_done`** lets the model finish a task in the same reply as its last action, saving the extra request that would only confirm it. Each request costs a few seconds before the first token, so round trips dominate latency.
- **End of speech** is a 1.2 s pause, so a breath mid-sentence doesn't split one command into two tasks.
- **Early start:** once the live transcript has been stable for 0.4 s, the request goes out on that guess. Its tool calls are held until the final transcript arrives; if it matches (ignoring case and punctuation) they run at once, otherwise the request is cancelled and the unanswered user turn is rolled back before the real one is sent. This hides most of the model's response time inside the end-of-speech pause.
- **Live output:** `show_message` input streams in (`eager_input_streaming`), and `PartialJSON` decodes the growing `text` value so the reply card fills in as the model writes. The status pill names each action as it runs.
- **Screenshots are capped** at 1456 px on the long edge and about 1.15 MP, and sent as JPEG.
- **Timing:** the time to the first block and the total time of every request are logged through `os.Logger` (subsystem `dev.freefall.app`) and shown in the menu.

## Safety

- **Confirmation gate:** before clicking or pressing an element labeled send, pay, buy, delete, submit, post and similar, Freefall asks out loud and waits up to 30 s for "yes". If the model already asked with `request_confirmation` in the last 20 s, Freefall doesn't ask again.
- **Protected apps:** password managers and Keychain Access are never screenshotted, clicked or typed into.
- **Runaway guard:** a task won't start without Accessibility and Screen Recording, since every action would fail. If every action fails in 3 requests in a row, the turn stops and Freefall shows why.
- **Kill switch:** ⌃⌥Esc, or saying "stop", which interrupts as soon as it's heard.
- **Refusals:** Freefall checks `stop_reason` and enables server-side `fallbacks: "default"`. If the account rejects fallbacks, it retries without them.
- **Privacy:** audio stays on-device. Screenshots are only in memory and are sent to the API only during a task.

## Possible next steps

- Per-display overlays and multi-monitor capture.
- A continuous `SCStream` that keeps the latest frame ready, so a screenshot is just a read.
- Server-side compaction, or message threads, as an alternative to resetting conversations.
- whisper.cpp as an alternative speech engine.
- A signed and notarized release build.
