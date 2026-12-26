# WiredBot

A configurable bot for **Wired 3** servers: a daemon for Linux and macOS, and a Mac application to drive it. The bot uses LLM backends (Ollama, OpenAI, Anthropic) to respond to messages, react to server events, and execute custom commands.

- Full POSIX daemon (fork, PID file, SIGTERM/SIGHUP)
- JSON configuration, reloadable without recompilation
- Three ready-to-use LLM backends (self-hosted or cloud)
- Regex triggers with cooldowns, templates and LLM dispatch
- One conversation per person, kept by account when the server allows it
- A Mac application, **Wired Bot**, that installs the bot, edits its configuration and shows what it hears and says

Documentation: https://wired.read-write.fr/docs/bot/ · Downloads (Mac application, Debian and RPM packages): https://wired.read-write.fr/downloads/

Wired Bot is part of the Wired 3 suite, with the server and library ([WiredSwift](https://github.com/nark/WiredSwift)), the Mac client ([Wired Client](https://github.com/nark/Wired-macOS)) and wire, a terminal client for Linux, the BSDs and macOS (https://github.com/nark/wire3).

> **Upgrading:** the bot is a client: it follows the same rule as Wired Client. Servers up to beta 23 only accept clients of the very same protocol version, so upgrade the server to beta 24 or later before updating the bot.

---

## Table of Contents

1. [Requirements](#requirements)
2. [Building](#building)
3. [CLI Usage](#cli-usage)
4. [Configuration Reference](#configuration-reference)
   - [server](#server)
   - [identity](#identity)
   - [llm](#llm)
   - [behavior](#behavior)
   - [memory](#memory)
   - [boardHelp](#boardhelp)
   - [triggers](#triggers)
   - [daemon](#daemon)
5. [LLM Providers](#llm-providers)
   - [Ollama (self-hosted)](#ollama)
   - [OpenAI-compatible](#openai-compatible-lm-studio-groq)
   - [Anthropic Claude](#anthropic-claude)
6. [Trigger System](#trigger-system)
7. [Template Variables](#template-variables)
8. [Linux Daemon Mode](#linux-daemon-mode)
9. [Systemd](#systemd)
10. [The Mac application](#the-mac-application)
11. [Troubleshooting](#troubleshooting)
12. [License](#license)

---

## Requirements

**Linux**
- Swift 6.0 (the version the packages are built with)
- `zlib1g-dev`, `liblz4-dev`
- For self-hosted LLM: [Ollama](https://ollama.com) or any OpenAI-compatible server

**macOS**
- Xcode or the Swift command line tools, with Swift 6.0
- macOS 13 or later

---

## Building

```bash
# Clone the repository
git clone https://github.com/nark/WiredBot.git
cd WiredBot

# Build the bot
swift build --product WiredBot -c release

# Binary is located at
.build/release/WiredBot
```

Copy the binary and the protocol spec file:

```bash
sudo cp .build/release/WiredBot /usr/local/bin/wiredbot
sudo mkdir -p /usr/share/wiredbot
swift package resolve
sudo cp .build/checkouts/WiredSwift/Sources/WiredSwift/Resources/wired.xml /usr/share/wiredbot/
```

---

## CLI Usage

```
USAGE
  wiredbot <subcommand>

SUBCOMMANDS
  run               Start the chatbot (default)
  generate-config   Write a default configuration to disk

GLOBAL OPTIONS
  --help            Show help
```

### `wiredbot run`

```
OPTIONS
  -c, --config <path>   JSON configuration file         (default: wiredbot.json)
  -s, --spec <path>     Path to wired.xml               (default: auto-detected)
  -f, --foreground      Force foreground mode            (default: false)
      --verbose         Enable DEBUG level               (default: false)
```

Examples:

```bash
# Simple start (reads wiredbot.json from current directory)
wiredbot run

# Explicit config, foreground for Docker/debugging
wiredbot run --config /etc/wiredbot/wiredbot.json --spec /usr/share/wiredbot/wired.xml --foreground

# Verbose mode to diagnose connection issues
wiredbot run --foreground --verbose
```

### `wiredbot generate-config`

```
OPTIONS
  -o, --output <path>   Output file   (default: wiredbot.json)
```

```bash
# Generates a wiredbot.json with all default values
wiredbot generate-config --output /etc/wiredbot/wiredbot.json
```

---

## Configuration Reference

The configuration is a **JSON** file read at startup. Minimal example:

```json
{
  "server":   { "url": "wired://bip:password@workshop.example.org:4871" },
  "identity": { "nick": "Bip" },
  "llm":      { "provider": "ollama", "model": "llama3" },
  "behavior": {},
  "daemon":   { "foreground": true }
}
```

Any missing keys use their default value. Leave `triggers` out to get the built-in ones; an empty list means none.

The website has the same reference, kept in step with each release: [Configuration](https://wired.read-write.fr/docs/bot/configuration/).

---

### `server`

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `url` | string | `"wired://guest@localhost:4871"` | Full Wired server URL. Format: `wired://login:password@host:port` |
| `useKeychainPassword` | bool | `false` | macOS only. When true, the password is read from the user's Keychain instead of `url`. |
| `keychainService` | string? | `null` | Generic password service name. `null` uses `fr.read-write.wiredbot.server`. |
| `keychainAccount` | string? | `null` | Generic password account. `null` derives `login@host:port` from `url`. |
| `channels` | [uint] | `[1]` | Channel IDs to join after connecting. `1` = public chat. |
| `reconnectDelay` | float | `30.0` | Seconds to wait between reconnection attempts. |
| `maxReconnectAttempts` | int | `0` | Max number of attempts. `0` = unlimited. |
| `specPath` | string? | `null` | Path to `wired.xml`. `null` = auto-detection (see below). |

**`wired.xml` auto-detection** — The bot searches in this order:

1. `--spec` on the command line
2. `specPath` in the configuration
3. the copy bundled with the bot
4. beside the binary
5. `./wired.xml`, `./Resources/wired.xml`
6. `/etc/wiredbot/wired.xml`, `/usr/share/wiredbot/wired.xml`, `/usr/local/share/wiredbot/wired.xml`

```json
"server": {
  "url": "wired://bip:s3cr3t@workshop.example.org:4871",
  "channels": [1, 5, 12],
  "reconnectDelay": 15.0,
  "maxReconnectAttempts": 10,
  "specPath": "/opt/wired/wired.xml"
}
```

On macOS, Wired Bot.app can store the server password in Keychain and keep it out of the JSON file:

```json
"server": {
  "url": "wired://bip@workshop.example.org:4871",
  "useKeychainPassword": true,
  "keychainService": "fr.read-write.wiredbot.server",
  "keychainAccount": "bip@workshop.example.org:4871"
}
```

#### Identity of the server

The bot remembers the identity of the server (classical and, when the server has one, post-quantum) in `<config name>.known-servers.json`, beside the configuration file or in the folder given with `--state-dir` (the packages use `/var/lib/wiredbot`), and refuses a server whose identity changes. After a legitimate change, remove the server's lines from that file.

The key exchange is hybrid (P-521 and ML-KEM-768) whenever the server offers it; nothing to configure.

---

### `identity`

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `nick` | string | `"WiredBot"` | Bot nickname on the server. |
| `status` | string | `"Powered by AI"` | Status message visible in the user list. |
| `icon` | string? | `null` | Base64-encoded icon (same format as Wired). `null` = default icon. |
| `identityPreamble` | string? | `null` | Replaces the built-in introduction given to the model. Accepts `{nick}`, `{model}`, `{provider}`, `{status}`, `{server}`. |

```json
"identity": {
  "nick": "HAL9000",
  "status": "I'm sorry, I can't do that.",
  "icon": null
}
```

To encode an icon in base64:

```bash
base64 -w 0 my-icon.png   # Linux
base64 -i my-icon.png     # macOS
```

---

### `llm`

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `provider` | string | `"ollama"` | LLM backend: `"ollama"`, `"openai"`, `"anthropic"`. Other spellings are accepted by the daemon but not by the Mac app. |
| `endpoint` | string | `"http://localhost:11434"` | API base URL (without `/v1` or `/api`). |
| `apiKey` | string? | `null` | API key. Required for `openai` and `anthropic`. Read from this file only. The file is written readable by its owner alone. |
| `model` | string | `"llama3"` | The name of the model as your provider lists it. |
| `systemPrompt` | string | *(see default)* | System prompt: your instructions to the model. No values are replaced in it; see `identity.identityPreamble`. |
| `temperature` | float | `0.7` | Response creativity. `0.0` = deterministic, `1.0` = very creative. Not sent with `anthropic`. |
| `maxTokens` | int | `512` | Maximum number of tokens in an LLM response. |
| `contextMessages` | int | `10` | Number of conversation turns remembered per user conversation. |
| `timeoutSeconds` | float | `30.0` | HTTP request timeout for LLM calls. |
| `contextMaxAgeSeconds` | float | `7200.0` | Messages older than this (seconds) are excluded from context. `0` = keep all. Default: 2 hours. |
| `enableSummarization` | bool | `false` | When the context window fills up, summarise the oldest half via LLM instead of silently dropping it. Costs one extra LLM call but gives the bot long-term memory. |
| `vision` | bool | `false` | The model is shown the images sent in chat or in private (two a message at most). Leave it off for a model that cannot see. |
| `documents` | bool | `false` | The model is given the text of PDF and text files sent in chat or in private (two a message at most, the first 12,000 characters of each; PDF on macOS only). The text leaves for the model's provider, which may keep it under its own terms; the bot itself does not. Tell your users. |

```json
"llm": {
  "provider": "ollama",
  "endpoint": "http://localhost:11434",
  "apiKey": null,
  "model": "mistral",
  "systemPrompt": "You are a helpful assistant on a Wired server. Be concise, limit your answers to 2-3 sentences. No markdown — plain text only.",
  "temperature": 0.5,
  "maxTokens": 256,
  "contextMessages": 8,
  "timeoutSeconds": 20.0
}
```

---

### `behavior`

Controls when and how the bot reacts to events.

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `respondToMentions` | bool | `true` | Reply when the bot's nick (or a `mentionKeyword`) is detected in a message. The nick is looked for anywhere in the message: choose one that does not appear in ordinary words. |
| `respondToAll` | bool | `false` | Reply to **all** public messages. Use with caution and a high `rateLimitSeconds`. |
| `respondToPrivateMessages` | bool | `true` | Reply to private messages (DMs). |
| `respondToConversation` | bool | `false` | Once a user has started a conversation (by mention or trigger), keep replying to their subsequent messages **without requiring a new mention**, as long as the silence gap is below `threadTimeoutSeconds`. |
| `respondAfterBotPost` | bool | `false` | After the bot has spoken in a chat, answer anyone there until `threadTimeoutSeconds`. |
| `respondInUserLanguage` | bool | `true` | Detect the language of each user message and always reply in the same language. The instruction is injected into the system prompt so the LLM handles detection natively. |
| `rateLimitSeconds` | float | `2.0` | Minimum delay (seconds) between two bot responses. Prevents spam. |
| `maxResponseLength` | int | `500` | Longest chat message the bot posts (characters). |
| `maxResponseParts` | int | `3` | A longer reply is posted as up to this many messages, cut between paragraphs or sentences; beyond that it is shortened with `…`. |
| `ignoreOwnMessages` | bool | `true` | Ignore messages sent by the bot itself (prevents loops). |
| `ignoredNicks` | [string] | `[]` | List of nicknames that will always be ignored. Exact spelling, capitals included. |
| `mentionKeywords` | [string] | `[]` | Additional keywords that count as a bot mention (in addition to the nick). |
| `threadTimeoutSeconds` | float | `300.0` | Seconds of silence after which the bot considers a new conversation has begun and injects a `--- New conversation after a break ---` separator into the context. `0` = disabled. |
| `allowMarkdown` | bool | `false` | Let the model use bold, italic and code. Off, it is asked for plain text. |
| `spontaneousReply` | bool | `false` | Allow the bot to join conversations naturally without being mentioned. The LLM itself decides whether to interject by replying `RESPOND: <msg>` or `SILENT`. |
| `spontaneousCheckInterval` | int | `5` | Check for an interjection opportunity every N messages in a channel. Lower = more reactive, higher = quieter. |
| `spontaneousCooldownSeconds` | float | `120.0` | Minimum seconds between two spontaneous replies in the same channel. Prevents the bot from dominating the conversation. |

```json
"behavior": {
  "respondToMentions": true,
  "respondToAll": false,
  "respondToPrivateMessages": true,
  "respondToConversation": true,
  "respondInUserLanguage": true,
  "rateLimitSeconds": 3.0,
  "maxResponseLength": 400,
  "maxResponseParts": 3,
  "ignoreOwnMessages": true,
  "ignoredNicks": ["Spambot", "OldBot"],
  "mentionKeywords": ["!bot", "@bot", "hey bot"],
  "spontaneousReply": true,
  "spontaneousCheckInterval": 6,
  "spontaneousCooldownSeconds": 180.0
}
```

#### Context architecture

Each person has their own conversation with the bot in each chat, and one for private messages. It belongs to their account when the bot may read it (`memory.byAccount`), otherwise to their connection. When it answers in a chat, the model is also given the last lines of the discussion, the topic, who is present and the recent board threads.

This means Léa asking about Python and Marc asking about the weather don't pollute each other's context — but the bot still knows what's happening in the chat.

**Thread timeout:** after `threadTimeoutSeconds` of silence from a user, the bot injects a separator marker so the LLM understands the previous topic is closed.

**Context summarisation:** when `enableSummarization` is true and the context window fills up, the oldest half is summarised into a single compact entry instead of being discarded. This gives the bot effective long-term memory at the cost of one extra LLM call per overflow.

**Temporal expiry:** messages older than `contextMaxAgeSeconds` are excluded at call time, so stale context from hours ago doesn't influence current replies.

#### How spontaneous interjection works

When `spontaneousReply` is enabled, the bot silently accumulates every public message in a rolling buffer (up to 20 messages). Every `spontaneousCheckInterval` messages — and only if `spontaneousCooldownSeconds` have elapsed since the last spontaneous reply — the bot sends the recent chat log to the LLM with this meta-prompt:

> *"You are \<the bot's nick\>, observing a public chat. Reply with RESPOND: \<your message\> or SILENT."*

The LLM decides entirely on its own whether to join the conversation. No keyword, no trigger, no mention required. If the LLM replies `SILENT`, nothing is sent. This mechanism runs in addition to (not instead of) mentions and explicit triggers.

**Tuning tips:**
- `spontaneousCheckInterval: 3` + `spontaneousCooldownSeconds: 60` → chatty bot, joins frequently
- `spontaneousCheckInterval: 10` + `spontaneousCooldownSeconds: 300` → reserved bot, only speaks when clearly relevant
- Your LLM's system prompt influences how selective the bot is — add *"Only interject when you are confident you add value"* to keep it quiet.

---

### `memory`

Whose conversation a context belongs to, and whether it outlives the bot.

| Key | Type | Default | Description |
|---|---|---|---|
| `byAccount` | bool | `true` | Keep one conversation per account rather than per connection, so somebody who reconnects finds it again. The bot's account needs the *get user info* privilege; without it conversations stay tied to the connection and end when the user leaves. |
| `sharedAccounts` | [string] | `["guest"]` | Accounts several people use at once. Their conversations stay tied to the connection. |
| `persist` | bool | `false` | Write the conversations kept per account to `<config name>.conversations.json` beside the configuration file, so they survive a restart of the bot. |
| `retentionDays` | number | `30` | Messages older than this are deleted from the file. For conversations kept on disk it replaces `llm.contextMaxAgeSeconds`. |
| `forgetCommand` | string | `"!forget"` | Sent alone, in chat or in private, it deletes the sender's conversations with the bot, in memory and on disk. Empty disables it. |
| `forgetReply` | string | `"Done, I have forgotten our conversations."` | The bot's answer to that command. |

With `persist` on, the file holds what people told the bot, private messages included. It is readable by the bot's system account only (mode 0600). Tell your users the bot remembers, and how to make it forget.

A conversation tied to a connection is dropped when the user leaves and when the bot reconnects: the server gives connection numbers again to the next comers.

---

### `boardHelp`

The bot can answer people who ask for help on the boards. **Off by default.** Turned on, it publishes answers by itself, which everybody can read and nobody checks first. Each question costs at least one call to the model, even when the bot decides to say nothing, and the text of the thread leaves for the model's provider.

The bot answers from what you wrote in `identity.identityPreamble`, `llm.systemPrompt` and `boardHelp.instructions`. Put there what it should know, with the addresses it may give: an answer with any other address is thrown away.

What happens to a question:

1. A thread is started on one of the `boards`. The bot waits `waitSeconds`. If anybody but the author has answered by then, it stays silent.
2. The model reads the thread and decides: answer, ask for what is missing, or say nothing. In doubt, or when its reply is not in the expected form, nothing is posted.
3. The answer is checked (addresses, length, secrets), the thread is read again, and the answer is posted if nobody has answered meanwhile.
4. After that the bot is silent in this thread, unless a post calls it by its nick.

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `enabled` | bool | `false` | Answer questions on the boards. |
| `boards` | [string] | `[]` | Boards where the bot answers new threads, by full path (`"Help/Mac"`). A board does not include those under it. Threads posted before a board was added here are never answered. |
| `answerMentions` | bool | `true` | Answer a post that has the bot's nick in it, as a word of its own. Quoted lines and code do not count. With a nick people write for other reasons, such as `WiredBot`, turn it off. |
| `mentionScope` | string | `"helpBoards"` | Where: `"helpBoards"` (only on `boards`), `"list"` (also on `mentionBoards`), `"all"` (every board the bot can write on). |
| `mentionBoards` | [string] | `[]` | Boards for `"list"`. |
| `waitSeconds` | float | `300` | How long people have to answer first. |
| `mentionWaitSeconds` | float | `20` | The same, for a post that calls the bot. |
| `maxAnswersPerThread` | int | `3` | Posts of the bot in one thread, calls included. |
| `maxThreadAgeHours` | float | `24` | An older thread is left alone, unless the bot is called there. |
| `maxMentionThreadAgeDays` | float | `30` | An older thread is left alone even then. |
| `catchUp` | bool | `true` | On connecting, look at the threads posted while the bot was away. Calls missed in replies are not looked for. |
| `catchUpLimit` | int | `3` | How many of them at most, the most recent ones. |
| `instructions` | string | `""` | Added to the introduction and system prompt, for the boards only. |
| `minimumConfidence` | string | `"high"` | What the model must say of its own confidence for an answer to be posted: `"high"` or `"medium"`. |
| `askForDetails` | bool | `true` | The bot may ask for the version, the system or the exact message. |
| `allowMarkdown` | bool | `true` | Bold, code and short lists. |
| `closingLine` | string | `"— {bot}, the bot around here. If I got it wrong, just say so."` | Ends every answer, so that nobody takes the bot for a person. Left empty, the built-in line is used. |
| `closingLines` | object | French and German | The same in other languages, by two-letter code: `{ "fr": "…" }`. |
| `maxAnswerLength` | int | `1200` | Longest post, closing line included (characters). |
| `maxQuestionLength` | int | `6000` | What the model is given of a thread at most (characters). |
| `maxAnswersPerHour` | int | `4` | |
| `maxAnswersPerDay` | int | `15` | |
| `maxAnswersPerPersonPerDay` | int | `3` | A person is counted under their nick, and under their account when the bot knows it. |
| `minSecondsBetweenAnswers` | float | `60` | |
| `maxModelCallsPerHour` | int | `10` | Calls count even when nothing is posted, or when they fail. |
| `maxModelCallsPerDay` | int | `40` | |
| `maxModelCallsPerPersonPerDay` | int | `6` | |
| `maxAttempts` | int | `2` | Calls for one question: more than one only when the model fails, or when the question changes meanwhile. |
| `ignoredBoards` | [string] | `[]` | The bot never writes there, not even when called. |
| `ignoredSubjects` | [string] | `[]` | A thread with one of these texts in its subject is ignored. With a `*`, the whole subject must match: `"Wired * is out"`. |
| `ignoredNicks` | [string] | `[]` | Names shown with a post. Anybody can take any nick: everybody who uses it is ignored. `behavior.ignoredNicks` applies too. |
| `ignoredAccounts` | [string] | `[]` | Logins, whatever the nick they post under. Needs the *view events* privilege, see below. |
| `ignoreOtherBots` | bool | `true` | Leave alone people connected with a WiredBot. Add other bots to `ignoredNicks`. |
| `controlAccounts` | [string] | `[]` | Accounts that may pause and resume the answers. |
| `controlCommand` | string | `"!boards"` | Followed by `pause`, `resume` or `status`, in chat or in private. |
| `alertAccount` | string | `""` | Account told in private when somebody may need a person. Empty: nobody. |
| `maxAlertsPerDay` | int | `5` | |

The limits are kept whatever the model says, and after a restart too. `0` means none at all, never "without limit". A value out of range is brought back to the nearest one accepted, and the log says so.

**Nick or account.** The server gives the nick of whoever wrote a thread, not their account. To leave announcements alone when they are signed with your own nick, ignore their board or the form of their subject; ignoring the nick would ignore you too. `ignoredAccounts` works only when the bot's account has the *view events* privilege: the server's events do name the account, along with everybody's logins and addresses, so grant it only if you already do for uploads. It does not apply to threads posted while the bot was away.

**Orders.** `controlAccounts` are checked with the server each time, whatever the nick; `guest` and `memory.sharedAccounts` are never accepted. A pause takes effect at once, survives a restart, and what is posted meanwhile is left to people. The Mac application has the same button.

**Telling somebody.** `alertAccount` gets a private message when the account is seen in one of the bot's chats, otherwise a message the server keeps, encrypted, until that account connects. That account must have connected before with a client that receives them, such as Wired Client.

**Privileges of the bot's account:**

| For | Privilege |
|---|---|
| Answering | *read boards* and *add posts*, and the right to write on each board |
| `controlAccounts`, counting by account, recognizing other bots | *get user info* |
| `alertAccount` | *send messages*, and *send offline messages* when that person is away |
| `ignoredAccounts` | *view events* |

It needs no right to edit, move or delete, and never does. The account must be the bot's own: on `guest` or a shared account the bot could not tell its posts from other people's, and answers nothing.

What was already dealt with is kept in `<config name>.boards.json` beside the configuration, or in the state folder, readable by the bot only (mode 0600). If that file cannot be read, nothing is answered.

A small server with one board for help:

```json
"boardHelp": {
  "enabled": true,
  "boards": ["Help"],
  "ignoredBoards": ["Announcements"],
  "waitSeconds": 600,
  "maxAnswersPerHour": 3,
  "maxAnswersPerDay": 10,
  "maxModelCallsPerHour": 6,
  "maxModelCallsPerDay": 20,
  "controlAccounts": ["admin"],
  "alertAccount": "admin"
}
```

---

### `triggers`

Array of triggers. Each trigger is a JSON object. When the key is absent, the built-in triggers listed below apply.

| Key | Type | Required | Description |
|-----|------|----------|-------------|
| `name` | string | yes | Unique identifier (used for logs and cooldowns). |
| `pattern` | string | yes | Regular expression (ICU syntax, as `NSRegularExpression`), looked for anywhere in the text. |
| `eventTypes` | [string] | no | Activating event types. Default: `["chat", "private"]`. |
| `isEnabled` | bool | no | Whether this trigger can fire. Default: `true`. |
| `response` | string? | no | Fixed text, used when `useLLM` is false. Supports `{variable}` templates. |
| `useLLM` | bool | no | Ask the model; `response` is then ignored. Default: `false`. |
| `llmPromptPrefix` | string? | no | Text placed before what the model receives: for a chat or private message, what the first group of `pattern` caught, or the whole message when the pattern has no group. |
| `caseSensitive` | bool | no | Is the regex case-sensitive? Default: `false`. |
| `cooldownSeconds` | float | no | Delay between two firings of the same trigger. For commands, the cooldown is per person. For announcements it is per chat, per file or per thread, and board announcements share one. `0` = no cooldown. |

Supported event types:

| Event type | When |
|------------|------|
| `chat` | Somebody says something in a chat |
| `private` | Somebody writes to the bot in private |
| `user_join` | Somebody enters a chat |
| `user_leave` | Somebody leaves a chat |
| `user_nick_changed` | Somebody changes nick |
| `user_status_changed` | Somebody changes status; it also fires on a change of icon or nick |
| `user_kicked` | Somebody is put out of a chat |
| `user_banned` | Somebody is banned |
| `user_disconnected` | Somebody is disconnected by an administrator |
| `bot_joined` | The bot has entered a chat |
| `topic_changed` | The topic of a chat changes |
| `broadcast` | An administrator broadcasts a message |
| `file_uploaded` | An upload finishes |
| `thread_added` | A thread is created on a board |
| `thread_changed` | A reply is added to a thread |
| `board_reaction_added` | Somebody reacts to a post |
| `all` | Any of the above |

More: [Triggers](https://wired.read-write.fr/docs/bot/triggers/).

`file_uploaded` relies on the server's event stream: the bot's account needs the *view events* privilege, otherwise uploads are not announced. Only finished uploads are read from that stream.

Legacy behavior keys (`greetOnJoin`, `greetMessage`, `farewellOnLeave`, `farewellMessage`, `announceFileUploads`, `announceFileMessage`) are still read and migrated into triggers when an old config is loaded. Newly saved configs use triggers.

**Priority order:** Triggers are tested in array order. The **first match** wins for each event type. If no chat trigger matches, the bot checks for a mention before calling the LLM. Two triggers on the same event with the pattern `.*`: only the first ever fires. Board events are the exception: the first trigger with a fixed text and the first that asks the model both fire, so that a thread or a reply can be announced and summarized.

**Built-in triggers:**

| Name | When | Then | On at first |
|------|------|------|-------------|
| `ping` | `!ping` | Pong! | Yes |
| `help` | `!help` | The list of commands | Yes |
| `about` | `!about` | I am {bot}, a WiredBot on {server}, running {model}. | Yes |
| `time` | `!time` | It is {time}, {date}. | Yes |
| `users` | `!users` (chat only) | {users} here: {userList} | Yes |
| `ask` | `!ask` and a question | The model answers | Yes |
| `tldr` | `!tldr` and a text (chat only) | The model summarizes it in one sentence | Yes |
| `greet-on-join` | Somebody joins | Welcome, {nick}! | Yes |
| `farewell-on-leave` | Somebody leaves | Goodbye, {nick}! | No |
| `nick-changed` | Nick changed | {oldNick} is now known as {nick}. | No |
| `user-kicked` | User kicked | {nick} was kicked by {by}. {reason} | No |
| `user-banned` | User banned | {nick} was banned. {reason} | No |
| `user-disconnected` | User disconnected | {nick} was disconnected. {reason} | No |
| `hello-on-connect` | The bot joins a chat | {bot} is online. Type !help to see what I can do. | No |
| `topic-changed` | Topic changed | {nick} changed the topic: {topic} | No |
| `broadcast-relay` | Broadcast | Broadcast from {nick}: {body} | No |
| `announce-file-upload` | File uploaded | {nick} uploaded: {filename} | No |
| `board-thread-announce` | Board thread | New thread by {nick}: "{subject}" [{board}] | Yes |
| `board-reply-announce` | Board reply | New reply by {nick} in "{subject}" [{board}] | Yes |
| `board-reply-summary` | Board reply | The model summarizes the post in one sentence | No |
| `board-reaction` | Board reaction | {nick} reacted {emoji} to "{subject}" | No |

`board-reply-summary` listens to the same event as `board-reply-announce`. Both can be on: the announcement is posted at once, the summary when the model has answered.

Examples of your own:

```json
"triggers": [
  {
    "name": "ping",
    "pattern": "^!ping$",
    "eventTypes": ["chat", "private"],
    "response": "Pong!",
    "caseSensitive": false,
    "cooldownSeconds": 0
  },
  {
    "name": "weather",
    "pattern": "^!weather (.+)",
    "eventTypes": ["chat"],
    "useLLM": true,
    "llmPromptPrefix": "Give the current weather for this city (answer in 1-2 sentences): ",
    "cooldownSeconds": 10
  },
  {
    "name": "joke",
    "pattern": "^!joke",
    "eventTypes": ["chat", "private"],
    "useLLM": true,
    "llmPromptPrefix": "Tell a short, funny joke: ",
    "cooldownSeconds": 15
  },
  {
    "name": "help",
    "pattern": "^!(help|\\?)",
    "eventTypes": ["chat", "private"],
    "response": "Commands: !ping, !help, !ask <question>, !joke | Mention the bot to chat.",
    "cooldownSeconds": 5
  },
  {
    "name": "ask",
    "pattern": "^!ask (.+)",
    "eventTypes": ["chat", "private"],
    "useLLM": true,
    "cooldownSeconds": 2
  }
]
```

---

### `daemon`

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `foreground` | bool | `false` | Do not fork into the background. Useful for Docker, systemd with `Type=simple`, or debugging. |
| `pidFile` | string | `"/tmp/wiredbot.pid"` | Path of the PID file written at startup and removed at shutdown. |
| `logFile` | string? | `null` | Log file path. `null`: standard output. Set: the file only. A new file is started every day, or at 10 MB; the seven previous ones are kept beside it. |
| `logLevel` | string | `"INFO"` | Log level: `"DEBUG"`, `"INFO"`, `"WARNING"`, `"ERROR"`. `"VERBOSE"` is accepted and treated as `"DEBUG"`. `DEBUG` writes every message the bot reads, private ones included. |

```json
"daemon": {
  "foreground": false,
  "pidFile": "/run/wiredbot/wiredbot.pid",
  "logFile": "/var/log/wiredbot/wiredbot.log",
  "logLevel": "INFO"
}
```

> **Note:** The `--verbose` command-line flag forces `DEBUG` level regardless of `logLevel`.

---

## LLM Providers

### Ollama

Ideal for a fully local deployment. No API key required.

```bash
# Install Ollama and pull a model
curl -fsSL https://ollama.com/install.sh | sh
ollama pull llama3
ollama pull mistral
ollama pull gemma3
```

```json
"llm": {
  "provider": "ollama",
  "endpoint": "http://localhost:11434",
  "model": "llama3"
}
```

Ollama on a remote host (e.g. dedicated GPU server):

```json
"llm": {
  "provider": "ollama",
  "endpoint": "http://192.168.1.50:11434",
  "model": "llama3:70b"
}
```

---

### OpenAI-compatible (LM Studio, Groq…)

This provider works with **any server exposing the `/v1/chat/completions` API**: official OpenAI, [LM Studio](https://lmstudio.ai), [Groq](https://groq.com), [Mistral](https://mistral.ai), [Together AI](https://together.ai), etc.

**OpenAI**
```json
"llm": {
  "provider": "openai",
  "endpoint": "https://api.openai.com",
  "apiKey": "sk-...",
  "model": "gpt-4o"
}
```

**LM Studio** (local, no API key)
```json
"llm": {
  "provider": "openai",
  "endpoint": "http://localhost:1234",
  "model": "local-model"
}
```

**Groq** (ultra-fast, free with limits)
```json
"llm": {
  "provider": "openai",
  "endpoint": "https://api.groq.com/openai",
  "apiKey": "gsk_...",
  "model": "llama3-70b-8192"
}
```

**Mistral**
```json
"llm": {
  "provider": "openai",
  "endpoint": "https://api.mistral.ai",
  "apiKey": "...",
  "model": "mistral-large-latest"
}
```

---

### Anthropic Claude

```json
"llm": {
  "provider": "anthropic",
  "apiKey": "sk-ant-...",
  "model": "<model name>",
  "maxTokens": 1024
}
```

> The `endpoint` field is ignored for Anthropic (the URL is fixed: `https://api.anthropic.com/v1/messages`).

`model` is the name of the model as your provider lists it.

---

## Trigger System

### Execution Order

For each received message:

```
1. Message is ignored if sender is in ignoredNicks
   or if ignoreOwnMessages = true and it's the bot itself
   ↓
2. Triggers are tested in JSON array order
   → First match: static response OR LLM dispatch with prefix
   → Processing ends
   ↓
3. If respondToAll = true
   OR (respondToMentions = true AND mention detected)
   OR (respondToConversation = true AND user has an active context)
   → LLM dispatch with full message
   ↓
4. Otherwise: silence
```

### Regular Expressions

Patterns use the **ICU** syntax of `NSRegularExpression`, and are looked for anywhere in the text.
By default patterns are **case-insensitive** (`caseSensitive: false`).

Useful anchors:
- `^` start of message, `$` end
- `(.+)` capture one or more characters
- `\s` whitespace, `\w` alphanumeric
- `(a|b)` alternation

Examples:

```json
{ "pattern": "^!ping$" }                       // exactly "!ping"
{ "pattern": "^!ask (.+)" }                    // starts with "!ask "
{ "pattern": "hello|hi|hey" }                  // anywhere in the message
{ "pattern": "^!(help|\\?)" }                  // !help or !?
{ "pattern": "\\bwired\\b" }                   // standalone word "wired"
```

### Cooldowns

For commands (chat and private triggers), the cooldown is **per person**: if `cooldownSeconds: 10` is set on a `!joke` trigger, each user can fire that trigger at most once every 10 seconds, but multiple different users can fire it simultaneously. For announcements it is per chat, per file or per thread, and board announcements share one.

### LLM Dispatch with Prefix

`llmPromptPrefix` is placed before what the model receives. When the pattern has a group in parentheses, the model receives what the first group caught, so the command word is left out; without a group (or when the group caught nothing), it receives the whole message. Use `(?:…)` for parentheses that only group alternatives.

```json
{
  "name": "summarize",
  "pattern": "^!summarize (.+)",
  "useLLM": true,
  "llmPromptPrefix": "Summarize this text in one sentence: "
}
```

If the user sends `!summarize Lorem ipsum dolor sit amet...`, the LLM receives:
`"Summarize this text in one sentence: Lorem ipsum dolor sit amet..."`

With the pattern `^!summarize` alone, it would receive `"Summarize this text in one sentence: !summarize Lorem ipsum dolor sit amet..."`.

---

## Template Variables

`{variable}` templates are available in trigger `response` values, and in `llmPromptPrefix` for event triggers (not for chat and private messages).

| Variable | Available in | Description |
|----------|-------------|-------------|
| `{nick}` | all | Nickname of the user involved |
| `{bot}` | all | The bot's nick |
| `{server}` | all | Name of the server |
| `{model}` | all | The configured model |
| `{time}` | all | Current time |
| `{date}` | all | Current date |
| `{users}` | events in a chat | How many people are in the chat |
| `{userList}` | events in a chat | Their nicks |
| `{input}` | chat, private, broadcast | Original message text that triggered the trigger |
| `{body}` | broadcast | Broadcast body |
| `{chatID}` | chat, private, user events | Numeric channel ID |
| `{userID}` | user events, broadcast | Numeric user ID when available |
| `{oldNick}` | user nick/status events | Previous nickname when available |
| `{status}` | user status events | Updated status text |
| `{by}` | `user_kicked` | Who kicked the user |
| `{reason}` | `user_kicked`, `user_banned`, `user_disconnected` | The reason given |
| `{chat}` | `bot_joined` | Name of the chat |
| `{topic}` | `topic_changed` | The new topic |
| `{subject}` | board events | Subject of the thread |
| `{board}` | board events | Board name |
| `{text}` | `thread_changed` | Board post body |
| `{filename}` | `file_uploaded` | Filename (without path) |
| `{path}` | `file_uploaded` | Full file path |
| `{emoji}` | `board_reaction_added` | Reaction emoji |
| `{count}` | `board_reaction_added` | Updated reaction count |
| `{thread}` | board reaction events | Thread UUID |
| `{post}` | board reaction events | Post UUID, when the reaction targets a post |

---

## Linux Daemon Mode

In daemon mode (default when `foreground: false`), the process:

1. Performs a double `fork()` to detach from the terminal
2. Creates a new session (`setsid`)
3. Redirects stdin/stdout/stderr to `/dev/null`
4. Changes its folder to `/`: always give the configuration as a full path.
5. Writes its PID to `pidFile`

Forking is Linux only. On macOS the bot always runs in the foreground.

**Supported signals:**

| Signal | Action |
|--------|--------|
| `SIGTERM` | Clean shutdown: closes connection, removes PID file |
| `SIGINT` | Same (Ctrl+C in foreground mode) |
| `SIGHUP` | Reload JSON configuration without disconnecting. Server URL and spec path changes are saved but require a reconnect. |

```bash
# Clean shutdown (the path is the one set in daemon.pidFile)
kill $(cat /tmp/wiredbot.pid)

# Signal a reload
kill -HUP $(cat /tmp/wiredbot.pid)
```

Wired Bot.app sends `SIGHUP` automatically after saving configuration while the bot is running, so live settings are applied without a logout/login cycle.

---

## Systemd

The Debian and RPM packages install the program, a `wiredbot` system user, the unit and a first configuration in `/etc/wiredbot/wiredbot.json`. They do not start the bot: edit the configuration, then run `sudo systemctl enable --now wiredbot`. See [Running on Linux](https://wired.read-write.fr/docs/bot/linux/).

To install by hand from a source build, a sample unit file is provided in `Examples/wiredbot.service`:

```bash
# Create a dedicated system user
sudo useradd --system --no-create-home --shell /usr/sbin/nologin wiredbot

# Create required directories
sudo mkdir -p /etc/wiredbot /usr/share/wiredbot
# /var/lib/wiredbot, /var/log/wiredbot and /run/wiredbot are created by systemd from the unit

# Copy files
sudo cp .build/release/WiredBot /usr/local/bin/wiredbot
swift package resolve
sudo cp .build/checkouts/WiredSwift/Sources/WiredSwift/Resources/wired.xml /usr/share/wiredbot/
sudo cp Examples/wiredbot-example.json /etc/wiredbot/wiredbot.json
sudo cp Examples/wiredbot.service /etc/systemd/system/

# Edit configuration
sudo nano /etc/wiredbot/wiredbot.json
sudo chown root:wiredbot /etc/wiredbot/wiredbot.json && sudo chmod 0640 /etc/wiredbot/wiredbot.json

# Enable and start
sudo systemctl daemon-reload
sudo systemctl enable --now wiredbot

# Check status
sudo systemctl status wiredbot

# Follow the bot's log (the file set in daemon.logFile)
sudo tail -f /var/log/wiredbot/wiredbot.log
```

The unit runs the bot in the foreground (`Type=simple`, `--foreground`) and gives it three folders of its own:

| Folder | Holds |
|---|---|
| `/etc/wiredbot` | The configuration. The service only reads it: keep `wiredbot.json` owned by root, group `wiredbot`, mode 0640. |
| `/var/lib/wiredbot` | What the bot writes (`--state-dir`): known servers, conversations when memory is on, what was answered on the boards, status. |
| `/var/log/wiredbot` | The log, when `daemon.logFile` points there. With `logFile` set to `null`, the log goes to the journal (`journalctl -u wiredbot`). |
| `/run/wiredbot` | The PID file, when `daemon.pidFile` points there. systemd does not need it. |

The unit hides `/tmp` and makes the rest of the system read-only for the service, so `pidFile` and `logFile` must stay inside these folders, as in the example configuration.

---

## The Mac application

Wired Bot is a menu bar application. It installs the daemon as a service of your account, edits the configuration in a window (Server, Identity, Model, Behavior, Memory, Boards, Triggers), shows the bot's activity live and lets you speak in its place. Build it with `Scripts/build-wired-bot-app.sh release`.

Documentation: https://wired.read-write.fr/docs/bot/mac-app/

---

## Troubleshooting

**Bot cannot find `wired.xml`**
```bash
wiredbot run --spec /path/to/wired.xml --foreground --verbose
```
Also check `server.specPath` in the config.

**Connection refused**
- Check the URL (`wired://login:password@host:port`)
- The account must exist on the server and have connection privileges
- For one conversation per account the bot's account needs *get user info*; to announce uploads it needs *view events*; to answer on the boards, *read boards* and *add posts*
- Port 4871 must be open (firewall, NAT)

**LLM not responding**
- Test the endpoint manually:
  ```bash
  curl http://localhost:11434/api/chat -d '{"model":"llama3","messages":[{"role":"user","content":"test"}],"stream":false}'
  ```
- Increase `timeoutSeconds` if the model is slow
- Check `apiKey` for cloud providers

**Bot responds in a loop**
- Make sure `ignoreOwnMessages: true` (default)
- Add the bot's nick to `ignoredNicks` on other instances

**Logs**
```bash
# Watch logs in real time (daemon mode; the file set in daemon.logFile)
tail -f /var/log/wiredbot/wiredbot.log

# DEBUG level to see everything
wiredbot run --foreground --verbose
```

A refused server identity, the Keychain and the Mac application are covered in [Troubleshooting](https://wired.read-write.fr/docs/bot/troubleshooting/).

---

## License

WiredBot is distributed under the BSD 2-Clause license, like the rest of the Wired 3 suite: free for personal and commercial use. See [LICENSE](LICENSE).
