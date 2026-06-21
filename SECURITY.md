# Security Policy

## Supported versions

Zwitsch is released from the default branch, and security fixes are applied
there. The latest release and the current `main` branch are supported. Older
tagged releases do not receive backported fixes.

| Version       | Supported |
| ------------- | --------- |
| 1.0 (current) | Yes       |
| Older         | No        |

## Reporting a vulnerability

Please do not report security issues through public GitHub issues, pull
requests, or discussions.

Instead, report them privately by email to:

**dennis@init-4.de**

Please include as much of the following as you can:

- A description of the issue and its potential impact.
- The affected version of Zwitsch and your macOS version.
- Step-by-step instructions to reproduce the problem.
- Any proof-of-concept code, logs, or screenshots that help.

## What to expect

- We aim to acknowledge your report within a few business days.
- We will investigate, keep you informed of progress, and let you know once a
  fix is available.
- Please give us a reasonable amount of time to address the issue before any
  public disclosure. We are happy to credit you in the release notes once the
  fix has shipped, unless you prefer to remain anonymous.

## Scope notes

Zwitsch runs locally as a non-sandboxed menu bar agent. It reads and writes
Markdown profiles under
`~/Library/Application Support/de.init4.Zwitsch/` and activates the selected
profile by writing to `~/.claude/CLAUDE.md`. Reports that concern how the app
handles these files, performs atomic writes and backups, or detects external
changes are especially relevant.
