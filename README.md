# Lean

Small macOS browser shell around WKWebView. Personal tool, not a general-purpose browser.

## Build and run

    ./build.sh && open Lean.app

Needs the Swift toolchain (Command Line Tools are enough). No dependencies.

The code is split by how far it travels:

- `shared/`: used unchanged by every port. The scripts injected into pages (`shared/scripts/`)
  and the default keys and commands (`shared/defaults.json`).
- `Sources/Core`: Swift that both the macOS and the Linux app compile. Config, key sequences,
  `:` commands, typed addresses, the session format, themes, the notepad's Vim keys and file.
- `Sources/Lean`: the macOS app (AppKit, WKWebView). `linux/`: the Linux app (GTK 4, WebKitGTK).

Behaviour goes into `shared/` or `Sources/Core`; the platform folders only talk to the system.
`build.sh` runs `scripts/gen-shared.py`, which compiles `shared/` into
`Sources/Core/Shared.generated.swift` (not committed). Run that script once before a bare
`swift build` or before opening the package in an editor.

## Linux (early)

    ./linux/build.sh            # builds linux/out/lean
    ./linux/build.sh install    # copies it to ~/.local/bin and adds a launcher entry

Needs the Swift toolchain (from swift.org, or `swiftly`) and the GTK 4 and WebKitGTK 6 headers:
`sudo pacman -S gtk4 webkitgtk-6.0` on Arch and Omarchy, `sudo apt install libgtk-4-dev
libwebkitgtk-6.0-dev` on Debian and Ubuntu. The Swift runtime is linked into the program, so
`linux/out/lean` runs on machines without Swift; they need only GTK 4 and WebKitGTK 6.

It reads the same `~/.config/lean/config.json` and writes the same `session.json` as the Mac.
Site data is kept in `~/.local/share/lean`, the cache in `~/.cache/lean`. Super and Alt keys are
left to the window manager (Hyprland) and the page. On tiling window managers (Hyprland, sway,
niri and the like) Lean has no title bar; elsewhere a slim one in the theme's colours. On Omarchy,
`"theme": "omarchy"` takes the colours of the current Omarchy theme; `gr` picks up a theme change.

What each version has. A feature is finished when both have it; until then it gets a row with
"not yet" here, and its action says so in the status line.

| Feature | macOS | Linux |
| --- | --- | --- |
| Sidebar with project groups and folding | yes | yes |
| Tabs and their suspension (`liveTabs`) | yes | yes |
| Default keys: scrolling, tabs, projects, link hints, insert mode, find, copy and paste | yes | yes |
| Palette (`o` `O` `t` `T` `ge`) and command line (`:`) | yes | yes |
| Themes and fonts | yes | yes, plus `"theme": "omarchy"` |
| Notepad (`gn`) with its Vim keys | yes | yes |
| Ad blocking (`ga`) | yes | not yet |
| Session, Web Inspector | yes | yes |
| Settings window, key overview, random theme (`gC`) | yes | not yet |
| Panes (splits) | yes | not yet |
| MCP server for Claude Code | yes | not yet |
| Proton Pass, Passbolt | yes | not yet |
| Jira status, environment marks | yes | not yet |
| Downloads handling, paint mode, kittens | yes | not yet |

## Releases

A downloadable build is made on GitHub, not on a developer's Mac: Actions -> Release -> Run
workflow, or `gh workflow run release.yml` (`--ref <branch>` for another branch). It builds one
Mac app for Apple silicon and Intel (`LEAN_UNIVERSAL=1 ./build.sh`, which needs Xcode) and the
Linux program for x86_64 and arm64 (`linux/build.sh` on Ubuntu 24.04, Swift from swift.org checked
against its signature), and publishes them as one pre-release named after the version, with a
`SHA256SUMS` file. The notes carry the install steps for macOS, Omarchy and Arch, and Debian/Ubuntu. One commit gives one release; a second run on the same commit
fails because the tag exists. The release notes carry the install steps.

The app is signed ad hoc, not with a Developer ID, and is not notarised. Downloaded with
`gh release download` it opens directly; downloaded with a browser, macOS blocks it until
`xattr -dr com.apple.quarantine Lean.app` is run. See `docs/open-source.md`.

## Version

`build.sh` stamps each build with `v0.<number of commits>`, for example `v0.014`. The number rises
with every commit that is pushed and is the same on every Mac at the same commit. A `+`
means the build contains uncommitted changes; it is followed by the time of the build
(`v0.046+ 19:00`), so two such builds can be told apart. It is shown in the Lean menu, in About Lean and in
the title of the settings window. Rebuild after a pull or a commit to see the new number.

