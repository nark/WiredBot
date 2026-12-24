# Contributing to WiredBot

Thank you for your interest in contributing to WiredBot, the bot of the Wired 3 suite.

## Before you start

- Search the [issues](https://github.com/nark/WiredBot/issues) to see whether the subject is already open.
- For a change of behaviour or a new feature, open an issue first so that the approach can be agreed on.
- Security problems are not reported in public issues: see [SECURITY.md](SECURITY.md).

## Building and testing

```bash
git clone https://github.com/nark/WiredBot.git
cd WiredBot
swift build
swift test
```

On Linux the build needs the development packages of zlib, lz4, OpenSSL and SQLite, and the flag `-Xswiftc -DGRDBCUSTOMSQLITE`; the README gives the exact commands. The Mac application is built with `Scripts/build-wired-bot-app.sh`.

To try a change, run the bot in the foreground against a server you control, with a configuration and an account made for the test:

```bash
swift run WiredBot run --config ./wiredbot.json --foreground --verbose
```

Never commit a configuration file that holds a password or an API key.

## Pull requests

- Branch from `main`, one subject per pull request.
- Add or update tests for what you change; `swift test` must pass on macOS and on Linux.
- Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `chore:` …): the changelog is generated from them.
- A dependency added or removed goes in `Scripts/licences/components.json`; then run `python3 Scripts/third-party-licences.py update` after `swift package resolve`. CI fails when a dependency is missing from `THIRD_PARTY_LICENSES.txt`.
- Update the README when a configuration key, a command or a default changes.

## Code of conduct

This project follows the [code of conduct](CODE_OF_CONDUCT.md).

## License

By contributing, you agree that your contributions are distributed under the project's [BSD license](LICENSE).
