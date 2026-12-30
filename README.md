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

On Arch and Omarchy each release also has a pacman package, `lean-browser-<version>-1-x86_64.pkg.tar.zst`:
`sudo pacman -U` on it installs `lean` in `/usr/bin` with its launcher entry and dependencies.
`linux/arch/aur` holds an AUR package, `lean-browser-bin`, that downloads the same program from a
release; `python3 linux/arch/update-aur.py [v0.<n>]` points it at a release (newest by default) and
writes the checksums from its `SHA256SUMS`. It is not on the AUR yet, and could only be while the
repository's releases are public.

Needs the Swift toolchain (from swift.org, or `swiftly`) and the GTK 4 and WebKitGTK 6 headers:
`sudo pacman -S gtk4 webkitgtk-6.0` on Arch and Omarchy, `sudo apt install libgtk-4-dev
libwebkitgtk-6.0-dev` on Debian and Ubuntu. The Swift runtime is linked into the program, so
`linux/out/lean` runs on machines without Swift; they need only GTK 4 and WebKitGTK 6.

On Ubuntu 24.04 and later, WebKit's sandbox needs an AppArmor profile, or Lean stops at start with
`bwrap: setting up uid map: Permission denied`. `linux/apparmor-lean` is the profile Ubuntu ships
for its own WebKit browser (it allows user namespaces and nothing else); `build.sh install` says
when it is missing:

    sudo cp linux/apparmor-lean /etc/apparmor.d/lean && sudo apparmor_parser -r /etc/apparmor.d/lean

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
| Ad blocking (`ga`) | yes | yes |
| Skipping YouTube's video ads (`adblockYouTube`) | yes | yes |
| Sharp Google Docs (`sharpGoogleDocs`) | yes | yes |
| Downloads into group folders, downloads palette (`gf`), save (`gS`) | yes | yes |
| Session, Web Inspector | yes | yes; `gD` opens the inspector, not its console: WebKitGTK has no call for that, Ctrl+Alt+C in the inspector shows it |
| Counts, marks, visual mode, `^`, `gi`, `gu`/`gU`, `yf`, `g]`/`g[` | yes | yes |
| Settings window (`g,`), key overview (`?`), random theme (`gC`) | yes | yes; without the options of what Linux lacks (extensions) |
| Panes (splits) | yes | yes; the shortcuts are on other Ctrl keys than the Mac's, see below |
| Workspaces, each in its own colour | yes | yes; a right click on a chip offers rename, close and new in the palette; the tab search tags every row with its workspace in the chip's colour |
| MCP server for Claude Code | yes | yes; `screenshot` gives PNG |
| Safari extensions (Proton Pass) | yes (macOS 15.4+) | no: WebKitGTK has no extension support |
| Passbolt hand-off | yes | yes; `passboltApp` is an application name, a .desktop id or a command |
| Tab clusters (`clusterTabs`), issue groups (`groupIssuesByProject`), timed suspension (`autoSuspendMinutes`) | yes | yes |
| Load progress bar, `↻` and `✕` in the sidebar | yes | yes |
| Camera and microphone for video calls (Google Meet): Lean asks once per site and device, the answer holds until it quits | yes | no: refused |
| `accentFromProject`, `opacity` | yes | yes; `opacity` needs a compositor (Hyprland), which also does the blur |
| Mouse: dragging tabs and the sidebar edge, folding a group or editing the URL by click | yes | yes |
| Menu shortcuts | Cmd | Ctrl, see below; no menu bar |
| Jira status, environment marks, page frame for test and production systems | yes | yes |
| Paint mode, kittens | yes | yes |
| Clear cache of the current site (`gc`) | yes | yes |
| Sign for a tab that is playing, `gm` `gM`, videos going on where they were (`resumeMedia`) | yes | yes, also in embedded players |
| Closing duplicate tabs (`noDuplicates`), once-only sites | yes | yes; the duplicate sign is `◫` |
| Moving sidebar groups (`zk` `zj`, dragging a header, `:grouporder`) | yes | yes |
| Zoom per site (`zi` `zo` `zz`, Cmd++, Cmd+-, Cmd+0, Cmd and scroll wheel) | yes | yes; Ctrl++, Ctrl+-, Ctrl+0 and Ctrl with the scroll wheel |
| Jira search (`gj`, `:jira`), Jira issues in the tab search | yes | yes |
| Status of all issue tabs at once (`gJ`, `:jirastatus`) | yes | yes |
| Confluence search (`gk`, `:confluence`), Confluence pages in the tab search | yes | yes |
| MirACLe: ticket status, search (`gK`, `:miracle`), tickets and pages in the tab search | yes | yes |
| Search across the settings window | yes | yes |
| Past messages of the status line (`g<`, `:messages`) | yes | yes |
| List of the closed tabs (`gx`, `:closed`) | yes | yes |
| Marks for new keys and commands | status line, Keys page, menu | status line, Keys page |
| Opening links from other programs (default browser; on Linux also `lean <url>`) | yes; `:defaultbrowser` or the Lean menu asks macOS to make Lean the default | yes; `:defaultbrowser` runs `xdg-settings` for Lean's launcher entry; a running Lean takes the address into a new tab |

Linux has the Mac's menu shortcuts on Ctrl: Ctrl+T, Ctrl+L, Ctrl+K, Ctrl+R, Ctrl+F, Ctrl+G,
Ctrl+Shift+G, Ctrl+Shift+S, Ctrl+Shift+T, Ctrl+Shift+R, Ctrl+Shift+P for Passbolt, Ctrl+, for the
settings, Ctrl+Shift+I for the developer tools, and Ctrl++ (or Ctrl+=), Ctrl+- and Ctrl+0 for the
zoom of the current site.
The pane shortcuts cannot be the Mac's: Ctrl+D is `<C-d>` (half a page down), Alt belongs to the
window manager and Ctrl with the arrows moves by word in a text field. Linux has Ctrl+Shift+B to
split right, Ctrl+Shift+E to split down (as in Ghostty on Linux), Ctrl+Shift+H, J, K and L to focus
the pane to the left, below, above or to the right, and Ctrl+Shift+X to close the pane.
They also work in insert mode. In normal mode a sequence bound in `keys` wins, except over the
Ctrl+Shift shortcuts: key names leave Shift out, so Ctrl+Shift+P would be `<C-p>`. Ctrl+W is not
one of them: it starts the pane keys, and in a text field a Vim hand types it to delete a word.

## Releases

A downloadable build is made on GitHub, not on a developer's Mac: Actions -> Release -> Run
workflow, or `gh workflow run release.yml` (`--ref <branch>` for another branch). It builds one
Mac app for Apple silicon and Intel (`LEAN_UNIVERSAL=1 ./build.sh`, which needs Xcode) and the
Linux program for x86_64 and arm64 (`linux/build.sh` on Ubuntu 24.04, Swift from swift.org checked
against its signature), packs the x86_64 program for Arch and Omarchy (`linux/arch/PKGBUILD`, made
with makepkg in an Arch container and installed there as a test; `sudo pacman -U` installs it with
GTK 4 and WebKitGTK), and publishes them as one pre-release named after the version, with a
`SHA256SUMS` file. The notes carry the install steps for macOS, Omarchy and Arch, and
Debian/Ubuntu. One commit gives one release; a second run on the same commit fails because the tag
exists.