## Files

- `~/.config/lean/config.json` -- projects, URL rules, keys. Written with defaults on first run.
  Reload with `gr` or the menu.
- `~/.config/lean/session.json` -- open tabs and folded groups, restored on start.
- `~/.config/lean/mcp-token` -- bearer token of the MCP server (mode 600).

## Settings

Cmd+, (or `g,`) opens the settings window (`x` or `Esc` closes it; on the Keys page `/` goes to the
search field; in a text field `x` is typed and the first `Esc` only ends the edit); every change is written to `config.json` and applies at
once. Its Keys page lists every shortcut and lets you rebind the normal-mode keys. Projects and URL
rules are edited in the file itself (Cmd+Opt+, opens it).

## Syncing the config between Macs

Keep `config.json` in your dotfiles and link it into `~/.config/lean/`. Link the file, not the
folder (with GNU Stow: `stow --no-folding`), so `~/.config/lean/` stays a real folder and the
session, the MCP token and the Proton Pass session stay local. Lean writes through the link.
A config usually names internal hosts; think before putting it into a public repository.

## Config

- `projects[].rules[].pattern` -- substring tested against the URL; first match decides the sidebar group.
- `rules[].label` -- fixed name in the sidebar (useful for localhost ports).
- `rules[].url` -- makes the rule a quick-launch entry in the palette. One address, or a list
  (`"url": ["https://a/", "https://test.a/"]`) for one entry per address.
- `environments[]` -- kinds of system (`name`, `color`, `patterns`). The first one with a pattern
  found in a tab's host marks the tab with a coloured tag in the sidebar, in front of the address
  in the status line, and in the tab search. Defaults: `TEST` (`test.`, `-test`, `staging`,
  `stage.`, `dev.`, `-dev`, `demo`, `acceptance`, `sandbox`), `PROD` with no patterns (add your
  production host names) and `LOCAL` (`localhost`, `127.0.0.1`). `symbol` shows one character in
  place of the badge in the sidebar and tab search (`LOCAL` uses `⌂`). `axis` lets a tab carry
  more than one mark: marks on the same axis exclude each other, default axis `where`; give a
  platform mark such as `SHOP` the axis `what`.
- `liveTabs` -- number of tabs that keep a web view. Others are suspended and reload when selected.
- `sidebarWidth` -- sidebar width in points. Dragging the sidebar's right edge sets it.
- `noteWidth` -- width of the notepad in points (380).
- `noteFile` -- file of the notepad. Empty: `notes.md` in the config folder. A path (`~` allowed)
  puts the note elsewhere, for example into an Obsidian vault: `~/Vault/Lean.md`. Date codes as
  in `date` make one note a day: `~/Vault/Daily/%Y-%m-%d.md`. Missing folders are created.
- `adblock` -- block ads and trackers (on). See "Ad blocking" below.
- `adblockAllow` -- sites on which nothing is blocked, such as `["example.com"]` (subdomains
  included). `ga` adds and removes the current site.
- `jiraHost` -- issue tabs on this host show the Jira status in the sidebar.
- `groupIssuesByProject` -- issue tabs on `jiraHost` go into the group named like their key
  (`WEB-214` into `WEB`), default on. A group is created if no project has that name.
- `clusterTabs` -- inside a sidebar group, tabs of one kind are listed together: Jira issues, and
  tabs with the same rule label or host. Default on.
