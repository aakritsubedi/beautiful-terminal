# Beautiful Term

A native macOS terminal and SSH client with Fig-style autocomplete, command snippets with fill-in variables, and a live server dashboard.

**[Download Beautiful Term for macOS](https://github.com/aakritsubedi/beautiful-terminal/releases/latest)** · Apple silicon and Intel · macOS 15 or later

Open the DMG and drag Beautiful Term to Applications. Save your work and quit any running copy before replacing it. Launch the installed copy from Applications. Version 0.2.2 is development-signed and has not been notarized. macOS may block the first launch.

## Updates

The header shows the installed version, local date and time, and battery percentage on laptops. Hover over the version to see the build number. From 0.2.0 onward, the app checks GitHub for new releases and offers **Download** inside the main window. Choose **Install & Restart** after saving your work, or **On Quit** to keep working. Restarting closes running terminal sessions.

Choose **Beautiful Term → Check for Updates…** to check manually. Change automatic checks in **Settings → Privacy**. Sparkle verifies the signed feed and update before installation.

## Features

- **Your everyday terminal**: opens straight into a tab running your login shell (zsh, bash, fish…). New tabs follow the current folder, tab titles show the folder or running program, and autocomplete already knows your `~/.zsh_history`. It can also be the default app for `ssh://` links and `.command` scripts.
- **Hosts and terminal**: saved hosts with groups, tags and colours, import from `~/.ssh/config`, tabbed sessions (SwiftTerm), trust-on-first-use host keys, and passwords and passphrases kept in the Keychain. Type or paste `user@host` or a whole `ssh -i key -p 2222 user@host` command into the Hosts page or the ⌘K palette to connect; pasting one into *New Host* fills in the form.
- **Snippets**: reusable commands with variables. The variables are asked for right in the terminal, under the prompt (Tab to move between fields, ↑↓ for choices, Return to run, ⌥Return to insert without running), with a live preview of the command. Open the palette with ⌘K.
- **Prompts inside the terminal**: passwords, key passphrases and first-connection host key checks appear inline in the terminal in its own colours, and connection problems show as a bar along its bottom edge, not as dialogs.
- **Autocomplete**: suggestions as you type, drawn from 90+ bundled command specs, remote paths, git branches, systemd units, docker containers, per-host history and your snippets.
- **Modern prompt on servers**: bash and zsh servers get a two-line prompt with the folder, git branch, run time and exit status, and a status bar under every terminal shows the last command's result and live CPU, memory, disk, load and network. Nothing is installed on the server.
- **Dashboard**: live CPU, memory, swap, load, network and disks, plus a process table (kill), systemd services (start/stop/restart) and docker containers. You can open it full-screen (⇧⌘D) or as an inspector beside the terminal (⌘I).

## Requirements

- macOS 15+, Xcode 26+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and run

```sh
xcodegen generate
xcodebuild -project BeautifulTerm.xcodeproj -scheme BeautifulTerm \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/DerivedData -clonedSourcePackagesDirPath build/SourcePackages \
  -skipPackagePluginValidation -skipMacroValidation build
open "build/DerivedData/Build/Products/Debug/Beautiful Term.app"
```

You can also open `BeautifulTerm.xcodeproj` in Xcode and run it. Regenerate the project with `xcodegen generate` whenever you add or remove files, because `project.yml` is the source of truth.

Notes on the build:
- `-skipPackagePluginValidation` is needed because SwiftTerm ships a build-info plugin.
- SwiftTerm is pinned to **1.11.x**. Later versions include Metal shaders, which need the separately downloaded Metal Toolchain.

## Appearance

*Settings › Appearance* sets the window to **Match System**, **Light** or **Dark**. The terminal theme is separate: **Automatic** (the default) uses Slate in dark mode and Daylight in light mode, or pick one of 15 themes (Slate, Charcoal, Dusk, Midnight, Graphite, Aurora, Dracula, Nord, Tokyo Night, Catppuccin Mocha, Gruvbox Dark, Daylight, Paper, Linen, Catppuccin Latte). The window chrome, sidebar and pages use standard macOS colours and your system accent colour; only the terminal uses the theme.

## Reading the dashboard

Open the dashboard with ⇧⌘D. On Linux, select CPU, Memory, Network or Load to inspect its trend. Choose **1m**, **5m** or **All** to filter the latest 150 samples. The chart shows the available duration, sample average and peak. Hover to inspect a specific sample. Click the disk reading to open the disk list. The CPU strip shows individual cores, and the network view shows both transfer directions. CPU and network rates need two samples after connecting. Change the sampling interval in *Settings › Terminal › Live stats*.

Click the server readings below the terminal to toggle the compact inspector. On hosts without Linux procfs, the dashboard shows load and disk usage. Offline readings are the last snapshot before disconnecting.

## Snippet template syntax

| Syntax | Meaning |
|---|---|
| `{{db}}` | Required variable |
| `{{db:postgres}}` | Variable with a default value |
| `{{env\|staging,prod}}` | Pick from a list |
| `{{!password}}` | Secret: entered in a secure field, masked in the preview, optionally saved to the Keychain |
| `{{~flags}}` | Raw: inserted without shell quoting |
| `{{host.ip}}` `{{host.user}}` `{{host.port}}` `{{host.name}}` | Built-ins, filled in from the current host |

Values are shell-quoted unless marked raw. Text that isn't a valid variable, such as docker's `{{json .}}`, is left untouched. The last values used are remembered per host.

Example: `PGPASSWORD={{!password}} psql -h {{host:localhost}} -U {{user:postgres}} -d {{database}}`

## Organizing servers

Choose **Hosts → New Group** or click the folder-plus button in the sidebar. Name the group and select any hosts to move into it. You can also create an empty group and add servers later. Right-click a server and choose **Move to Group** to change its group, create one, or remove it from its group. Removing a server from a group keeps it under **Ungrouped**.

## Using it as your terminal

- **On launch** a terminal tab opens with the sidebar hidden. Show the sidebar with ⌥⌘S or the toolbar button. To land on the hosts page instead, change *Settings › Shell › When Beautiful Term opens*.
- **The shell** is your login shell, started as a login shell like Terminal.app does, with `TERM=xterm-256color`, `COLORTERM=truecolor` and `TERM_PROGRAM=BeautifulTerm`. You can set a different shell in *Settings › Shell*.
- **Local tabs** show Mac CPU and estimated RAM usage every three seconds. The memory estimate counts anonymous, wired and compressed pages. Hide both indicators in *Settings › Terminal › Live stats*. The tab shows the folder you're in, or the running program (`vim`, `npm`…). Closing a tab while a program is still running asks first. When the shell exits cleanly (`exit`), its tab closes.
- **Make it the default** in *Settings › Shell › Make Default*. Beautiful Term then opens `ssh://` links and `.command` scripts. An `ssh://` link to a saved host connects with that host's settings and dashboard; any other server opens the system `ssh` in a local tab, which uses your `~/.ssh/config` and agent.
- **From Finder**:
  - drop a folder on the app icon, or right-click it and choose *Services › New Beautiful Term Tab at Folder*;
  - double-clicking a `.command` script runs it in a new tab and leaves its output on screen.
- Copy the app to `/Applications` before choosing *Make Default*. The setting points at the app's current location.

## Keyboard

| Keys | Action |
|---|---|
| ⌘T | New terminal tab |
| ⌘W | Close tab |
| ⇧⌘] / ⇧⌘[ | Next / previous tab |
| ⌘K | Command palette (snippets, hosts) |
| ⌘F | Find in the terminal |
| ⌥⌘K | Clear scrollback |
| ⌘= / ⌘- / ⌘0 | Bigger / smaller / actual-size text |
| ⇧⌘N | New host |
| ⌘I | Toggle the stats inspector |
| ⇧⌘D | Switch between terminal and dashboard |
| ⇧⌘R | Reconnect (SSH) or restart the shell (local) |
| ⌘1…9 | Switch tabs |
| ⌃Space | Show autocomplete |
| Tab | Accept the suggestion (Enter accepts it after you've moved with ↑/↓) |
| Esc | Dismiss suggestions |

## Authentication

- Password authentication.
- **RSA** keys in PEM (`BEGIN RSA PRIVATE KEY`), PKCS#8 and OpenSSH formats, encrypted or not. They sign with `rsa-sha2-512` or `rsa-sha2-256`, so they work with OpenSSH 8.8+ servers.
- **ed25519** keys (OpenSSH format).
- **ECDSA** P-256, P-384 and P-521 keys (PEM).

Not supported yet: ssh-agent, FIDO/security keys (`sk-*`), certificates, jump hosts.

## Server prompt and status bar

After an SSH login to a bash or zsh account, the app types a one-line installer into the shell. It is hidden from the screen and removed from the shell's history. It lasts only for that session, and nothing is written to the server. The installer:

- adds shell integration: after each command the shell reports its exit status (OSC 133) and current folder (OSC 7);
- in *Modern prompt* mode, replaces the server's prompt with:

  ```
  ec2-user@ip-172-31-5-10 ~/app on main* took 4s ✘ 1
  ❯
  ```

  The arrow turns red after a failed command. On servers without a UTF-8 locale it falls back to `>` and `x`. Folder and branch names are inserted through variables, so a branch named `$(…)` is shown, never run.

Choose *Modern prompt*, *Keep the server's prompt* (integration only) or *Off* in *Settings › Terminal › Servers*. Other shells (sh, fish) are left alone. Local tabs keep your own prompt (for example Powerlevel10k).

The status bar under each terminal shows:

- on the left: the user and host (or the local shell) and the current folder (click to copy);
- on the right: the last command's result and run time, live server metrics (click to toggle the inspector) and the terminal size.

## Project layout

```
BeautifulTerm/
  App/          App entry, AppState, Theme, debug launch helpers
  Models/       SwiftData models: Host, Snippet, HistoryEntry
  Services/
    SSH/        SSHConnection (Citadel), RSA keys, host-key store, ssh-config importer
    Secrets/    Keychain
    Stats/      Remote stats script, parsers, collector
    Completion/ Line tracker, completion engine, command specs
    Snippets/   Template parser and renderer
    Shell/      Server shell integration: installer, prompt scripts, output filter
    Local/      Local shells on a PTY, shell history import
  Features/     Hosts, Terminal, Snippets, Dashboard, Settings (SwiftUI)
  Resources/    specs.json, asset catalog
BeautifulTermTests/
```

Each session uses a single SSH connection. The interactive shell runs on a PTY channel; stats, path completion and service actions each run on their own exec channel, so there is never a second login.

## Tests

Unit tests run without any setup:

```sh
xcodebuild ... test   # same flags as the build command
```

The integration tests run against a real SSH server and are skipped unless you set these environment variables:

```sh
TEST_RUNNER_BSSH_IT_HOST="user:password@127.0.0.1:2222" \
TEST_RUNNER_BSSH_IT_KEY="/path/to/ed25519_key" \
TEST_RUNNER_BSSH_IT_ENC_KEY="/path/to/encrypted_key:passphrase" \
TEST_RUNNER_BSSH_IT_RSA_KEYS="/path/rsa_pem;/path/rsa_enc:passphrase" \
xcodebuild ... test
```

The user must be able to `sudo` with their password. One way to get a disposable server is a Docker `ubuntu:24.04` container running `openssh-server` and `sudo`, with port 22 mapped to 2222 and the public keys added to `~/.ssh/authorized_keys`.

## Known limitations

- Stats are built for Linux (`/proc`). Other systems show only limited information.
- The services list needs systemd, and the containers list needs the `docker` CLI on the server.
- Autocomplete follows your typing locally. After shell-side history recall (↑, Ctrl-R) it waits until the next line before suggesting again, and the working directory is tracked from `cd` commands, so `pushd` or aliases can confuse it.
- Autocomplete is switched off in full-screen programs (vim, htop, less) and at password prompts.
- Local tabs track the working directory exactly (from the kernel). SSH tabs track it exactly when shell integration is on (bash and zsh); otherwise they infer it from `cd`.
- The last-command result in the status bar needs shell integration, so it appears only in SSH tabs on bash or zsh.
- If the server's own startup files rewrite the prompt on every command (for example Starship or oh-my-bash), their prompt wins; integration still works.
- There is one window with tabs. Split panes and multiple windows aren't supported yet.
- Some apps (for example VS Code's "Open in External Terminal" and Finder's own "New Terminal at Folder") always open Terminal.app. Use the Beautiful Term service instead.


## Publishing an update

Increase both `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`. The build number determines which release is newer. Use the original Sparkle signing key stored in the maintainer’s Keychain under `com.beautifulssh.app`. Keep a secure backup outside this repository.

Run `scripts/make-dmg.sh` and then `scripts/make-appcast.sh`. The second script verifies the public key, signs the feed and archive, and creates the SHA-256 checksum. Publish all three files from `dist/` on the same GitHub release tagged `v<marketing version>`. Mark that release as latest only once all assets are present. The app reads `releases/latest/download/appcast.xml`.

Use a Developer ID Application identity and Apple notarization for notarized distribution. Finish signing and notarization before creating the feed so the published DMG matches its signature.
