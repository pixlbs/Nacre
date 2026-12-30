<p align="center"><img src="app/Icon/Nacre.svg" width="128" alt=""></p>
<h1 align="center">Nacre</h1>
<p align="center">A small, native Mac app for the hosts in your SSH config.</p>

![Nacre with a list of hosts on the left and an open session on the right](docs/session.png)

Nacre lists every host in your SSH config and opens each one in a terminal tab. It runs the `ssh` that comes with macOS, so your agent, keys, jump hosts and `known_hosts` keep working as they do in any terminal. The terminal itself is [Ghostty](https://ghostty.org)'s.

- **Your config stays the source.** There is no separate host database and no account.
- **Folders, tags and search**, saved as comments that ssh ignores.
- **Several config files**, inside or outside `~/.ssh`.
- **Add and edit hosts** in a form. Only the lines you change are rewritten.
- **Looks like your Ghostty**, with your theme, fonts and key bindings.
- **⌃Space** shows or hides it from any app.

## Install

Needs an Apple silicon Mac with macOS 14 or later.

```sh
brew tap pixlbs/nacre https://github.com/pixlbs/nacre
brew install --cask pixlbs/nacre/nacre
```

Or download the zip from [Releases](https://github.com/pixlbs/nacre/releases) and move Nacre to your Applications folder.

Nacre isn't notarized by Apple yet, so macOS blocks it the first time. Try to open it once, then click **Open Anyway** in System Settings → Privacy & Security.

## Get started

Nacre opens with the hosts from `~/.ssh/config`. Double-click one to connect, or press ⌘K, type part of a name and press Enter.

To use other config files or whole folders, add them in **Settings → General**.

![The start screen in a light theme](docs/start.png)

## Folders and tags

Put comments above a `Host` line:

```
# @folder Acme/Production
# @tags prod, web
Host web-1
  HostName web-1.acme.example

# @hidden
Host github.com
```

`@hidden` keeps a host out of the list. Hosts without a folder are grouped by file, and patterns such as `Host *` are not listed.

Tags get a color from their name: `prod` is red, `stg` yellow, `pre` orange and `dev` green. You can turn the colors off in Settings.

## Add and edit hosts

Click **+** to add a host, or right-click one and choose **Edit…**.

![The form for adding a host](docs/add-host.png)

- A new host goes before any `Host *` block, so its own settings win.
- Editing keeps your comments, indentation and any settings the form doesn't show.
- If the file changed while the form was open, Nacre asks you to start again instead of overwriting it.
- Files that another tool generates, such as OrbStack's, can't be changed here.

## Shortcuts

| Key | Action |
|---|---|
| ⌃Space | Show or hide Nacre, from any app |
| ⌘K | Search hosts |
| ⌘N, ⌘E | Add a host, edit the selected host |
| ⌘T, ⌘R | Duplicate tab, reconnect |
| ⌘1–9, ⇧⌘[ and ⇧⌘] | Switch tab |
| ⌘W | Close tab |
| ⌃⌘S | Show or hide the sidebar |
| Enter | Reconnect a disconnected tab |

Change them in **Settings → Shortcuts**; only ⌘1–9 are fixed. While Nacre runs, ⌃Space doesn't reach programs in the terminal, so pick another key if you use it there. Nacre keeps running when you close its window; press ⌘Q to quit.

## Connecting and lost connections

While Nacre connects, the tab and a bar at the bottom show the progress, and tell you when a password, passphrase or code is needed. The tab turns green once you are logged in.

When a server stops answering, its tab turns red within about 20 seconds and Nacre offers to reconnect. If your Mac itself has no network, you see that right away, and the session continues if the network is back in time.

For this, Nacre adds `ServerAliveInterval 5`, `ServerAliveCountMax 3` and `ConnectTimeout 10` to its connections. Set your own values in your SSH config, for example under `Host *`, and those are used instead.

## Colors

Nacre takes its colors from your Ghostty config, including light and dark pairs:

```
theme = light:Catppuccin Latte,dark:Catppuccin Mocha
```

Changes to that file show up within a few seconds while Nacre is in front. After editing a theme or an included file, choose **Hosts → Reload Ghostty Settings**. For the standard macOS look, turn off **Match Ghostty colors** in Settings.

## Privacy and security

- Nacre never sees your passwords or keys. `ssh` and your agent handle them.
- It has no analytics or crash reporting, and makes no connections of its own.
- Links in the terminal open only if they are web or mail links.
- Nacre connects through a small generated config in `~/Library/Caches/be.pixel-labs.nacre/ssh`. It includes the host's file first, then your own config and the system's, and last the defaults for [lost connections](#connecting-and-lost-connections).

## If something goes wrong

**"No route to host" for a server on your own network:** allow Nacre in System Settings → Privacy & Security → Local Network.

**A host is missing:** look for a warning at the bottom of the sidebar, and check that its file is listed in Settings → General.

## Build it yourself

Needs Zig 0.17 and Xcode 26 or later.

```sh
git submodule update --init --depth 1
./scripts/build-app.sh      # build/Nacre.app
zig build test              # core tests
```

The first build also compiles Ghostty's library, and downloads Apple's Metal toolchain if it's missing.

| Folder | What's in it |
|---|---|
| `src/` | The core in Zig: config parsing, editing, search and ssh commands. C API in `include/nacre.h` |
| `app/` | The Swift interface and terminal view |
| `vendor/ghostty` | Ghostty 1.4.0, unmodified. Its embedding API isn't stable, so upgrade with care |
| `scripts/package.sh` | Tests, builds and zips the app. Also signs and notarizes it if you have a certificate |
| `Casks/` | The Homebrew cask. Releases update it |

`Nacre.icns` only holds sizes from 128 px up. With smaller ones included, macOS draws a grey frame around them.

### Release

Start commit messages with `feat:`, `fix:` or `chore:` ([Conventional Commits](https://www.conventionalcommits.org)). After a push to `main`, GitHub opens or updates a release pull request with the next version and changelog. Merging it publishes the release, builds the zip and updates the Homebrew cask.

## License

© Pixel Labs. Nacre is licensed under the [EUPL 1.2](LICENSE), the European Union Public Licence. You can use it freely, also at work. If you distribute a changed version, share its source under the same or a compatible licence.

- The terminal is [Ghostty](https://github.com/ghostty-org/ghostty) (MIT, © Mitchell Hashimoto and Ghostty contributors). `app/Nacre/TerminalView.swift` adapts its input handling.
- The name on the start screen is set in Unbounded (SIL Open Font License).
- All licences of bundled software are in [THIRD-PARTY-NOTICES.txt](app/THIRD-PARTY-NOTICES.txt).