The app is signed ad hoc, not with a Developer ID, and is not notarised. Downloaded with
`gh release download` it opens directly; downloaded with a browser, macOS blocks it until
`xattr -dr com.apple.quarantine Lean.app` is run. See `docs/open-source.md`.

## Version

`build.sh` stamps each build with `v0.<number of commits>`, for example `v0.014`. The number rises
with every commit that is pushed and is the same on every Mac at the same commit. A `+`
means the build contains uncommitted changes to the app (other files, such as a new benchmark
result, do not count); it is followed by the time of the build
(`v0.046+ 19:00`), so two such builds can be told apart. The version is shown in the Lean menu, in About Lean and in
the title of the settings window. Rebuild after a pull or a commit to see the new number.

## Files

- `~/.config/lean/config.json` -- projects, URL rules, keys. Written with defaults on first run.
  Reload with `gr` or the menu.
- `~/.config/lean/session.json` -- open tabs and folded groups, restored on start.
- `~/.config/lean/downloads.json` -- the list behind `gf` (mode 600).
- `~/.config/lean/marks.json` -- the marks `A`-`Z` (mode 600); read when a mark is first used.
- `~/.config/lean/mcp-token` -- bearer token of the MCP server (mode 600).

## Settings

Cmd+, (or `g,`) opens the settings window (`x` or `Esc` closes it; on the Keys page `/` goes to the
search field, on the Commands page too; in a text field `x` is typed and the first `Esc` only ends the edit); every change is written to `config.json` and applies at
once. The search field at the top looks through all pages: it dims what does not match, shows the
first page with a match, and Return goes to the next one (`/` puts the cursor there).
Its Keys page lists every shortcut and lets you rebind the normal-mode keys. The Commands page (macOS) lists every `:`
command with all its names, what it does and the words it takes, own ones from `commands` in the accent colour. Projects and URL
rules are edited in the file itself (Cmd+Opt+, opens it).
On Linux it is Ctrl+, or `g,`; the Style page there also offers the current Omarchy theme, and themes
are the Ghostty theme files found in the folders listed under `theme`.

## Syncing the config between Macs

Keep `config.json` in your dotfiles and link it into `~/.config/lean/`. Link the file, not the
folder (with GNU Stow: `stow --no-folding`), so `~/.config/lean/` stays a real folder and the
session and the MCP token stay local. Lean writes through the link.
A config usually names internal hosts; think before putting it into a public repository.

## Config

- `projects[].rules[].pattern` -- substring tested against the URL; first match decides the sidebar group.
- `rules[].label` -- fixed name in the sidebar (useful for localhost ports).
- `rules[].url` -- makes the rule a quick-launch entry in the palette. One address, or a list
  (`"url": ["https://a/", "https://test.a/"]`) for one entry per address.
- `environments[]` -- the marks for test, production and local systems; see "Marks for test and
  production systems" below.
- `liveTabs` -- number of tabs that keep a web view. Others are suspended and reload when selected.
- `sidebarWidth` -- sidebar width in points. Dragging the sidebar's right edge sets it.
- `noteWidth` -- width of the notepad in points (380).
- `noteFile` -- file of the notepad. Empty: `notes.md` in the config folder. A path (`~` allowed)
  puts the note elsewhere, for example into an Obsidian vault: `~/Vault/Lean.md`. Date codes as
  in `date` make one note a day: `~/Vault/Daily/%Y-%m-%d.md`. Missing folders are created.
- `adblock` -- block ads and trackers (on). See "Ad blocking" below.
- `adblockAllow` -- sites on which nothing is blocked, such as `["example.com"]` (subdomains
  included). `ga` adds and removes the current site.
- `adblockYouTube` -- skip YouTube's video ads (on; needs `adblock`). See "Ad blocking" below.
- `sharpGoogleDocs` -- Google Docs draws documents at half the resolution for WebKit browsers,
  blurry on a sharp screen, also when a document is embedded in another site. With this on (the
  default) Lean tells docs.google.com, and only it, that the browser is Chrome, and documents are
  drawn sharp. This is the one script of Lean's that runs in the page's own world: it changes the
  browser name the page reads and holds nothing else of Lean. See "Security".
- `adblockOnYouTube` -- let the lists block on YouTube too (off: YouTube stops playback when it notices an ad blocker; the video ads are skipped instead). See "Ad blocking" below.
- `downloadsByGroup` -- a download from a tab in a project group goes to a folder named after the
  group in Downloads (`~/Downloads/AUA/`), default on; tabs in "Other" download to Downloads
  itself. `projects[].downloads` gives a group its own folder instead (`"~/Work/AUA/Downloads"`).
- `jiraHost` -- issue tabs on this host show the Jira status in the sidebar.
- `jiraSearch` -- in the tab search (`T`, Cmd+K, `Space` on a page without a video), text after the prefix `j ` is looked up in Jira: `j checkout`,
  `j WEB-214` (off). Only what follows the prefix is sent, once the typing pauses, to the issue picker of `jiraHost`, with the
  Jira cookies of Lean's own store; redirects are refused. Text without the prefix is never sent anywhere. The issues come
  under the tabs with a `◇`; Return opens one in a new tab. Without a sign-in at Jira nothing is asked.
  An assignee in front of the text finds only their issues: `j @me checkout`, `j @anna checkout`,
  `j @"Anna Huber" checkout`, or the assignee alone (`j @me`), newest first. A name is a Jira user's full name, email
  or account ID; it is sent in the body of a JQL search (a POST), never in an address, so it stays out of the server's
  access logs. `@me` with a text stays with the issue picker and names no one: Jira knows you by your sign-in.
- `confluenceHost` -- where Confluence is, with its path where it has one: `wiki.example.com`, `example.atlassian.net/wiki`.
  Empty: with a `jiraHost` at atlassian.net, the wiki of that site is used.
- `confluenceSearch` -- in the tab search, text after the prefix `c ` is looked up in Confluence: `c release plan` (off). It
  works like `jiraSearch`: only what follows the prefix is sent, once the typing pauses, to Confluence's search, with the
  cookies of Lean's own store; redirects are refused. The pages and blog posts come under the tabs with a `▤` and the name
  of their space; Return opens one in a new tab.
- `miracleHost` -- where MirACLe is (tickets and pages in one program): `miracle.example.com`. Ticket tabs
  (`/#ticket/WEB-214`) are then treated like Jira issues: status in the sidebar, group of their project, overview, `gJ`,
  `:filter open`. MirACLe's statuses count as to do (In Klärung, Offen), in progress (In Arbeit, Im Test, Bereit für Live)
  and done (Geschlossen). Each ticket and page also counts as a page of its own for `noDuplicates`.
