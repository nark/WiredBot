# Changelog

All notable changes to WiredBot are documented here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).
## [3.0-beta.29+56] - 2026-12-27

### Documentation
- The notes of 3.0 beta 29 ([`818184f`](https://github.com/nark/WiredBot/commit/818184f0bcfbaa012cf30fb8f81106acd3107f08))

- The standard BSD 2-Clause text, and the original notice kept in NOTICE ([`93fdc84`](https://github.com/nark/WiredBot/commit/93fdc842a2e26cb82cc20ff5e4542e356d67fce5))

## [3.0-beta.28+55] - 2026-12-25

### Documentation
- The licence covers the present years ([`a550a94`](https://github.com/nark/WiredBot/commit/a550a94bab0846f93e530b8df5c46202aef00020))


### Features
- The licences open from the Help menu ([`565398c`](https://github.com/nark/WiredBot/commit/565398cd0dd264c37ac14c81bd55fc25636e07ae))

## [3.0-beta.27+54] - 2026-12-24

### Bug Fixes
- An address with a section is accepted when the bot was taught that section ([`2bff30e`](https://github.com/nark/WiredBot/commit/2bff30ed9e041ac3f114ccf8239a86aaa461960e))

## [3.0-beta.26+53] - 2026-12-24

### Bug Fixes
- No model call for an answer that could not be posted, and rights changed while connected count ([`d3444ae`](https://github.com/nark/WiredBot/commit/d3444aec23686bd455bb98f6cd1860156e2a8127))


### Documentation
- What to know before installing 3.0 beta 26 ([`4739e06`](https://github.com/nark/WiredBot/commit/4739e06e6c0a5d6db7f865bde0d1c4f8b6bbcc3f))

- The answers on the boards, their settings and the privileges they need ([`6d7d0cf`](https://github.com/nark/WiredBot/commit/6d7d0cfd29aebb9f614efa92fe193505f510f704))


### Features
- A Boards pane for the answers to questions, with the boards picked in a list ([`ca07c85`](https://github.com/nark/WiredBot/commit/ca07c85143f29788c9bfd3eed4ced30cce512097))

- The bot can answer people who ask for help on the boards ([`1437951`](https://github.com/nark/WiredBot/commit/14379518377d4cac72bcbbd2ca0268246d1fa059))

## [3.0-beta.25+51] - 2026-12-23

### Bug Fixes
- The RPM package installs on Fedora and sets up the bot ([`e26a531`](https://github.com/nark/WiredBot/commit/e26a53154d151e5868e11d6e2b596a46545012fd))

- A subscription is announced once the server grants it, and a refusal says which privilege is missing ([`2da02d3`](https://github.com/nark/WiredBot/commit/2da02d3d4bb8239d0b6eab12140ce9fe5fefd0d5))

- The identities of a server are judged by WiredSwift, and every refusal is explained ([`5bfd129`](https://github.com/nark/WiredBot/commit/5bfd1299d83fd0a19683d35a3690e097370db45c))

- An unreadable file of server identities accepts nobody ([`e4fa1ef`](https://github.com/nark/WiredBot/commit/e4fa1ef9528fea37bbdfb23be93128b84e37cf5b))

- An update of the bot also updates its protocol definition ([`514da68`](https://github.com/nark/WiredBot/commit/514da68e532c2eb95157f2ea6fe7b3d97dd9330c))

- A short log starts at the top, and its last line is no longer cut ([`f3caa8c`](https://github.com/nark/WiredBot/commit/f3caa8c37b71999a70cc1641816382ee43933412))

- The log file lasts a day or 10 MB, not a minute ([`f0fbca2`](https://github.com/nark/WiredBot/commit/f0fbca2bb1b8ffb136c6835524e7ad11383e69ee))

- The application is stamped with the SDK it was built with, so macOS gives it the current window style ([`09862c1`](https://github.com/nark/WiredBot/commit/09862c1930d3d80602329d6d6f1e6e00439c9951))

- Uninstalling stays uninstalled, saving no longer creates a launch agent, and provider aliases are understood ([`8987bc0`](https://github.com/nark/WiredBot/commit/8987bc000651ce5680673c3da96a9419fd56d081))

- A board reply can be announced and summarised, the model no longer receives the command word, and the dead idleTimeout key is gone ([`6d8f9cb`](https://github.com/nark/WiredBot/commit/6d8f9cbe5f19d11ec377f2ba1546a6ce7364e54a))

- The Linux service uses standard folders, and the bot gets its licence and policy documents ([`cfb59a8`](https://github.com/nark/WiredBot/commit/cfb59a8c7cfd29f7e2746f175caf8c25019a8986))

- The server password is no longer written to the log at startup ([`8df8fd1`](https://github.com/nark/WiredBot/commit/8df8fd10177f6faee2aa6ca6f6fe200cb38fffa9))

- Nothing cached on disk, and a real check of the Anthropic key and model ([`cb0072d`](https://github.com/nark/WiredBot/commit/cb0072d2dfabc5b85c6f2edc7f7efc9645cfa9a1))

- The window opens at launch, the Live and Logs panes fit it, the others use its width ([`655dd6d`](https://github.com/nark/WiredBot/commit/655dd6de740680918c604f81f6df2483d56f2525))

- The bot's prompt reaches Claude ([`cad49ea`](https://github.com/nark/WiredBot/commit/cad49ea77f04f963aec1e48d3f389403e980243d))

- The model is told the length of a chat message, and a long reply ends on a sentence ([`7cc2201`](https://github.com/nark/WiredBot/commit/7cc2201f3fbd30eb68cb812825fa3d84f9f1eedf))

- The reply limit no longer cuts an Anthropic answer that follows thinking ([`1784a5d`](https://github.com/nark/WiredBot/commit/1784a5d01ff15ee58726c71cdf4c6e79243b5560))

- Read an Anthropic answer that starts with a thinking block ([`af43afe`](https://github.com/nark/WiredBot/commit/af43afe4ccc6e6d996c611c788939b4230b6070a))

- Saving reloads a bot started outside the application; the configuration is for its owner only ([`0bbd7a2`](https://github.com/nark/WiredBot/commit/0bbd7a2fcec9c2ddd170f76ffdff439fdd49d299))

- The LLM pane follows the provider that is selected ([`142c1a6`](https://github.com/nark/WiredBot/commit/142c1a63b3023b0362ddd7ed6cc0489e60829e37))

- A conversation with the bot ends when the user leaves ([`fd43123`](https://github.com/nark/WiredBot/commit/fd431238233fcf07fb59838a3ff7d8cdfd6852de))

- Private messages, upload announcements, and a server that is down at launch ([`10034ac`](https://github.com/nark/WiredBot/commit/10034ace4cd8d9125b4ea6bbb5e2cf2214d61bc4))

- Remember the server identity and refuse any other ([`d6e4c21`](https://github.com/nark/WiredBot/commit/d6e4c2133d6f30d30221714c1a0ca86297de8a4a))


### Documentation
- What to know before installing 3.0 beta 25 ([`1f6c3ae`](https://github.com/nark/WiredBot/commit/1f6c3aefe7f5047edbf0fc43c66844ffa33c0a5b))

- README brought up to date with beta 25 ([`76fce0c`](https://github.com/nark/WiredBot/commit/76fce0c3ec89d3500c2bed3057e78f1f50cf9a10))


### Features
- The application carries its Help Book and opens it from the Help menu ([`6ea480a`](https://github.com/nark/WiredBot/commit/6ea480a878c1b917d0c9a842c56441ebb2667ca5))

- The window takes the system look of macOS 26, like the client ([`660ac77`](https://github.com/nark/WiredBot/commit/660ac7772393e50ec78997a249d41021bb210351))

- A long reply is posted in several messages, and attached PDF and text files can be read ([`2b85f34`](https://github.com/nark/WiredBot/commit/2b85f340a5ef2f19792b7fd85d888162ea769daa))

- The bot knows where it is and what it just said ([`cc92458`](https://github.com/nark/WiredBot/commit/cc924585674276e0947ff0bf6b6fc3960bc5a27a))

- A new interface, with a live view to drive the bot ([`e003b08`](https://github.com/nark/WiredBot/commit/e003b086f0dcea93b878a4a8d29220d88b55e52c))

- Orders for a running bot, its live state, and attachments the model understands ([`0e315d8`](https://github.com/nark/WiredBot/commit/0e315d8d4621faf77253b837ddb4ac299f22f586))

- A setting lets the bot format its replies with light Markdown ([`99f40a2`](https://github.com/nark/WiredBot/commit/99f40a29e32264e75b023b0632ed95dc1fe9b482))

- The bot publishes its state, and the application shows it ([`6cee3d0`](https://github.com/nark/WiredBot/commit/6cee3d0c72e93363bd401f0e35280ab2fc713d4e))

- A Memory pane for the conversation settings ([`9058de0`](https://github.com/nark/WiredBot/commit/9058de0d8e2535abc56db02b765ac6717addf388))

- Conversations follow the account, and can be kept on disk ([`81dd7d2`](https://github.com/nark/WiredBot/commit/81dd7d2cef54c736435f6c5d03d60ae2a4e1513b))

- Post-quantum server identity, and one reconnection at a time ([`2f78483`](https://github.com/nark/WiredBot/commit/2f78483e68ae9952628da8d0279504d3af215b41))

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


