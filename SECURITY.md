# Security

Lean shows logged-in pages, runs Safari extensions such as Proton Pass, and serves a local MCP
server for Claude Code. A weakness in any of these matters, so please report it privately.

## Reporting

Write to hello@leanbrowser.dev, not to a public issue. Say:

- the version (Lean menu, or the window title, for example `v0.210`) and macOS or Linux,
- what an attacker can do, and from where (a web page, another local program, an extension),
- how to reproduce it.

You get an answer from the person who writes the code. Please give a fix time before you publish.

## What counts

- The MCP server: it must bind to 127.0.0.1 only, require its token, and refuse requests with an
  `Origin` header or a foreign `Host`.
- Lean's page scripts: they run in an isolated content world, and a page must not reach Lean's
  functions or its message handler. The one script in the page world is
  `shared/scripts/google-docs.js`, on docs.google.com only.
- Extensions: native messages are dropped unread, and the MCP tools refuse extension pages.
- Files: `~/.config/lean` is readable by its owner only; downloads carry the quarantine attribute.

`python3 scripts/security-test.py` attacks a throwaway Lean on these points; a report that comes
with a failing check in it is the easiest to act on.

## What does not

Lean uses the system WebKit (macOS) or WebKitGTK (Linux). Bugs in the engine itself go to Apple or
the WebKitGTK project; they are fixed by system updates, not by Lean.

Only the newest release gets fixes.