- `miracleSearch` -- in the tab search, text after the prefix `m ` is looked up in MirACLe: `m checkout`, `m WEB-214` (off).
  It works like `jiraSearch`: only what follows the prefix is sent, once the typing pauses, with the cookies of Lean's own
  store; redirects are refused. Tickets (`◇`, with their status) and pages (`▤`) come under the tabs. For tickets, MirACLe's
  own search words work (`m bugs offen`), and so does a person in front: `m @me offen`, `m @"Anna Huber" checkout`. MirACLe
  only takes the text in the address, so a name typed there can end up in that server's access log.
- `groupIssuesByProject` -- issue tabs on `jiraHost` and `miracleHost` go into the group named like their key
  (`WEB-214` into `WEB`), default on. A group is created if no project has that name.
- `clusterTabs` -- inside a sidebar group, tabs of one kind are listed together: Jira issues, and
  tabs with the same rule label or host. Systems with a mark go local, test, live (marks named
  `LOCAL`; `TEST`, `DEV`, `STAGING` and the like; `PROD` or `LIVE`); Jira issues and pages without
  such a mark keep their place. Default on.
- `mcpPort` -- port of the MCP server on 127.0.0.1, `0` turns it off. Read at start only.
- `theme` -- a Ghostty theme name; `light:Name,dark:Name` follows the system appearance (macOS, or
  GNOME's `color-scheme` on Linux); `ghostty` uses the theme of your Ghostty config; `omarchy` the
  current Omarchy theme (its `ghostty.conf`); `random` picks another one at every start. On Linux
  the themes are looked for in `~/.config/lean/themes`, `~/.config/ghostty/themes` and
  `/usr/share/ghostty/themes`.
- `fontFamily`, `fontSize` -- font of sidebar and status line; `ghostty` uses Ghostty's `font-family`.
- `opacity` -- 0.3 to 1; below 1 the sidebar and status line show the blurred desktop.
- `frameWidth` -- width in points of the frame around a page on a test or production system,
  0 to 12, default 3; 0 turns the frame off. Also in Settings, Style.
- `frameColors` -- colour of that frame per mark, such as `{"PROD": "#ff0000"}`; a mark without
  an entry has the frame in its own colour. Also in Settings, Style.
- `scrollStep`, `smoothScroll`, `pageZoom`, `homepage`, `searchUrl`, `hintChars` -- as named.
- `autoSuspendMinutes` -- suspends tabs not shown for this long; 0 is off.
- `noDuplicates` -- opening a page that is open already in the same workspace shows its tab instead of making a second one (off). The same page
  means the same Jira issue or MirACLe ticket, whatever the address looks like, or the same address without a trailing slash and without the
  part after `#` (a route such as `#/list` counts, and on `miracleHost` every part after `#`). In the part after `?`, a number against caching (`_dc`, `_`) and
  a parameter without a value do not count either, so `/admin/` and `/admin/?_dc=17&perspective=` are one page. It covers `t`, `o`, quick-launch entries, clicked links that open a tab,
  Cmd-click, `X` and Claude Code's `open_url`. Each workspace counts for itself: the same page may be open in two
  workspaces, and `:dedupe` and the `⧉` look at the workspace on screen only; `:dedupe ws` looks at all workspaces together. Opening the page again within a few seconds makes the
  second tab. Picked in the search (`t`, `T`, Cmd+T; on the Mac), a page that is open in another workspace is
  shown there too, unless that workspace is hidden, and a quick-launch entry also finds its app where it has moved on: `/admin` finds the tab at `/admin/login`. The
  entry of a whole site (its start page, in a rule without a `label`) still opens the start page. Not covered: a link followed inside a tab, and tabs restored at start.
  With or without the setting, tabs that show a page twice carry a `⧉` in the sidebar (`duplicate` in `list_tabs`), and
  `:dedupe` closes the extra ones: of each page the tab on screen stays, else a live one, else the one used last; `X`
  brings a closed one back. `:dedupe ws` does so over all workspaces: of a page open in several, the tab in the workspace on
  screen stays. A workspace hidden with `:wshide` is left alone while it is off screen. On Linux the sign is `◫`, as `⧉` is missing from common Linux fonts.
- `singleTab` -- sites that are to be open in one tab only, such as `["web.whatsapp.com"]`, written like `keepAlive`. Opening
  one that is open already (`t`, `o`, a quick-launch entry, Cmd-click, `X`, Claude Code's `open_url`) shows its tab and says
  so in the status line. A link the page itself follows and tabs restored at start are not checked. `singleTabOn: false`
  turns the rule off and keeps the list.
- `insertByHand` -- sites where a focused text field does not switch to insert mode. Spreadsheets and editors keep
  the keyboard in a hidden field all the time, so `gw` would be typed into a cell. There `i` switches to insert mode and
  `Esc` back (the field keeps the focus, so the sheet's arrow keys still work); in normal mode no key that types or
  deletes reaches the page, while arrows, Return, Tab and Cmd shortcuts do. Written like `keepAlive`; on the Mac the
  address of the frame with the field counts too. Default: Excel, Word and PowerPoint on the web
  (`officeapps.live.com`, `*.cloud.microsoft`, SharePoint and OneDrive documents), Google Sheets, Docs and Slides,
  and WhatsApp (`web.whatsapp.com`, which puts the cursor into its message box with every chat);
  `[]` turns it off.
- `keepAlive` -- sites whose tabs are never suspended, such as `["web.whatsapp.com", "youtube.com"]`. A domain covers its
  subdomains; an entry with a slash matches as part of the address (`"example.com/chat"`). Write the host the site
  really runs on, as the address bar shows it: Gmail is `mail.google.com` (or `google.com`), not `gmail.com`. Such tabs
  stay live once they were opened, in addition to `liveTabs`; each costs its memory. On the Mac their pages also keep
  running off screen and while the window is covered: otherwise WebKit freezes the page of a tab that was not shown
  for four minutes, and a chat or dashboard catches up only when shown again, which looks like a reload. Such a page
  counts as visible for itself (not as focused), so it also keeps drawing and costs some CPU. After a restart a tab loads when first selected.
  When a tab loses its page without being asked (suspended by `liveTabs` or `autoSuspendMinutes`, or its page process
  ended by the system), the reason is in the messages (`g<`).
- `closedTabs` -- how many closed tabs are kept for `X` and the list on `gx`, 0 to 500, default
  25; 0 keeps none. They are kept over a restart. Also in Settings, Tabs.
- `bookmarksInSearch` -- the tab search lists the bookmarks below the tabs (off). Bookmarks have
  no bar and no menu: `:bm keywords` saves the page, `:bo text` opens one, and in the tab search
  `b ` and a text looks through them. Rows carry the marks for test, production and local
  systems as tabs do. They are kept in `bookmarks.json` next to the config, readable by you only.
  macOS only so far.
- `resumeMedia` -- a longer video goes on where it was after a reload or restart (on). See "Tabs that play something".
- `jiraStatusWhenSuspended` -- suspended Jira and MirACLe tabs keep the status from when they were last loaded, in the sidebar and in the overview; off, they show none and the overview puts them under No status.
- `paintPages` -- repaints every page in the theme colours. Crude: it overrides the page's colours.
  Video players (`player` in the class or id) and YouTube's hover layers keep their own background,
  so nothing that lies over a video or a thumbnail turns opaque.
- `accentFromProject` -- selection and loading bar take the current project's colour.
- `extensions` -- Safari web extensions to load, as paths to the app that contains one (see below).
- `extensionsOff` -- where extensions get no access, so a password manager shows nothing there, such as
  `["projects", "TEST", "LOCAL", "example.com"]`: `projects` (every address that belongs to a project), a project's
  name, a mark from `environments`, a domain, or a part of an address with a slash in it.
- `extensionsInspectable` -- off. On, the extensions' background pages and popups appear in Safari's Develop menu under Lean (Safari > Settings > Advanced > Show features for web developers), to see why an extension fails. Only for debugging; read at start.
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
| `H` `L` / `<C-o>` `<C-i>` | back, forward |
| `gu` `gU` | urlUp, urlRoot (one level up in the address; the site's start page) |
| `g]` `g[` | nextPage, prevPage (the page's own "next" and "previous" link) |
| `r` `R` | reload, hardReload (loads the page anew from the site, without the cache; nothing is deleted, `gc` clears the site's cache) |
| `J` `K` / `gt` `gT` / `<C-Tab>` `<C-S-Tab>` | nextTab, prevTab (visible tabs only); Ctrl+Tab also works in insert mode |
| `<` `^` `<C-6>` | lastTab (the tab used before this one; again to return) |
| `]` `[` | nextProject, prevProject |
| `x` `X` | closeTab (then shows the tab you were on before), restoreTab |
| `<<` `>>` | moveTabUp, moveTabDown (inside the tab's group; dragging in the sidebar does the same) |

Dragging a tab onto another group, or between its tabs, moves it there for good, whatever its
address; the group is saved with the session. Dragging it back into its own group undoes that.
| `o` | open (current tab) |
| `O` `t` | openNewTab |
| `gB` | blankTab (a new tab with an empty page, `about:blank`) |
| `T` | tabSearch |
| `<Space>` | playPauseHere (plays or pauses the video of the page in front, also in an embedded player; on a page without a video, the tab search) |
| `f` `F` `yf` | hints, hintsNewTab, hintsCopy (copies the link's address) |
| `i` | insertMode |
| `gi` | focusInput (the first text field on screen) |
| `v` | visualMode (select text by keyboard, see below) |
| `m` `'` | setMark, jumpMark, each followed by a letter (see below) |
| `/` | find (in page; `Enter` keeps the match, `Esc` closes) |
| `n` `N` | findNext, findPrev |
| `yy` | copyUrl |
| `p` `P` | pasteOpen, pasteOpenNewTab (URL or search text from the clipboard) |
| `ge` | editUrl |
| `gs` | toggleSidebar |
| `gw` `gW` | nextWorkspace, prevWorkspace (`2gw`: the second one; see Workspaces) |
| `g<` | messages (the messages the status line showed, newest first with their time, since each is gone after a few seconds; Return copies one; kept until Lean quits) |
| `gF` | filterTabs (opens the command line with `filter `; with a filter on, it ends the filter) |
| `gx` | closedTabs (the closed tabs, the one closed last on top; Return opens one again; how many are kept is `closedTabs` in the config, default 25) |
| `gP` | mediaTabs (the tabs that play, that `gm` paused, or that have a video, with `♪`, `⏸` or `○`; Return starts or stops the selected one and the list stays open, Shift+Return goes to its tab; also `:media`) |
| `go` | overview (every tab of the workspace on one screen, in columns by group or by issue status; see Overview; also `:overview`) |
| `za` `zM` `zR` | toggleGroup, foldAll, unfoldAll |
| `zk` `zj` | moveGroupUp, moveGroupDown (moves the group of the current tab in the sidebar; dragging a group's header does the same; the order is kept in the session, one for all workspaces) |
| `zi` `zo` `zz` | zoomIn, zoomOut, zoomReset (zoom of the current site, on top of `pageZoom`; kept per site in `zoom.json` next to the config) |
| `gr` | reloadConfig |
| `gn` | notes (the notepad, see below) |
| `ga` | adblockSite (ads on the current site off or on again, see below) |
| `gc` | clearCache (removes the cache of the current site and reloads; you stay signed in) |
| `gj` | jiraSearch (the tab search with the prefix `j ` set, so what you type is looked up in Jira; works with `jiraSearch` off) |
| `gJ` | refreshJira (asks Jira and MirACLe for the status of every issue that is open as a tab, in all workspaces, suspended tabs included, without loading a page; only the issue keys are sent, each to its own host, with your sign-in there) |
| `gk` | confluenceSearch (the tab search with the prefix `c ` set, so what you type is looked up in Confluence; works with `confluenceSearch` off) |
| `gK` | miracleSearch (the tab search with the prefix `m ` set, so what you type is looked up in MirACLe; works with `miracleSearch` off) |
| `gm` `gM` | playPause (pauses what is playing in any tab, or starts it again), goToPlaying (shows the tab that is playing) |
| `gv` | fullscreenVideo (shows the video of the page in fullscreen with the site's own controls, also in an embedded player; `gv` again or Esc leaves it, and so does going to another tab or closing this one; Space and `gm` work in fullscreen) |
| `gf` | downloads (see below) |
| `gS` | save what the tab shows: an image, a PDF, the page itself |
| `g,` | settings |
| `?` | showKeys (the settings window on its Keys page: every shortcut, with a search field) |
| `gl` | extensionPopup (the extension's popup, such as Proton Pass) |
| `gd` `gD` | devTools, devConsole (Web Inspector: elements, console, network, sources) |
| `gX` | restartTab (new web process; for a page that hangs) |
| `gp` | togglePaint (pages in theme colours) |
| `gC` | randomTheme |
| `:` | command (command line, see below) |

**Counts.** Digits before a key repeat it: `5j` scrolls five steps, `3J` goes three tabs on, `2x`
closes two tabs, `2H` goes back two pages, `2gu` two levels up. Scrolling, history, tab and project
steps, moving and closing tabs and `n`/`N` take a count (up to 99); other keys ignore it. In normal
mode digits therefore no longer reach the page; press `i` first on a page with number keys of its
own. A digit you bind yourself in `keys` stays a key.

**Marks.** `ma` remembers how far the page is scrolled, `'a` returns there (the backtick works like
`'`). Marks `a`-`z` belong to the page and last until Lean quits. Marks `A`-`Z` also remember the
page: `'A` selects the tab that shows it, or opens it in a new tab (at the top; the position applies
when the page is already open). They are kept in `marks.json`. `''` returns to where the page was
before the last jump (`gg`, `G` or a mark).

**Visual mode.** `v` selects the first word on screen, or continues from what is selected already,
such as the match `/` found. `h` `l` extend by a character, `w` `e` `b` by a word, `j` `k` by a
line, `0` `$` to the ends of the line, `{` `}` by a paragraph, `gg` `G` to the ends of the page;
`o` swaps the end that moves. `y` copies the text and ends the mode, `Esc` or `v` ends it without
copying. These keys are fixed. The status line shows VISUAL.

The Keys page of the settings (`?`) lists the new actions with their keys, where they can be
rebound, and has rows for counts, marks and the visual-mode keys.

`g]` and `g[` use the page's `rel="next"`/`rel="prev"` link, or else a link named "next", "more",
"previous", "weiter", "›" and the like. Vimium has them on `]]` and `[[`; here `]` and `[` switch
projects at once, which a longer sequence on the same key would delay.

Focusing a text field switches to insert mode; `Esc` returns to normal mode. `i` switches to it
by hand and stays there, for pages with keyboard shortcuts of their own; on the sites in `insertByHand`
(spreadsheets, online Office, WhatsApp) only `i` switches to it. In insert mode only `Esc`,
Ctrl+Tab and the menu shortcuts are Lean's. The status line shows the mode as a filled block in
theme colours: green (palette 2) for NORMAL, blue (4) for INSERT, yellow (3) for HINT and VISUAL.
A page that cannot be loaded is replaced by Lean's error page, written like a compiler's message
in the theme's colours and Ghostty's font: what went wrong (no such server, connection refused,
timed out, offline, connection lost, certificate not valid), the address with the part at fault
marked, a search link when the server does not exist, and the keys that help. The tab keeps the
address that failed, so it can be edited (`ge`, or right arrow in the palette), and `r` loads it again.
A bare error page a server sends (404, 500 and the like as plain text, such as nginx's or an empty
one) gets the same treatment: the path or the server marked, links to the site's front page and a
search of the site for the words in the path, `gu` to go up, and the server's text as a note. A
site's own designed error page stays as it is.
In the palette: `<C-j>`/`<C-k>` or `<C-n>`/`<C-p>` move, `Enter` picks, `Esc` closes. Right arrow
at the end of the text, or `<C-y>`, puts the highlighted row's address into the field for editing.
Clicking a group header folds it. Clicking the status line opens the URL for editing.
Menu shortcuts: Cmd+T, Cmd+L, Cmd+K, Cmd+W, Cmd+R, Cmd++ or Cmd+=, Cmd+- and Cmd+0 (zoom of the current site; Cmd with the scroll wheel does the same), Cmd+F, Cmd+G, Cmd+Shift+G (find, next, previous), Cmd+Shift+S (sidebar), Cmd+, (settings), Cmd+Opt+, (config file),
Cmd+Opt+I (developer tools), Cmd+Opt+C (console), Cmd+Shift+R (restart tab),
Cmd+Shift+T (reopen closed tab; the last 25 are kept, also across restarts).

**New keys, commands and menu entries** are marked for the first 5 launches after an update brings
them: one line in the status bar names them, the Keys page of the settings shows "NEW" next to the
action, and the menu entry carries a "new" badge (macOS 14 and later). Lean remembers what it has
shown in `~/.config/lean/seen.json`; the first launch only records, and keys or commands you set
yourself are never marked. Linux has no menu, so it shows the status line and the Keys page.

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
| `:blank` | blankTab |
| `:jira [text]` | jiraSearch |
| `:jirastatus` | refreshJira |
| `:defaultbrowser` | defaultBrowser (macOS asks whether Lean is to open web links from now on; on Linux it runs `xdg-settings set default-web-browser dev.leanbrowser.Lean.desktop`, the launcher entry that `linux/build.sh install` and the Arch package install; a link clicked in another program then opens as a new tab in the workspace on screen) |
| `:messages` `:mes` | messages |
| `:closed` `:recent` | closedTabs |
| `:mem` `:memory` | tabMemory (the live tabs with the memory of their page, the heaviest first; Return goes to the tab, Cmd+Backspace suspends it, or restarts it if it is on screen) |
| `:bm keywords` | bookmark (saves the page with these keywords; again on the same page adds keywords) |
| `:bo text` `:bookmarks text` | bookmarks (one bookmark has every word in its keywords, title or address: it opens; several: they are listed; without text all are listed, newest first, and Cmd+Backspace removes the selected one) |
| `:bmdel` | removeBookmark (removes the bookmark of the page on screen) |
| `:filter words` | filterTabs (the sidebar lists only the tabs whose title, address, group, mark or issue status has every word (the current tab too only if it matches); terms joined by `+` are alternatives, as in `:filter mam+shopware+pim`; `open`, `closed`, `done` and `cancelled` ask for the state of issue tabs, as in `:filter NKD open`; `many` keeps the tabs counted ×N with others of their system, as in `:filter many prod`; `:filter` alone shows all tabs again; not kept over a restart) |
| `:grouporder` | resetGroupOrder (the sidebar groups back in their usual order: projects as in the config, then issue groups, then Other) |
| `:confluence [text]`, `:wiki [text]` | confluenceSearch |
| `:miracle [text]` | miracleSearch |
| `:dedupe` `:dedup` | closeDuplicates (closes the extra tabs of pages that are open twice; `:dedupe ws` over all workspaces) |
| `:tabn` `:tabnext` `:bn` / `:tabp` `:tabprevious` `:bp` | nextTab, prevTab |
| `:b` `:ls` `:buffers` `:tabs` | tabSearch |
| `:u` `:undo` | restoreTab |
| `:sp` `:split` / `:vs` `:vsplit` | splitDown, splitRight |
| `:close` / `:on` `:only` | closePane, closeOtherPanes |
| `:ws name` `:workspace name` | workspace (switch to it, or make it; `:ws 2` by position, `:ws` lists them) |
| `:wsrename name` / `:wsclose` / `:wsmove name` | renameWorkspace, closeWorkspace, moveToWorkspace |
| `:wsmoveall name` | moveAllToWorkspace (all tabs of the workspace on screen move to the named one, which is made if it is not there; the emptied workspace is closed) |
| `:wshide` | hideWorkspace (keeps the workspace on screen out of the tab search of the other workspaces, or lets it in again) |
| `:set` / `:so` `:source` | settings, reloadConfig |
| `:h` `:help` `:keys` | showKeys |
| `:note` `:notes` | notes |
| `:ads` `:adblock` | adblockSite |
| `:pause` `:play` / `:playing` | playPause, goToPlaying |
| `:cc` `:clearcache` | clearCache; `:cc all` also removes the site's cookies and storage, which signs you out there; `:cc cookies` removes only the cookies this host gets (for a login that loops), other hosts of the site stay signed in |
| `:colo` `:colorscheme` | randomTheme |
| `:reload` `:reload!` `:back` `:forward` `:y` `:yank` | reload, hardReload, back, forward, copyUrl |
| `:up` `:root` `:next` `:prev` `:previous` | urlUp, urlRoot, nextPage, prevPage |
| `:devtools` `:console` `:restart` | devTools, devConsole, restartTab |
| `:ext [name]` `:pass` `:passbolt` | extensionPopup (of the extension whose name contains `name`), passbolt |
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
pane, is saved with the session and restored on start. On Linux the panes have the `<C-w>` keys
and the commands, and Ctrl+Shift+B, Ctrl+Shift+E, Ctrl+Shift+H/J/K/L and Ctrl+Shift+X in place of
the Mac's menu shortcuts (see "Linux (early)").

## Tabs that play something

A tab that plays sound has a `♪` in front of its title in the sidebar. While such a tab is out of
sight, the status line names it (`♪ title`), so the source of a sound is never a search.

- `gm` (or `:pause`, `:play`) pauses what is playing, in whatever tab it is; pressed again, it
  starts the same thing again.
- `gM` (or `:playing`) shows the tab that is playing, or the one `gm` paused.
- `Space` plays or pauses the video of the page in front, on any site and in embedded players:
  it pauses what plays there, or starts the biggest video on screen, or the one it paused. A page
  that has no video gets the tab search, as before; `T` always opens it. Lean asks the page only
  when it has reported a video, so Space stays instant everywhere else.
- A playing tab is not suspended, neither by `liveTabs` nor by `autoSuspendMinutes`; it may put
  the number of live tabs over the limit. A tab paused with `gm` is kept alive as well, until
  the idle time is over.
- `list_tabs` over MCP reports `playing` for such a tab.

**Going on where it was.** A video or recording of a minute or more goes on at its last position
after a reload (`r`), a restart of Lean, a wake from suspension and a reopened tab (`X`).
Lean keeps the position with the tab in `session.json` and moves the player there once the same
video is loaded again at the same address; YouTube's ads, live streams and short clips are left
alone. A player that puts the video back to its start after loading (joyn.at does, after its ad)
is moved there again. The position is at most ten seconds old. `resumeMedia: false` turns it off.

Lean learns about playback from the page's `<video>` and `<audio>` elements. Muted videos do not
count. Sound a page makes without such an element (Web Audio, as in some games and meeting
tools) is not seen. Players that keep their video inside a web component (joyn.at, for example)
are found too: Lean looks through the page's open shadow roots a few times in the first 30
seconds after it loads and after each click in it.

## Overview

`go` (or `:overview`) shows every tab of the workspace on screen at once, in place of the page: one
column per sidebar group, or with `Tab` one column per issue status (To do, In progress, Testing,
Ready to deploy, Waiting, Done, then the tabs that are no issue). Cards carry the same marks as the sidebar (`PROD`, `TEST`, `⌂`). Jira tabs show as their key and
a short title, without the `[KEY] … - Jira` around it; a group's header counts its issues by
status (`AUA 30 · 8 in progress · 4 testing`). The sidebar stays as it is and is shown or hidden on
its own with `gs`, so the overview can be used alone or next to it.

| Key | In the overview |
|---|---|
| `h` `j` `k` `l`, arrows | move the selection as the board is drawn: `h` `l` to the card beside it, `j` `k` down and up, on into the column below or above; it starts at the current tab |
| `Return`, double click | show the tab and close the overview |
| `x` | close the selected tab (`X` outside the overview brings it back) |
| `X` | close every tab of the selected column, after asking |
| `Tab` | columns by group or by issue status |
| `/` | filter, with the words of `:filter` (`nkd open`, `airflow+gitlab`, `aua prod`: marks count too); `Return` or `Esc` leaves the field |
| `Esc`, `go` | close the overview |

The status columns, for Jira issues and MirACLe tickets, go by the status name where it says enough (testing, deployment, on hold,
waiting) and else by Jira's category: grey to do, blue in progress, green done. `gJ` fetches the
statuses of all issue tabs first.

## Workspaces

A workspace is a set of tabs of its own, with its own folded groups and pane layout: one per
customer, or one for the day's tickets. All workspaces share the logins, the rules and the list of
closed tabs. While there is more than one, a row of chips above the sidebar shows them; the filled
chip is the one on screen.

| Keys, command or mouse | Action |
|------------------------|--------|
| `:ws name`, File → New Workspace… | switch to the workspace of that name, or make it |
| `gw` `gW`, click on a chip | next and previous workspace; `2gw` or `:ws 2` goes to the second |
| `:wsmove name`, tab dragged onto a chip | move the tab there |
| `:wsrename name`, right click on a chip | rename |
| `:wsmoveall name` | move all tabs to that workspace and close this one |
| `:wshide`, right click on a chip | keep the workspace out of the tab search, or let it in again |
| `:wsclose`, right click on a chip | close; its tabs move to the workspace before it |

Tabs of a workspace that is not on screen stay as they are, live or suspended, and count towards
`liveTabs`. The tab search (`T`) also lists them; with several workspaces each row ends in a tag with
its workspace's name in the workspace's colour, and typing the name finds its tabs. Picking one
switches there. With the sidebar hidden, the status line names the workspace. The MCP tool
`list_tabs` lists the tabs of all workspaces with a `workspace` field. A build from before
workspaces keeps only the workspace on screen when it saves the session. On Linux, which has no
menu bar, a right click on a chip offers rename, close and a new workspace in the palette.

## Sidebar

`●` live tab, `○` suspended tab, `↻` loading, `✕` page not responding (restart it with `gX`). A tab opened behind the current one
(Cmd+click, Ctrl+click or middle click on Linux, a link hint) has a bold title in the accent colour until it is first shown, also
after a restart and also in a folded group, so it can be found wherever its group lists it; the status line says which group
that is ("opened behind, in WEB"). A suspended tab's title is dimmed; a Jira issue tab
keeps the filled dot in its status colour when suspended. Jira issue tabs show the status name in the
status colour. Several tabs of one system next to each other (the same rule label, or the same host when there is no label,
in the same environment) are counted on the first of them: `PROD NKD Airflow ×5 · …`, `YouTube ×2`. Inside a group, the tabs
of one system are sorted local, test, production, so each environment is one run; Jira issue tabs are not counted. `:filter many` lists only such tabs. A thin bar on top of the page shows load progress. An issue whose status name contains "review" is shown in yellow, although
Jira counts it as in progress.

## Marks for test and production systems

A tab on a test, production or local system carries a small framed tag in that system's colour:
`TEST`, `PROD`, or `⌂` for a local one. It tells apart two tabs that look the same, such as the
shop on the test host and on the live host. The tag is shown in three places:

- in the sidebar, in front of the tab's title
- in the status line, in front of the address
- in the tab search, in front of each row; typing `prod` or `test` there filters by it

The page itself gets a frame in the same colour, so a production page is recognisable while you
look at the page and not at the sidebar. The frame lies around the page and covers none of it. With several panes, the focused pane has the thicker
frame. `TEST` and `PROD` have a frame, `LOCAL` has none.

Which host gets which tag is set in `environments` in `config.json`. A tag applies when one of its
`patterns` is found in the tab's host name (with port); the first entry that matches wins.

    "environments": [
      { "name": "TEST",  "color": "#e78a4e", "patterns": ["test.", "-test", "staging"] },
      { "name": "PROD",  "color": "#ea6962", "patterns": ["shop.example.com", "www.example.com"] },
      { "name": "LOCAL", "color": "#7daea3", "patterns": ["localhost", "127.0.0.1"], "symbol": "⌂" }
    ]

- **Defaults**: `TEST` matches `test.`, `-test`, `staging`, `stage.`, `dev.`, `-dev`, `demo`,
  `acceptance` and `sandbox`; `LOCAL` matches `localhost`, `127.0.0.1` and `[::1]`. `PROD` has no
  patterns: add your production host names, or no tab is marked as production.
- **`symbol`**: one character shown in place of the tag in the sidebar and the tab search, for a
  mark that is frequent and should stay quiet. The status line still shows the full tag.
- **`axis`**: lets a tab carry two tags. Tags on the same axis exclude each other; the default
  axis is `where` (TEST, PROD, LOCAL). Give a platform tag such as `SHOP` the axis `what`, and a
  tab can be `SHOP` and `TEST` at once.
- **`frame`**: `true` or `false` turns the frame around the page on or off for a mark. Without
  it, a mark has a frame if it is on the axis `where` and has no `symbol`.
- **`frameWidth`** (top level of the config, not per mark): width of the frame in points, 0 to
  12, default 3; 0 turns all frames off. Settings, Style has a slider for it.
- **`frameColors`** (top level too): gives the frame of a mark another colour than its tag, such
  as `"frameColors": {"PROD": "#ff0000"}`. Settings, Style has a colour field per mark.
- An `environments` list in the config replaces the defaults, so keep the entries you still want.

## Claude Code (MCP)

Lean serves MCP on `http://127.0.0.1:<mcpPort>/mcp`. Tools: `list_tabs`, `read_page`, `open_url`,
`select_tab`, `close_tab`, `screenshot` (JPEG on the Mac, PNG on Linux). The same on macOS and
Linux: the protocol and its checks are in `Sources/Core/McpProtocol.swift`, the listener is
`Sources/Lean/Mcp.swift` (Network) and `linux/Lean/Mcp.swift` (GIO). Register it in a project:

    claude mcp add --transport http lean http://127.0.0.1:8719/mcp \
        --header "Authorization: Bearer $(cat ~/.config/lean/mcp-token)"

Add `--scope user` to have it in every project. Lean must be running.

## Ad blocking

With `adblock` on (the default) Lean blocks ads and trackers with EasyList and EasyPrivacy. The
lists are downloaded from easylist.to on the first start and then once a week, converted into
WebKit's content blocker rules (`Sources/Core/Blocklist.swift`, shared with Linux) and compiled
by WebKit. WebKit applies them itself, before a request is sent; Lean does no work per page. The
same on Linux, where WebKitGTK compiles and applies the rules (`linux/Lean/AdBlock.swift`; the
schedule and the per-site switch are shared in `Sources/Core/AdBlockLists.swift`).

- **On the first start** blocking begins about ten seconds in, once the lists are downloaded and
  compiled. Later starts only look the compiled lists up (well under a millisecond).
- **`ga` on a site that breaks** turns blocking off for that site and its subdomains (stored in
  `adblockAllow`), `ga` again turns it back on. The lists are compiled again with the change,
  which takes about five seconds; the tab then reloads.
- **YouTube's video ads** come from the same servers as the videos, so no list can block them.
  With `adblockYouTube` on (the default) Lean skips them instead: a script in Lean's own script
  world (`shared/scripts/youtube.js`) mutes the ad, moves it to its end and presses its Skip
  button, so an ad shows for a moment at most; ad slots around the player are hidden. It works on
  youtube.com and in embedded players, on the Mac and on Linux, and stops when `ga` allows ads on
  YouTube. It follows YouTube's player markup and can stop working when YouTube changes it;
  YouTube's terms do not allow skipping its ads this way. A changed setting applies to pages
  loaded afterwards.
- **The lists leave YouTube alone** (youtube.com, youtube-nocookie.com): YouTube stops playback
  with "Ad blockers violate YouTube's Terms of Service" when it notices blocked requests, so there
  only the script above skips the video ads. `"adblockOnYouTube": true` blocks there as well.
- **What is not blocked:** the parts of the lists WebKit cannot express: regular expressions,
  script and HTML filters, procedural selectors. About 1,300 of 136,000 lines are left out.
- **Files:** `~/Library/Caches/Lean/adblock` (Linux: `~/.cache/lean/adblock`, or under
  `$XDG_CACHE_HOME`) holds the downloaded lists, the converted rules and WebKit's compiled store. Deleting the folder is safe; everything is fetched again.
- **Measured** (15 November 2026, MacBook, same build with `adblock` off and on): startup within
  about 30 ms either way, memory with six news sites open about 35 MB lower (1,320 instead of
  1,355 MB). Compiling takes about 2.4 s for EasyList and 1.9 s for EasyPrivacy, in the background. On Linux
  (18 November 2026, Ubuntu arm64 VM) blocking began 12 s after the very first start.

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

## Downloads

What a page cannot show is downloaded. The file goes to the folder of the tab's group (see
`downloadsByGroup`) under a free name (`report 1.pdf` if `report.pdf` exists); on the Mac it is
marked as downloaded from the internet, so macOS checks it before it first opens. The status
line names the file when it is done.

Pictures and PDFs open in the tab instead, as in every browser. `gS` (or `:save`) downloads what
the tab shows, with the tab's cookies, into the same folder and list.

`gf` (or `:downloads`) lists past downloads, newest first, with group, age and site; typing
filters; with no downloads yet it says so. Return opens the file. Cmd+Return (Linux: Ctrl+Return) shows it in Finder or the file
manager, Shift+Return opens the page it came from in a new tab, Option+Return (Linux:
Alt+Return) copies its path. Right after the newest download come the folders: `📁 Downloads
folder` and the folder of each project that has received downloads; Return opens one in Finder or
the file manager (typing `folder` lists only them). The list is `~/.config/lean/downloads.json` (mode 600, the last 300
downloads); deleting it empties the list, not the folders. Nothing of this runs at start.

## Extensions and Proton Pass

Lean runs Safari web extensions through WebKit's own extension support (macOS 15.4 and later).
They are the Safari builds that come inside Mac apps from the App Store; Chrome extensions do not
load. List them in `extensions`, or use Settings → General → "Add Safari extension…":

    "extensions": ["/Applications/Proton Pass for Safari.app"]

The list is read at start. `gl` or Cmd+Shift+L (also in insert mode) opens the popup of the first
extension, `:ext name` that of another. The extension's own pages (its settings, its sign-in
hand-off) open as tabs. Without `extensions`, nothing of this runs.

**Proton Pass.** Install "Proton Pass for Safari" from the App Store; the desktop app from
proton.me has no Safari extension. Safari does not need to be running or to have the extension
turned on. Press `gl`, sign in from the popup; after that Proton's icon appears in login fields
and fills them, the popup shows the vault, and one-time codes, new logins and logins in iframes
work as in Safari. Proton's own lock settings (PIN, auto-lock) apply. When Proton asks for its
PIN, in its box at a login field or in the popup, the cursor is in the first digit and the PIN
can be typed at once: WebKit keeps the keyboard with the page around an extension's box, so Lean
hands it to the box when Proton's PIN field appears there, once the box is on screen, and checks
for up to two seconds that a digit has the cursor (only for the PIN field; Lean reads nothing from
the box).

How it is set up, and what it means:

- An extension runs Proton's or its vendor's code, updated through the App Store, with access to
  every website, in every tab. Adding it to the list is the consent, as turning it on for all
  websites is in Safari. Only add extensions you would trust in Safari.
- Lean loads a bundle only if its code signature is intact, and gives it Safari's identity
  (`<bundle id> (<team>)`), which the vendor's websites use to talk to it.
- When the App Store updates the extension while Lean runs, Lean loads the new version within a
  minute, or at once when its popup is opened, and says so in the status line. The sign-in stays.
- Its storage, including the Proton sign-in, is kept by WebKit in Lean's data folder
  (`~/Library/WebKit/local.lean.browser`), as Safari keeps it in its own.
- Messages the extension sends to its own Mac app are dropped unread; Proton Pass sends its
  session there and falls back without it. Lean holds no Proton session and no password.
- The MCP server refuses `read_page` and `screenshot` for extension pages. A screenshot of an
  ordinary page shows whatever is on screen, Proton's in-page menu included if it is open.
- `extensionsOff` keeps extensions out of chosen sites, for example a private password manager out of work
  systems. Lean takes the access away before such a page loads, so the extension's scripts do not run there
  and its icon does not appear in login fields. WebKit keeps access per host: if one host has addresses inside
  and outside a project, the address loaded last decides for that host. A change applies to pages loaded after it.
- **Passkeys work through Proton Pass** (tested 22.11.2026 on webauthn.io, user verification
  included): Proton's script in the page takes the site's passkey request and answers from the
  vault. Proton Pass must be **unlocked** first: a locked Proton cannot ask for its PIN in that
  moment, and the site reports "not allowed". Open it with `gl`, unlock, then sign in. Without
  Proton (or on a site in `extensionsOff`) there are no passkeys: WebKit's own passkey support
  needs a permission Apple grants to few browsers.
- Not on Linux: WebKitGTK has no extension support, so no Proton Pass and no passkeys.

## Passbolt (hand-off, no vault access)

`gb` or Cmd+Shift+P copies the current site's host name and opens `passboltUrl` in `passboltApp`
(default Microsoft Edge, optional `passboltProfile` such as `Profile 4`), where the Passbolt
extension lives. Paste the name into Passbolt's search, copy the password, return to Lean and
paste. Lean wipes the clipboard `clipboardClearSeconds` (default 30) after you return, unless it
has changed again. Lean holds no Passbolt key and cannot read the vault.

On Linux it is `gb` or Ctrl+Shift+P, and `passboltApp` is an application's name as the launcher shows
it (the default `Microsoft Edge` works when Edge is installed), a .desktop id such as
`chromium.desktop`, or a command such as `flatpak run com.brave.Browser`. A clipboard manager may
keep its own copy of the password; Lean cannot wipe that.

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
    python3 scripts/security-test.py   # attacks a throwaway Lean; run after changing Mcp, Scripts or Extensions
    xvfb-run -a dbus-run-session -- python3 scripts/security-test.py   # the same on Linux, against linux/out/lean
    git config core.hooksPath scripts/hooks   # once per clone: scan every commit for secrets (gitleaks)

`security-test.py` starts a throwaway Lean in the background (`LEAN_BACKGROUND=1`: no window in
front, no Dock icon, its own web data), so it can run while you work in Lean, and checks that the
MCP endpoint refuses requests without the token, from web pages and under a foreign host name,
that it is not reachable from the network and opens http(s) only, that a page cannot see Lean's
scripts, and that the guards in the code are still there. It exits with 1 if a check fails.

Lean's scripts run in a script world of their own, which pages cannot see. The one exception is
the `sharpGoogleDocs` script: it runs in the page's world on docs.google.com only and changes the
browser name the page reads, nothing else; `security-test.py` checks that it stays the only one
and holds no part of Lean.

The advanced part (`endpoint+`, `page+`, `files+`) tries look-alike host names such as
`127.0.0.1.evil.example`, the token in any other form, oversized and deeply nested requests,
nonsense tool arguments, connections held open and connection floods, and loads a hostile page
that breaks the JavaScript built-ins, fakes Lean's functions, opens pop-ups, uses a stolen token
and jumps to local files. The whole run takes about 40 seconds.

Lean uses the system WebKit, so engine fixes arrive only with macOS and Safari updates; the script
reports pending updates and checks the MCP listener and token file.

## Website

`site/` holds leanbrowser.dev. Preview with `node site/dev.mjs`; deployment, the alpha requests, the
email address and Ko-fi are described in `site/README.md`. `docs/open-source.md` lists what is
still open now that the code is public.

## Not implemented

What Lean does not do, as of v0.105. Nothing on this list is being worked on at the moment.

Left out of the browser so far:

| # | Topic | State |
| --- | --- | --- |
| 1 | Passkeys without Proton Pass | web views get them only with a permission Apple grants to few browsers; through Proton Pass they work (see Extensions and Proton Pass) |
| 2 | Chrome extensions (including Passbolt's) | cannot be loaded; Safari extensions can |
| 3 | History | none; `X` reopens the last 25 closed tabs |
| 4 | Bookmarks | none; quick-launch entries in the config take their place |
| 5 | Private windows | one window, one profile |
| 6 | A second window | none; panes and workspaces instead |
| 7 | Toolbar and address bar | none; the status line shows the address, `ge` edits it |
| 8 | Sync and accounts | none; the config is one file for your dotfiles |
| 9 | Automatic updates | none; a new version is a new download |
| 10 | Printing and saving as PDF | not built in; `gS` saves the page itself |
| 11 | Reader mode, translation | not built in |
| 12 | Built-in AI | none; Claude Code reads tabs through the MCP server |
| 13 | Override for self-signed certificates | such a site cannot be opened |
| 14 | Windows version | not planned: Windows has no system WebKit |

Lean's own features, discussed and not started:

| # | Topic | State |
| --- | --- | --- |
| 15 | Separate logins per workspace (profiles) | workspaces share all logins |
| 16 | Passbolt inside Lean | only the hand-off to another browser (`gb`) |
| 17 | Terminal tab | open: a native terminal view or a web terminal |
| 18 | More than six panes, zoom of one pane | six is the limit |
| 19 | MCP tools that click, type or run scripts | left out on purpose; the tools read and navigate |
| 20 | Asking where to save a download | downloads start at once, into the group's folder |
| 21 | Showing what an extension asks for | a listed extension gets every permission it requests |
| 22 | Watch on WebKit security advisories | `scripts/security-check.sh` only reports pending macOS updates |

Linux, behind the Mac (see the table under "Linux (early)"):

| # | Topic | State |
| --- | --- | --- |
| 23 | Safari extensions, Proton Pass | not possible: WebKitGTK has no extension support |
| 24 | Flatpak, Debian package, AUR | none yet; each release has a tar file and a pacman package for Arch and Omarchy, and `linux/arch/aur` is ready for the AUR |

Handing Lean out (see `docs/open-source.md`):

| # | Topic | State |
| --- | --- | --- |
| 25 | Public source | done 08.12.2026: the repository is public under MIT; `SECURITY.md` says how to report a weakness |
| 26 | Apple Developer ID, notarisation, hardened runtime | the app is signed ad hoc; a browser download needs the `xattr` step |

## Licence

MIT, see `LICENSE`. Report security problems privately as described in `SECURITY.md`.
