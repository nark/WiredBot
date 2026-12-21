# Changelog

All notable changes to WiredBot are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

Work in progress for beta 25.

**Upgrade the server first:** the bot is a client. Servers up to beta 23 only
accept clients of the very same protocol version, so upgrade the server to
beta 24 or later before updating the bot.

### Mac application

- A new interface, with a Live pane that shows what the bot hears and says and
  lets you speak in its place.
- A Memory pane for the conversation settings.

### Bot

- Conversations follow the account, and can be kept on disk; a command makes
  the bot forget them.
- Images, and PDF and text files, can be given to the model.
- New event types and built-in triggers (kicks, bans, disconnections, topic
  changes, the bot joining a chat).
- A setting lets the bot format its replies with light Markdown.
- A long reply is posted in several messages.
- The bot remembers the identity of the server and refuses any other.
- Post-quantum key exchange and server identity (P7 1.5).

## [3.0-beta.24+50] - 2026-05-05

No change to the bot's own code in this release.

## [3.0-beta.23+49] - 2026-05-04

### Bug Fixes
- Avoid keychain prompt when opening menu ([`dc31a00`](https://github.com/nark/WiredBot/commit/dc31a0014480825cc97dff75a9b529336a45f128))


### Other
- Sync installed app binary on launch ([`82a577a`](https://github.com/nark/WiredBot/commit/82a577a48021687b0f9c61f46e4d0b45cb3b06f7))

- Persist trigger table sort order ([`c8a38f0`](https://github.com/nark/WiredBot/commit/c8a38f0f992beca9748c586f5f7f5042895ff639))

- Unify bot messages as typed triggers ([`707e5de`](https://github.com/nark/WiredBot/commit/707e5de280489f10d7befafa50ca026144320f03))

## [3.0-beta.22+42] - 2026-04-20

### Features
- Add Wired Bot menu bar app ([`ed19edd`](https://github.com/nark/WiredBot/commit/ed19eddb6c90986a7ed9d90bfdbecb8778724e51))


### Other
- Polish Wired Bot configuration layout ([`1fe0cc1`](https://github.com/nark/WiredBot/commit/1fe0cc16be0a8347f3362e5d4f16335405fd4bed))

- Initial commit ([`168b22c`](https://github.com/nark/WiredBot/commit/168b22c8be4642f208fe0b669946f4a560eb63b4))


