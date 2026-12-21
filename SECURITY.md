# Security Policy

## Supported Versions

Only the latest release of WiredBot receives security fixes.

| Version | Supported |
|---------|-----------|
| 3.0.x   | ✅        |
| < 3.0   | ❌        |

## Reporting a Vulnerability

**Do not open a public GitHub issue for security vulnerabilities.**

Please use [GitHub Private Vulnerability Reporting](https://github.com/nark/WiredBot/security/advisories/new) to report security issues confidentially. This keeps the disclosure private until a fix is available.

A problem in the protocol, the cryptography or the connection code belongs to the library: report it to [WiredSwift](https://github.com/nark/WiredSwift/security/advisories/new) instead. If you are not sure where it belongs, report it here.

### What to include

- A clear description of the vulnerability
- Steps to reproduce (proof-of-concept code if applicable)
- Affected versions, operating system and language model provider
- Estimated impact (data exposure, denial of service, messages sent in the name of the bot, etc.)

### What to expect

| Step | Timeline |
|------|----------|
| Acknowledgement | Within 72 hours |
| Triage & severity assessment | Within 7 days |
| Patch + coordinated disclosure | Within 90 days |

You will be credited in the release notes and GitHub Security Advisory unless you request otherwise.

## Attack Surface

WiredBot is a client: it connects to the server its configuration names and reads what the users of that server write. The protocol and the cryptography are implemented by [WiredSwift](https://github.com/nark/WiredSwift); a defect there is reported to that repository. What is specific to the bot:

- **Text from other people reaches a language model** — chat lines, private messages, board posts and, when allowed, attached pictures and documents are sent to the provider the configuration names. A local provider keeps them on the machine; a hosted one receives them. Anything that lets a user of the server make the bot act outside what its configuration allows is in scope.
- **Secrets in the configuration** — the server password and the provider's API key live in the configuration file, which must be readable by the bot's account only. They are not written to the log.
- **Server identity** — the identity of the server is recorded at the first connection and checked at each later one; the record is kept in the bot's state folder.
- **Conversation memory** — off by default. When it is on, conversations are written to the state folder in plain files.