- `mcpPort` -- port of the MCP server on 127.0.0.1, `0` turns it off. Read at start only.
- `theme` -- a Ghostty theme name; `light:Name,dark:Name` follows the system appearance (macOS, or
  GNOME's `color-scheme` on Linux); `ghostty` uses the theme of your Ghostty config; `omarchy` the
  current Omarchy theme (its `ghostty.conf`); `random` picks another one at every start. On Linux
  the themes are looked for in `~/.config/lean/themes`, `~/.config/ghostty/themes` and
  `/usr/share/ghostty/themes`.
- `fontFamily`, `fontSize` -- font of sidebar and status line; `ghostty` uses Ghostty's `font-family`.
- `opacity` -- 0.3 to 1; below 1 the sidebar and status line show the blurred desktop.
- `scrollStep`, `smoothScroll`, `pageZoom`, `homepage`, `searchUrl`, `hintChars` -- as named.
- `autoSuspendMinutes` -- suspends tabs not shown for this long; 0 is off.
- `jiraStatusWhenSuspended` -- suspended Jira tabs keep the status from when they were last loaded.
- `paintPages` -- repaints every page in the theme colours. Crude: it overrides the page's colours.
- `accentFromProject` -- selection and loading bar take the current project's colour.
- `protonPass` -- turns on filling logins from Proton Pass (see below).
- `keys` -- key sequence to action. Notation: `j`, `gg`, `G`, `<C-d>`, `<Space>`, `<C-Tab>`, `<C-S-Tab>`.
  Entries are merged over the defaults; map a sequence to `"none"` to unbind it.
- `commands` -- command typed after `:` to action, see "Command line". Merged over the defaults;
  `"none"` removes one.

## Default keys (normal mode)

| Keys | Action |
|------|--------|
| `j` `k` | scrollDown, scrollUp |
| `d` `u` / `<C-d>` `<C-u>` | scrollHalfDown, scrollHalfUp |
| `gg` `G` | scrollTop, scrollBottom |
| `H` `L` | back, forward |
| `r` | reload |
| `J` `K` / `gt` `gT` / `<C-Tab>` `<C-S-Tab>` | nextTab, prevTab (visible tabs only); Ctrl+Tab also works in insert mode |
| `]` `[` | nextProject, prevProject |
| `x` `X` | closeTab, restoreTab |
| `<<` `>>` | moveTabUp, moveTabDown (inside the tab's group; dragging in the sidebar does the same) |

Dragging a tab onto another group, or between its tabs, moves it there for good, whatever its
address; the group is saved with the session. Dragging it back into its own group undoes that.
| `o` | open (current tab) |
| `O` `t` | openNewTab |
| `T` `<Space>` | tabSearch |
| `f` `F` | hints, hintsNewTab |
| `i` | insertMode |
| `/` | find (in page; `Enter` keeps the match, `Esc` closes) |
| `n` `N` | findNext, findPrev |
| `yy` | copyUrl |
| `p` `P` | pasteOpen, pasteOpenNewTab (URL or search text from the clipboard) |
| `ge` | editUrl |
| `gs` | toggleSidebar |
| `za` `zM` `zR` | toggleGroup, foldAll, unfoldAll |
| `gr` | reloadConfig |
| `gn` | notes (the notepad, see below) |
| `ga` | adblockSite (ads on the current site off or on again, see below) |
| `g,` | settings |
| `?` | showKeys (the settings window on its Keys page: every shortcut, with a search field) |
| `gl` `gL` | passFill, passTotp (Proton Pass login, one-time code) |
| `gd` `gD` | devTools, devConsole (Web Inspector: elements, console, network, sources) |
| `gX` | restartTab (new web process; for a page that hangs) |
| `gp` | togglePaint (pages in theme colours) |
| `gC` | randomTheme |
| `:` | command (command line, see below) |

Focusing a text field switches to insert mode; `Esc` returns to normal mode. `i` switches to it
by hand and stays there, for pages with keyboard shortcuts of their own; in insert mode only `Esc`,
Ctrl+Tab and the menu shortcuts are Lean's. The status line shows the mode as a filled block in
theme colours: green (palette 2) for NORMAL, blue (4) for INSERT, yellow (3) for HINT.
A page that cannot be loaded is replaced by a short error page. The tab keeps the address that
failed, so it can be edited (`ge`, or right arrow in the palette), and `r` loads it again.
In the palette: `<C-j>`/`<C-k>` or `<C-n>`/`<C-p>` move, `Enter` picks, `Esc` closes. Right arrow
at the end of the text, or `<C-y>`, puts the highlighted row's address into the field for editing.
Clicking a group header folds it. Clicking the status line opens the URL for editing.
Menu shortcuts: Cmd+T, Cmd+L, Cmd+K, Cmd+W, Cmd+R, Cmd+F, Cmd+G, Cmd+Shift+G (find, next, previous), Cmd+Shift+S (sidebar), Cmd+, (settings), Cmd+Opt+, (config file),
Cmd+Opt+I (developer tools), Cmd+Opt+C (console), Cmd+Shift+R (restart tab),
Cmd+Shift+T (reopen closed tab; the last 25 are kept, also across restarts).

## Command line

`:` opens a prompt, as in Vim. It lists the commands that start with what was typed; `Enter` runs
the highlighted one (the exact match is first), `Esc` closes, `<C-y>` completes the name.

| Command | Action |
|---------|--------|
| `:q` `:quit` `:wq` `:x` `:bd` `:tabc` `:tabclose` | closeTab |
| `:qa` `:qall` `:wqa` `:xa` | quit (Lean; the session is saved) |
| `:w` `:write` | saveSession |
| `:e` `:edit` `:o` `:open` | open; with an address or search text it goes there directly |
| `:tabnew` `:tabe` `:tabedit` `:t` | openNewTab, same |
| `:tabn` `:bn` / `:tabp` `:bp` | nextTab, prevTab |
| `:b` `:ls` `:buffers` `:tabs` | tabSearch |
| `:u` `:undo` | restoreTab |
| `:sp` `:split` / `:vs` `:vsplit` | splitDown, splitRight |
| `:close` / `:on` `:only` | closePane, closeOtherPanes |
| `:set` / `:so` `:source` | settings, reloadConfig |
| `:h` `:help` `:keys` | showKeys |
| `:note` `:notes` | notes |
| `:ads` `:adblock` | adblockSite |
| `:colo` `:colorscheme` | randomTheme |
| `:reload` `:back` `:forward` `:y` `:yank` | reload, back, forward, copyUrl |
| `:devtools` `:console` `:restart` | devTools, devConsole, restartTab |
| `:pass` `:totp` `:passbolt` | passFill, passTotp, passbolt |
| `:kittens` | kittens (for 5 seconds) |

Every action also works under its own name (`:foldAll`). Own commands go into `commands` in
`config.json`: the value is an action, for `open` and `openNewTab` optionally followed by an
address. `%s` in it stands for what is typed after the command.

    "commands": {
      "q": "quit",
      "issue": "openNewTab https://example.atlassian.net/browse/%s",
      "mail": "openNewTab https://mail.example.com/",
      "bd": "none"
    }

## Panes

The page area can be split, as in Ghostty or Vim. Each pane shows one tab; the focused pane has a
coloured outline, and the sidebar, keys and palette act on it.

| Keys | Menu shortcut | Action |
|------|---------------|--------|
| `<C-w>v` | Cmd+D | splitRight |
| `<C-w>s` | Cmd+Shift+D | splitDown |
| `<C-w>h` `j` `k` `l` | Cmd+Opt+Arrows | paneLeft, paneDown, paneUp, paneRight |
| `<C-w>w` | | paneNext |
| `<C-w>c` | Cmd+Opt+W | closePane (the tab stays open) |
| `<C-w>o` | | closeOtherPanes |

A new pane shows the most recently used tab that is not on screen, or a new tab. Selecting a tab
that is already on screen moves the focus to its pane. Clicking into a pane focuses it; dividers
can be dragged. At most 6 panes. The layout, including the divider positions and the focused
pane, is saved with the session and restored on start.

## Sidebar

`●` live tab, `○` suspended tab, `↻` loading, `✕` page not responding (restart it with `gX`). A suspended tab's title is dimmed; a Jira issue tab
keeps the filled dot in its status colour when suspended. Jira issue tabs show the status name in the
status colour. A thin bar on top of the page shows load progress.

## Claude Code (MCP)

Lean serves MCP on `http://127.0.0.1:<mcpPort>/mcp`. Tools: `list_tabs`, `read_page`, `open_url`,
`select_tab`, `close_tab`, `screenshot`. Register it in a project:

    claude mcp add --transport http lean http://127.0.0.1:8719/mcp \
        --header "Authorization: Bearer $(cat ~/.config/lean/mcp-token)"

Add `--scope user` to have it in every project. Lean must be running.

## Ad blocking

With `adblock` on (the default) Lean blocks ads and trackers with EasyList and EasyPrivacy. The
lists are downloaded from easylist.to on the first start and then once a week, converted into
WebKit's content blocker rules (`Sources/Core/Blocklist.swift`, shared with Linux) and compiled
by WebKit. WebKit applies them itself, before a request is sent; Lean does no work per page.

- **On the first start** blocking begins about ten seconds in, once the lists are downloaded and
  compiled. Later starts only look the compiled lists up (well under a millisecond).
- **`ga` on a site that breaks** turns blocking off for that site and its subdomains (stored in
  `adblockAllow`), `ga` again turns it back on. The lists are compiled again with the change,
  which takes about five seconds; the tab then reloads.
- **What is not blocked:** YouTube's own video ads (they come from the same servers as the
  videos), and the parts of the lists WebKit cannot express: regular expressions, script and HTML
  filters, procedural selectors. About 1,300 of 136,000 lines are left out.
- **Files:** `~/Library/Caches/Lean/adblock` holds the downloaded lists, the converted rules and
  WebKit's compiled store. Deleting the folder is safe; everything is fetched again.
- **Measured** (15 November 2026, MacBook, same build with `adblock` off and on): startup within
  about 30 ms either way, memory with six news sites open about 35 MB lower (1,320 instead of
  1,355 MB). Compiling takes about 2.4 s for EasyList and 1.9 s for EasyPrivacy, in the background.

The lists are © The EasyList authors (GPLv3 / CC BY-SA 3.0). Lean downloads them; it does not
ship them.

## Notepad

`gn` (or `:note`) opens a notepad at the right edge of the window and puts the cursor in it. The
text is one plain file, `~/.config/lean/notes.md` or the file named by `noteFile` (Settings ->
General -> Notepad file), saved a second after the last change and when the notepad closes or
Lean quits. With `noteFile` inside an Obsidian vault the note is an ordinary note there. The file can be edited elsewhere too; the notepad reads it again
when it gets the keys, unless something typed here is still unsaved. Nothing is read or built
before the notepad is first opened.

It has a small set of Vim keys. It is an imitation, not Vim: one register (the system
clipboard, so `yy` here and Cmd+V elsewhere work together), no counts, no text objects.

| Keys | |
|---|---|
| `h` `j` `k` `l`, `w` `b`, `0` `$`, `gg` `G` | move |
| `i` `a` `I` `A` `o` `O` | insert mode; `Esc` returns to normal mode |
| `x`, `dd`, `D`, `yy`, `p` `P` | delete, yank, paste; a yanked line is pasted as a line |
| `u`, `<C-r>` | undo, redo |
| `v`, `V` | select; then `y`, `d` or `x` |
| `Esc` (normal mode) | back to the page, the notepad stays open; `gn` returns to it |
| `q` | close the notepad |

Cmd+C, Cmd+V, Cmd+A and Cmd+Z work as in any text field, and Ctrl+Tab still switches tabs.
While the notepad has the keys, its mode (NORMAL, INSERT, VISUAL) is shown as a filled block
above the text, next to the file's name, and the status line hides the page's mode block until
the keys are back on the page. These keys are fixed; only
`gn` can be rebound.

## Proton Pass

With `protonPass` on, `gl` (or Cmd+Shift+L, which also works in insert mode) fills the login form
of the current page from Proton Pass, and `gL` (Cmd+Shift+O) fills the one-time code of the login
filled last in that tab (forgotten once the tab is on another host). Needs Proton's `pass-cli`
(`brew install protonpass/tap/pass-cli`).

How the vault is guarded:

- **Lean's own session.** The CLI session lives in `~/.config/lean/pass-session` and is encrypted
  with a key kept in the macOS Keychain and bound to Lean. Running `pass-cli` in a terminal finds
  no session, and other programs asking the Keychain for the key get a macOS prompt. A new
  build of Lean counts as another program: macOS asks for your Mac login password before it
  hands the key (and the access token, if you stored one) over. Lean says so in a window of its
  own first, naming the Keychain entry. Choose Always Allow in the macOS window, or it comes
  back at every use. Signing out on the timer or at quit never brings the macOS window up; if
  the key is out of reach then, Lean deletes the local session instead.
- **Sign-in.** If there is no session, `gl` says so and, when you agree, opens Proton's login page
  in the default browser; press `gl` again once it is confirmed. Only one sign-in waits at a
  time, for at most five minutes, and quitting Lean stops it. If it fails, a window shows what
  `pass-cli` reported (its error output, never its normal output); a failed vault read shows the
  reason in the status line.
- **Touch ID.** `passTouchId` (default on) asks for Touch ID or the login password before the vault
  is used; one confirmation holds for `passAuthMinutes` (5). Turning it off in the settings asks
  for Touch ID too. Editing `config.json` by hand does not: whoever can write that file already
  acts as you.
- **The CLI itself.** Before every start Lean checks that `pass-cli` is signed by Proton (Apple
  team `2SB5Z68H26`); anything else in its place is not started and gets no key.
- **Sign-out.** After `passLogoutMinutes` (60, `0` never) without a fill, and when Lean quits
  (`passLogoutOnQuit`). A session left behind by a crash is signed out at the next start once stale.
- While the CLI runs the key is in that process's environment, where other programs of the same
  user can read it: well under a second per vault call, but up to five minutes during a sign-in
  that waits for the browser. Lean is also not built with the hardened runtime. Against software
  running as you, the vault is therefore not protected; see `docs/open-source.md`.

Signing in without the web login: store a Proton personal access token in Settings → General →
"Set access token…". Lean then signs in by itself after Touch ID. A token is read-only if granted
as `viewer`, limited to the vaults you grant, expires, and can be deleted at any time. Create it
once in a terminal, signed in the normal way:

    pass-cli login
    pass-cli pat create --name lean --expiration 3m          # shows the token once
    pass-cli pat access grant --personal-access-token-name lean --vault-name "<vault>" --role viewer
    pass-cli logout

Token sessions end after two hours on Proton's side; Lean signs in again when needed.
`pass-cli pat renew` issues a new token when it expires, `pass-cli pat delete` revokes it.

- The CLI lists titles only, so Lean finds the login by title: one match fills at once, otherwise
  you pick from the palette (type to filter all logins). The best 12 title matches are looked up
  first, so they show their user name and whether they are saved for this site; the same happens
  for the top rows once you type a filter.
- Before filling a password or a one-time code, the item's saved URLs are compared with the page:
  the host must be the saved one or a subdomain of it (`www.` is ignored). A login saved for
  `accounts.example.com` therefore asks on `example.com`, and one for `a.github.io` asks on
  `b.github.io`. A mismatch or an unencrypted page asks first.
- The fill script checks the host and scheme of the document it runs in and fills nothing if the
  page is no longer the one that was approved.
- Lean keeps titles in memory for 15 minutes and stores nothing. Passwords are not reachable
  through the MCP server.
- Not covered: forms inside iframes, saving new logins, passkeys.

## Passbolt (hand-off, no vault access)

`gb` or Cmd+Shift+P copies the current site's host name and opens `passboltUrl` in `passboltApp`
(default Microsoft Edge, optional `passboltProfile` such as `Profile 4`), where the Passbolt
extension lives. Paste the name into Passbolt's search, copy the password, return to Lean and
paste. Lean wipes the clipboard `clipboardClearSeconds` (default 30) after you return, unless it
has changed again. Lean holds no Passbolt key and cannot read the vault.

## Benchmark

    python3 bench/bench.py --live     # memory of the browsers running right now; opens nothing
    python3 bench/bench.py --quick    # Lean's startup time, 3 runs with a local page

The full comparison:

    python3 bench/bench.py                       # Lean, Edge, Chrome, Comet, Safari
    python3 bench/bench.py --browsers lean,edge --runs 10

Measures startup (launch until a local page fires `load`) and memory (physical footprint of the
process tree after opening `bench/urls.txt`). Every run uses a throwaway profile, except Safari:
it has none, so it runs with your real profile and must not be running when the benchmark starts. Results are
written to `bench/results/`.

## Security

    ./scripts/security-check.sh        # are macOS and WebKit current, is the setup locked down
    python3 scripts/security-test.py   # attacks a throwaway Lean; run after changing Mcp, Scripts or Pass
    git config core.hooksPath scripts/hooks   # once per clone: scan every commit for secrets (gitleaks)

`security-test.py` opens a Lean window with a fresh profile for a few seconds and checks that the
MCP endpoint refuses requests without the token, from web pages and under a foreign host name,
that it is not reachable from the network and opens http(s) only, that a page cannot see Lean's
scripts, and that the guards in the code are still there. `--with-pass` also checks that
`pass-cli` has no session outside Lean. It exits with 1 if a check fails.

The advanced part (`endpoint+`, `page+`, `files+`) tries look-alike host names such as
`127.0.0.1.evil.example`, the token in any other form, oversized and deeply nested requests,
nonsense tool arguments, connections held open and connection floods, and loads a hostile page
that breaks the JavaScript built-ins, fakes Lean's functions, opens pop-ups, uses a stolen token
and jumps to local files. The whole run takes about 40 seconds.

Lean uses the system WebKit, so engine fixes arrive only with macOS and Safari updates; the script
reports pending updates and checks the MCP listener and token file.

## Website

`site/` holds leanbrowser.dev. Preview with `node site/dev.mjs`; deployment, the alpha requests, the
email address and Ko-fi are described in `site/README.md`. `docs/open-source.md` lists what has to
happen before the code is made public.

## Not implemented

Passkeys, extensions (including Passbolt), history, bookmarks, blocking YouTube's own video ads,
private windows, self-signed certificate override.
