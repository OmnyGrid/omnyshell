## 1.73.0

### Added

- **Shell and command output is compressed** between the node and the client,
  on by default. This covers `connect`, `exec`, the IDE and `:ai`.
  - **What it needs:** a Hub, node and CLI of 1.73.0 or newer. Any other mix of
    versions keeps working, uncompressed, and so does the browser client.
  - **What is left alone:** file transfers and drives, which gzip their own
    data, and tunnels. Small output, and output that does not shrink, is sent
    as is.
  - **Hub cost:** the Hub relays the compressed bytes without unpacking them.
  - **Turning it off:** `hub start --no-compression`, or `compression: false`
    in `hub.yaml`. `--compression` overrides the file.
  - **In code:** `HubConfig.compression`, `HubBroker.compression`,
    `ClientConfig.compression`, and `RemoteSession.outputCompressed` to see
    what was agreed. A `HubBroker` mounted on another Hub has it on too.

### Changed

- Requires `omnyhub` ^1.10.0, which supplies the compression
  (`PayloadCompression`, `AdaptiveCompressor`). It also keeps the Hub running
  when a service mounted next to it fails while accepting a connection.
- Dependencies: `asn1lib` ^1.6.9, `http` ^1.7.0, `uuid` ^4.7.0; dev:
  `dependency_validator` ^5.1.1, `test` ^1.34.0.

### Fixed

- **A terminal resized while its session starts keeps the new size** on macOS
  and Linux. The initial size could replace it.

## 1.72.0

### Added

- **`omnyshell config generate <hub|node>`** (alias `import`) writes the
  configuration file from the current settings. They come from the
  installed service's recorded flags, or from start flags given to the
  command.
  - **Tokens:** each goes to a private file beside the config
    (`node.token`, `hub-<principal>.token`), named with `token_file`.
    `--inline-tokens` keeps them in the file instead.
  - **Defaults:** values equal to a built-in default are left out.
  - **As the service applies them:** a repeated `--label` key keeps its last
    value, and a node with a token and a key keeps the token. What is left
    out is noted.
  - **Preview:** `--dry-run` prints the file with tokens masked.
  - **Overwriting:** an existing file, or a token file holding another
    token, is replaced only with `--force`, keeping a `.bak` of each. A
    failure puts the token files back.
  - **Switching the service:** `--apply` makes the service run
    `<role> start --config <file>`, keeping its scope and environment.
    Without it, the command prints the `service reconfigure` line to run.

### Fixed

- **A `--grant-token` with several roles (`alice:token:admin,ops`) was split
  at the comma.** It became the grant `alice:token:admin`, and the `ops`
  role was dropped. One flag is now one grant, with all its roles.

### Changed

- **`--label` no longer splits at commas.** `--label env=prod,tier=web` is
  now one label, `env` = `prod,tier=web`. Give each label its own flag
  (`--label env=prod --label tier=web`). Installed services are not
  affected: they record one flag per label.

## 1.71.0

### Added

- **Configuration files for the Hub and the Node.** `hub start` and
  `node start` read their settings from a YAML file as well as from flags.
  - **Where:** the file comes from `--config <file>`, then
    `$OMNYSHELL_HUB_CONFIG` / `$OMNYSHELL_NODE_CONFIG`, then an existing
    `~/.omnyshell/hub.yaml` / `node.yaml` (under `$OMNYSHELL_HOME` when set).
  - **What:** every start flag has a YAML key; the README lists them.
  - **Precedence:** a flag given on the command line, then the file, then
    the built-in default.
    - A choice is overridden whole: any TLS flag replaces the file's `tls`,
      and `--token`/`--key` replace a node's credential.
    - A list flag (`--label`, `--grant-token`) replaces the file's list.
    - `--no-config` ignores the file.
    - The new `--no-insecure-skip-verify` (the flag is now negatable) and
      `--profile-sync` override a file that turns those on or off.
  - **Paths:** relative paths are relative to the file.
  - **Mistakes:** unknown keys and wrong values are errors that name the
    key.
  - **Tokens:** `auth.tokens` (the Hub's `--grant-token`) and the Node's
    `auth` take a `token_file`, a `token_env` or an inline `token`. An
    inline token in a file other users can read is warned about.
  - With no file, the flags are used alone, as before. A service installed
    from flags is kept that way (see below). A `node start` or `hub start`
    run by hand with flags only reads a default file created later; add
    `--no-config` to stop it.
- **`omnyshell config path|show|check|init <hub|node>`.**
  - `path` shows the lookup order and the file used.
  - `show` lists every setting with its source (file or default). It shows
    where each token comes from, never the token.
  - `check` validates the file, reads its tokens and checks that the files
    it names exist. It exits non-zero on problems.
  - `init` writes a commented starter readable by you alone (`--force`
    keeps the old one as `.bak`). For a hub it generates a random admin
    token into `admin.token`.
- **Services from a config file.** `service install`, `reinstall` and
  `reconfigure` take `--config`. With a file, the service runs
  `<role> start --config <file>` plus only the flags passed explicitly.
  - To change a setting, edit the file and run `service restart`.
  - The file's tokens never reach the unit or plist.
  - The install warns when the file reads a token from a variable, which
    the service will not inherit.
  - The default file is the one in the service's home (`--data-dir`, or
    `/var/lib/omnyshell` under `--system`).
  - A service installed from flags alone now also gets `--no-config`, so a
    config file created later cannot change it.
  - Every override given to `service install` is kept, including `--profile`,
    the profile-sync flags and the tunnel cache limits. The cache limits were
    dropped before.

## 1.70.2

### Fixed

- **`omnyshell dashboard`, AI tab: saving the form no longer writes
  defaults into `~/.omnyshell/ai.yaml`.** The form showed the effective
  values, so submitting it, even unchanged, wrote:
  - the built-in model and planner model
  - `maxSteps: 24` and the mode
  - a model or provider that came from the environment

  Those values then stayed fixed: a later default, or a changed
  environment variable, no longer applied. Now:
  - A field holds only what `ai.yaml` sets, including a model the
    environment overrides.
  - A field you leave as it was is not written.
  - When the file sets no provider or mode, the choice starts on
    `(keep: <value in effect>)`; picking that value saves it to the file.
  - Blanking Max steps clears it back to the default (it used to keep the
    old value). `AiConfigIo.write` and `DashboardBackend.aiConfig` take a
    `maxSteps` of `0` to clear it.

### Changed

- **`omnyshell dashboard`: suggested values in empty fields**, shown
  dimmed; → fills one in (omnytui 1.1.0). Leaving a field blank means the
  same as before.
  - AI config: the default model and planner model for the chosen
    provider (or the model set in the environment), the model for the
    executor and explainer, and the default max steps (24).
  - Add git credential: the host of an HTTPS git mount on the node that
    has no credential yet (else `github.com`), and the PAT user name for
    the host (`x-access-token` for GitHub, `oauth2` for GitLab,
    `x-token-auth` for Bitbucket).
  - Open tunnel: the node open or selected in the Nodes tab, if online,
    else the first online node.
  - Mount: the target `<node>:/srv/<name>`, from the source's name.
  - Mount detail: Diff suggests the first file that differs, and Resolve
    the first conflicted file (not for `reclone`, which takes no file).
- `AiConfigDescription` gains `fileProvider`, `fileModel`, `fileMode` and
  `maxStepsFromDefault`: what `ai.yaml` itself sets. `AiConfigIo` gains
  `plannerDefaultFor` and `defaultMaxSteps`.

## 1.70.1

### Changed

- **The terminal UI moved into its own package,
  [omnytui](https://pub.dev/packages/omnytui).** The screen buffer, styles,
  key decoder and terminal drivers behind `:ide` and `omnyshell dashboard`
  now come from `package:omnytui`, as do the dashboard's forms, pager,
  confirmation dialog and info lists. `omnyshell_client_web.dart` still
  exports the same terminal types. Small visible changes in the dashboard:
  - Esc answers "no" to a confirmation, as `n` does.
  - In a form, Home and End jump to the first field and to Submit.
  - Backspace removes a whole character, so an emoji goes in one press
    (it used to leave half of it).
  - On a short terminal a form scrolls to keep the focused field in view
    (fields that did not fit used to be hidden).
- **`:ide`:** when the open-file tabs scroll sideways, a partly hidden tab no
  longer draws over the file tree.

## 1.70.0

### Fixed

- **Accented text from and to Windows nodes.** A Windows shell over pipes
  (PowerShell, `cmd`, and every exec session) spoke its console's OEM code
  page (cp850 on a Portuguese system), while clients speak UTF-8. As a result:
  - output such as `ação` showed up garbled on a macOS or Linux terminal;
  - accented input (`cd ação`) reached the shell mangled;
  - an accented working directory broke the prompt and TAB completion.

  Now:
  - The node (and `omnyshell local`) starts an interactive PowerShell or `cmd`
    through `cmd /c "chcp 65001 & <shell>"`, so the shell starts on a UTF-8
    console. Both shells pick how they decode stdin at startup, so this is
    what fixes typed input. Killing such a session kills the whole process
    tree, so the shell under the wrapper ends too.
  - Exec sessions through `cmd` or PowerShell (TAB completion, `:find`,
    `:ps`, the IDE and AI runners) run the same UTF-8 switch before the
    command.
  - One limit remains, and it comes from `cmd` itself: an interactive `cmd`
    session (used only when neither bash nor PowerShell is available) now
    prints UTF-8, but cannot read accented text typed into it.
  - The PowerShell init line switches its output to UTF-8 too. This fixes the
    output of a session on an older node, though not its typed input.
  - While a Windows session is being set up, the client drops the UTF-8
    byte-order mark Windows PowerShell may write after the switch. A BOM in
    later output is kept.
- **Accented text on macOS and Linux nodes run as a service.** A service is
  handed no `LANG` (launchd sets none, and neither does systemd without
  `/etc/locale.conf`, as in most containers), so its sessions ran in the C
  locale:
  - `ls` printed `?` for accented file names;
  - bash and zsh counted `ç` as two characters when editing a line;
  - tools such as `git` and `less` escaped non-ASCII text.

  When none of `LC_ALL`, `LC_CTYPE` or `LANG` is set, sessions now get
  `LC_CTYPE` set to a UTF-8 locale the machine has (`C.UTF-8`, or
  `en_US.UTF-8` on macOS). Messages, dates, sorting and number formats keep
  the C defaults. A locale you chose in the node's environment, its node
  profile or the request is kept. To pick a different locale, set `LANG` or
  `LC_ALL` there. A shell rc can override it with `LC_ALL` or `LC_CTYPE`.
  Like any `LC_*` variable, it is forwarded by an `ssh` run in the session
  when the config has `SendEnv LC_*` (macOS's default), just as from a Mac's
  own Terminal.

## 1.69.0

### Added

- **System commands in the interactive shell.** Seven new `:` commands do
  everyday system work on the node, the same way on macOS, Linux and
  Windows (where they run PowerShell, whatever the session's shell). They
  work over a Hub connection, in `omnyshell local`, and in the web client.
  They send shell text to the node, so older nodes support them too.
  - `:find [dir] [pattern]`: find files by name, `--ext`, `--path`, `--type`
    and `--depth`. Dot-entries are skipped unless `--hidden`, and results are
    capped by `--limit`.
  - `:ps [filter]`: list processes, filtered by name or `/regex/`, `-u user`,
    `--mine` or `--pid` (a process and its children), sorted by cpu, mem,
    pid or name.
  - `:kill <pid|name>...`: stop processes. Names match executables exactly
    and are confirmed first unless `-y`. Use `--force`/`-9` or `--signal`.
    PIDs 0, 1 and 4 are refused.
  - `:ips`: show the node's local addresses, each labelled loopback,
    link-local, private or global, and its public address, which the node
    looks up from api.ipify.org or ifconfig.me. `--local`, `--public`, `-4`,
    `-6` and `--all` narrow the output.
  - `:env [list|get|set|unset]` and `:path [list|add|remove|set]`: inspect and
    change variables and `PATH` entries.
    - By default a change applies to this session only.
    - `--permanent` also saves it to the node profile
      (`~/.omnyshell/profile.yaml`), which every new session reads.
    - `--os` also saves it for shells outside omnyshell: a managed block in
      `~/.zshrc`, `~/.bashrc` or `~/.profile`, or the Windows user environment.
    - `:env list` hides values that look secret unless `--show`. `:path list`
      flags `[missing]` and `[dup]` entries.
  - `:pkg install|remove|upgrade|search|list|info|which`: manage software with
    the node's package manager: brew, apt, dnf, yum, pacman, zypper, apk,
    winget, scoop or choco.
    - Changes are confirmed first unless `-y`.
    - On Linux they use `sudo` when you are not root. They run in the live
      shell when possible, so sudo can ask for a password.
- **TAB completes `:` command names.**
- **`omnyshell node profile env list|set|remove`** and
  **`omnyshell node profile path list|add|remove`** edit the node profile
  directly on the node.
- **Library additions:**
  - `LocalCommandContext` gains:
    - `exec`, which runs a script on the node, and `nodeExec`, which a host
      sets to run scripts somewhere other than through the client.
    - `captureInSession`, which runs a command in the live shell quietly.
    - `terminalWidth`.
  - `LocalCommand.quotedArgs` opts a command into quote-aware argument
    splitting (`splitCommandLine`).
  - `InteractiveShellController.runAgentCommand` takes `quiet:`.
  - `localExec` runs one command on a local `ShellBackend`.
  - `NodeProfile` gains `readRaw`, `writeEnv` and `removeEnv`.

## 1.68.0

### Added

- **Click in the IDE.** In `omnyshell ide` / `:ide`, a left click:
  - **File tree:** focuses the tree and selects the clicked file or folder; a
    double-click opens the file, or expands/collapses the folder, like Enter.
  - **Tabs:** switches to the clicked tab.
  - **Editor:** focuses the editor and places the caret where you clicked (a
    click past the end of a line lands at its end, one below the last line at
    the end of the file; lines with emoji are handled correctly).
  - **Terminal and AI panels:** focuses the panel.
  - Like the wheel, a click is ignored while a dialog is open and never
    clears a message or cancels a pending `Ctrl-Q`/`Ctrl-W`. Right, middle
    and back/forward buttons, drags and releases are ignored.
- **`IdeApp` takes an optional `clock`** (`Duration Function()`) for timing
  double-clicks, so embedders' tests can drive it; it defaults to a
  monotonic stopwatch.

## 1.67.0

### Added

- **Scroll the IDE with the mouse wheel or trackpad.** In `omnyshell ide` /
  `:ide`, scrolling moves through the pane under the pointer, whichever pane
  has focus:
  - **Editor:** moves the caret up/down a line per step, exactly like the
    arrow keys, and the view follows.
  - **File tree:** moves the selection, like the arrow keys.
  - **Terminal and AI panels:** scroll their output (their Up/Down keys stay
    command history). Scrolling stops at the top instead of overshooting, so
    scrolling back down responds at once — this also fixes `Home`/`PgUp`
    there needing extra presses to come back down.
  - Ignored while a dialog (go to line, find, run confirmation) is open.
- **Text selection while the IDE is open** now needs Shift-drag (Option- or
  Fn-drag in macOS terminals), and middle-click paste on Linux/X11 needs
  Shift+middle-click, since the terminal reports the mouse to the IDE. Clicks
  are otherwise ignored: they never clear a message or cancel a pending
  `Ctrl-Q`/`Ctrl-W`. The dashboard does not turn mouse reporting on and
  behaves as before.
- Works in any terminal that supports mouse reporting, including the web
  client's xterm.js terminal; both the SGR (1006) and legacy encodings are
  understood. The IDE restores the terminal (mouse mode included) even when
  closing its workspace fails on exit.

### Changed

- **`TerminalDriver.enter` takes `{bool mouseWheel = false}`.** Drivers that
  extend `AnsiTerminalDriver` need no change; a class that implements
  `TerminalDriver` directly must add the parameter.

## 1.66.0

### Added

- **See what the Hub is running.** The Hub now describes itself to signed-in
  clients, in three places:
  - **`omnyshell hub info`** prints it; `--json` gives the raw record for
    scripts and bug reports.
  - **The dashboard's new Hub tab** (key `5`, or Tab from AI) shows it, with
    scrolling and `r` to refresh.
  - **`:hub`** prints it inside a session, and `:info` now includes the Hub's
    version.
- **What it shows:**
  - **Identity:** URL, UID and who you are signed in as.
  - **System:** OS, OS version, architecture, CPU count and hostname.
  - **OmnyShell:** the Hub's version (compared with this client), its Dart
    runtime and the protocol versions it accepts.
  - **Activity:** start time and uptime, plus counts of nodes (and how many
    are online), connected clients, open sessions and your tunnels.
  - **Features:** whether tunneling is enabled and on which ports, and the
    Hub's default AI provider.
- **Only signed-in users can see it.** The Hub sends this after login,
  never in the greeting it sends to every connection, so someone who can
  merely reach the port cannot use it to fingerprint the Hub. API keys are
  never included.
- **Older Hubs:** the Hub's version now comes with the login reply. A Hub
  older than 1.66.0 doesn't send it, so the client knows straight away that
  the Hub can't describe itself and says so, instead of waiting for a reply
  that never comes.
- **For embedders:**
  - `ClientRuntime` gains `hubInfo()` and `hubVersion`, and the new `HubInfo`
    entity is exported from the client barrels.
  - The `DashboardBackend` port gains `hubInfo()`, the same way earlier
    releases extended it for tunnels, drive and AI. A custom implementation
    needs to add it, typically by forwarding to `ClientRuntime.hubInfo()`.

## 1.65.0

### Added

- **The dashboard has a node Info tab.** An opened node now has three tabs,
  **Sessions · Info · Credentials**, switched with `s`, `i` and `c`. Press `i`
  on the node list to open a node straight onto Info.
  - **Shows:** node ID, name, UID and status; OS, OS version, architecture,
    CPU count and hostname; the agent's OmnyShell version (compared with this
    client) and Dart runtime; shells, features, session limit and direct
    endpoint; every label; and the Hub and principal you are connected as.
  - **Scrolls** with the arrow keys, Page Up/Down and Home/End, and wraps long
    values. `r` re-lists nodes to refresh it.
  - **Esc** (or Left) on any of the three tabs goes back to the node list.
    Sessions load the first time you open that tab, and `r` refreshes them.
  - **The Sessions tab** shows a one-line node summary above the table,
    leaving more room for sessions. The full detail is on Info.
- **Nodes now report their OS version, CPU count and Dart runtime** (e.g.
  `6.1.0-53-cloud-amd64 #1 SMP PREEMPT_DYNAMIC Debian …`, `8`,
  `3.13.0 (stable)`). The fields are optional on the wire: a node or Hub on an
  older version leaves them out, and the Info tab shows "not reported".
  Clients see them once both the node and the Hub run 1.65.0. The `:info`
  local command shows them too.

### Fixed

- **`omnyshell ide` no longer crashes with a segmentation fault on start.**
  - **Before:** the compiled binary died painting the first frame
    (`SIGSEGV`, `si_addr=0xf` in `ScreenBuffer.renderDiff`). This was seen on
    Linux x64 and reproduced on macOS arm64.
  - **Cause:** a Dart VM AOT compiler bug,
    [dart-lang/sdk#63413](https://github.com/dart-lang/sdk/issues/63413).
    `renderDiff` checked that `previous` was non-null through a `reusable`
    boolean, then read `previous._cells` inside the loop. Dart's AOT compiler,
    up to 3.13.7, moves that read ahead of the check, so on the first frame,
    when there is no previous frame, it read from `null`. JIT runs (`dart test`,
    `dart run`) were not affected. It is fixed in Dart 3.14, and a 3.13
    backport is requested in
    [dart-lang/sdk#64723](https://github.com/dart-lang/sdk/issues/64723).
  - **Now:** the previous frame's cells go into a nullable local once, before
    the loop, and every comparison checks that local. An integration test
    builds a small AOT binary of the renderer, so this class of crash fails CI.
- **A bare Esc now works in `:ide` and the dashboard.**
  - **Before:** pressing Esc on its own did nothing until another key was
    pressed. Closing a dialog or going back took Esc plus a second key.
  - **Cause:** a lone ESC byte could also be the start of an arrow-key or
    other escape sequence, so the key decoder kept it buffered, waiting for
    more bytes, and nothing ever released it.
  - **Now:** if nothing follows the ESC within 50 ms, it is delivered as
    Escape. Terminals send a whole escape sequence at once, so arrow keys and
    other sequences still decode, even when split across two reads.

### Security

- **Text from a node can no longer send escape sequences to your terminal.**
  - **Before:** values a node reports, such as its hostname or labels, were
    written verbatim by `:info`, the dashboard and `:ide`. A hostile node
    could embed ESC or BEL sequences that the user's terminal would act on:
    clear the screen, change the window title, write the clipboard, or spoof
    text.
  - **Now:** the full-screen renderer paints any control character as `�`,
    and `:info` drops them. This covers every string drawn by `:ide` and the
    dashboard, including file names and the new OS version and runtime
    fields.

## 1.64.2

### Fixed

- **`:ide` now works on Windows nodes whose shell is PowerShell or `cmd`.**
  - **Before:** the file tree stayed empty and new files failed with "touch
    not recognized".
  - **Cause:** the remote workspace ran POSIX commands (`ls -Ap`, `cat`,
    `touch`, `mkdir -p`, `test`, `base64 -d`) in the node's session shell.
    In PowerShell `ls` is `Get-ChildItem`, which has no `-Ap`, and `touch`
    does not exist.
  - **Now, file operations:** they run through PowerShell, which every
    Windows has. They use .NET's file APIs, which take paths literally, so
    brackets and wildcards in names are safe. They exit 1 with the error
    message on stderr when they fail.
  - **Encoding:** listings and file contents travel as base64 of their UTF-8
    bytes, and error messages as raw UTF-8 bytes, so non-ASCII names, text
    and errors survive PowerShell's console code page.
  - **Quoting:** the scripts use no double quotes, which would pass through
    Windows' command-line quoting.
  - **Git Bash:** a Windows node whose shell is Git Bash (with `/c/…` paths)
    keeps the POSIX commands, which work there.
- **Windows paths in `:ide`, from any client.**
  - **Path rules:** the tree, git, the terminal panel and the AI agent now
    handle a Windows node's paths under Windows rules (drive letters,
    shares, `\`, case-insensitive) even when the client runs on macOS or
    Linux. Before, the client's own POSIX rules turned `\\server\share` into
    `/server/share` and `C:\` into `C:`, and refused every new file in a
    share as "outside the workspace".
  - **Agent paths:** the agent's absolute paths (`C:/Users/u/x.dart`, as git
    and the workspace report them) are used as they are, where they were
    joined onto the root.
  - **Native form:** paths are shown and sent in Windows' own form
    (`C:\Users\u`); git's `/` form (`C:/…`, `//server/share`) is accepted
    and converted.
  - **Absolute paths:** `:ide D:\proj` and `:ide \\server\share\x` are taken
    as absolute paths, where they were joined onto the working directory
    before. `:ide \proj` means the working directory's drive.
  - **Drive-relative paths:** `:ide C:src` resolves against the working
    directory when it is on that drive. Otherwise it is refused, as the
    agent's and the new-file prompt's drive-relative paths are.
  - **Roots:** a drive root keeps its `\` (bare `C:` means that drive's
    current directory), and `..` stops at a drive or share root.
  - **Git Bash:** `:ide C:\proj` opens `/c/proj`. The repository root that
    Git for Windows reports as `C:/proj` is taken as `/c/proj`, so git
    status and the change gutter line up with the tree.
  - **Gutter quoting:** the file name in the gutter's `git diff` is quoted
    for the node's shell. `cmd` takes single quotes literally, so the
    gutter was always empty there.
  - **POSIX nodes:** `:ide //srv/app` on a Linux node is `/srv/app`, not a
    Windows share. A Linux or macOS node running PowerShell (`pwsh`) takes
    `:ide /srv/app` as the absolute path it is.
- **Saving a file in `:ide` can no longer leave it truncated, and has no
  size limit.**
  - **Before:** the content was sent inside the command, base64-encoded. On
    Linux a file over about 96 KB failed to save (one argument is limited
    to 128 KiB).
  - **Now:** the content streams over the command's stdin into a temporary
    file. The file is overwritten only once all of it has arrived. It is
    filled in place, never replaced, so it keeps its permissions (POSIX) or
    attributes (Windows: a Hidden file stays hidden and can be saved). A
    Windows save is a single PowerShell run, whatever its size.
  - **Shell:** file operations run under `sh` on POSIX nodes, whatever the
    login shell. A node whose `$SHELL` is fish can save files.
  - **API:** `ClientRuntime.execute` and `executeStreaming` take an optional
    `stdin`. It is written under flow control and then closed.
- **A path check that fails is no longer taken as "missing".** When the shell
  could not run (exit code other than 0 or 1), `exists` and `isDirectory`
  report an error. Before, they returned `false`, and the IDE went on to
  create over the path.

### Tests

- New `test/integration/ide_remote_workspace_test.dart` (tagged `windows`).
  - **Setup:** it runs the IDE's workspace against a real node over a real
    Hub. On Windows it goes through PowerShell, and elsewhere through the
    POSIX commands.
  - **Coverage:**
    - the root's native form, including a `/`-separated root;
    - the file tree browsing the node;
    - listing, including dot-entries and non-ASCII names;
    - creating files with missing parents, and again keeping content;
    - creating directories;
    - non-ASCII writes and reads;
    - a 460 KB write, past every command-line and channel-window limit,
      then truncation;
    - a failed write that creates nothing;
    - an overwrite that keeps the file's permissions;
    - an empty file;
    - a path with a quote, brackets and spaces;
    - missing paths and failures;
    - a non-ASCII error message;
    - `exec` in the root.
- New `test/unit/ide/ide_windows_test.dart`.
  - **Paths:** Windows root resolution (relative, absolute, shares, drive
    roots, the current drive, shell family vs cwd), and POSIX paths
    unchanged, including `//`. Also `resolveInWorkspace`'s sandbox under
    both rules.
  - **IDE parts:** the file tree and git on share and drive roots.
  - **Scripts:** the PowerShell scripts' quoting, no double quotes, UTF-8
    failure messages, the path probes, and the order of a write (stdin to
    a temporary file, then the target).
- `test/unit/ide/remote_workspace_test.dart`:
  - a write's content sent on stdin, and a 300 KB write keeping the file's
    mode;
  - PowerShell used for a Windows root (and POSIX for Git Bash);
  - probe failures and exit-code-only errors.

## 1.64.1

### Fixed

- **A PowerShell session on a Windows node no longer shows each command line
  echoed above its output, nor a stray `PS>`.** For example, `ls` printed
  `ls ; [Console]::Out.Write('__OMNYSHELL_CWD_…`.
  - **Cause:** PowerShell, reading its commands from a pipe as these
    sessions do, writes its prompt before reading each line, then echoes the
    line it read, ending with `\n`. This is the same in Windows PowerShell
    5.1 and PowerShell 7, as recorded on CI. The init line's `function
    prompt { '' }` makes the prompt `PS>`, PowerShell's fallback for an
    empty prompt; it does not remove it. The client assumed a piped
    PowerShell neither prompts nor echoes. Its own prompt redraw usually
    hid the `PS>`, leaving the rest of the line, the echo, visible. Earlier
    versions showed fragments; the longer markers in 1.63.4/1.64.0 made whole
    lines show.
  - **Now:**
    - **A sentinel prompt:** the session's init line sets the prompt to a
      per-session sentinel (`CwdMarker.promptSentinel`). It is written in two
      halves, so the init line's own echo never contains it.
    - **What is dropped:** every line PowerShell reads comes back as one
      output line starting with that exact string, and the client drops it
      whole (a new `EchoFilter`, used for the PowerShell dialect). That holds
      whoever sent the line: commands, markers, keystrokes typed ahead, or a
      line sent before the first prompt.
    - **The one exception:** the line read before the sentinel exists, the
      init line itself after the default `PS C:\…> ` prompt, is dropped by
      its known text.
    - **What is left alone:** nothing else is touched, so a nested `pwsh`'s
      prompt or a REPL's `>` shows as it is.
    - **Holding back:** a sentinel is written before the next line is even
      sent, so a line start that may still become one is held until its line
      completes. Nothing else is held, and a chunk with no prompt in it
      passes through uncopied.
    - **Resumed sessions:** a session resumed from an earlier connection
      already has the sentinel prompt.
  - **Client-side only:** it works with nodes of any version, including the
    1.63.3 node this was reported against.
- **Windows PowerShell 5.1 error messages no longer show the client's marker
  code.** An error quotes the failing line, about 80 characters of it:
  ```
  At line:1 char:1
  + Get-Item … ; $__omnyLc=$LASTEXITCODE;if($n …
  ```
  It quoted the marker the client appends to every command, and for an AI
  agent run also its exit-code prefix. The marker has to ride on the
  command's line, since a program reading stdin would take a separate line
  as input. So the client now leaves 256 blanks between the command and
  what it adds around it, and the quoted window holds only the command.
  PowerShell 7's shorter error format never quoted the line.

### Tests

- **`update_command_test.dart` no longer damages the real pub cache on
  Windows.** It linked its throwaway pub cache's `hosted`/`git` folders to the
  real cache, so `pub get` could resolve offline. On Windows those links are
  junctions, and deleting the throwaway cache went through them and removed
  packages from the real cache. On CI, the AI tests then failed to load
  `package:http/testing.dart`. On Windows the throwaway cache now downloads
  what it needs, with no links. Elsewhere the links are removed by what they
  are, without following them, and the temporary directory is left in place
  if any link survives.
- New `test/integration/powershell_session_test.dart` (Windows). It runs real
  `powershell.exe` and `pwsh.exe` sessions through the controller as the CLI
  does. Cases:
  - output without a final newline
  - 3,000 lines over many chunks
  - an error and the command after it
  - non-ASCII and 2,000-character command lines
  - `cd`
  - AI agent runs: output, and exit codes 0, 1 and a program's own
  - input typed into a command reading stdin
  - a line typed ahead

  Each checks that no prompt sentinel, echoed line or marker reaches the user
  (it found the error-message leak above).
- New `test/integration/powershell_pipe_test.dart` (Windows). It starts
  `powershell.exe` and `pwsh.exe` the way a node does, sends the client's
  protocol, and pins down what comes back: the default prompt and then the
  sentinel before each line read, the echoes, `\n` endings. It also checks
  that the filter leaves exactly the markers and the command's output. So a
  change in PowerShell's behaviour fails here first.
- Unit tests for the filter. They replay that transcript, whole and one byte
  at a time, and cover:
  - the prompt held across a command boundary
  - typed-ahead lines, and a line sent before the first prompt
  - a nested `pwsh`'s prompt and a `>` shown at once
  - the sentinel mid-line, and near-misses
  - the init echo dropped only once, and resumed sessions
  - an uncopied pass-through
- Controller tests replay the same format for commands, AI agent runs,
  `Read-Host` input, stderr, resumed sessions and another code page.
- `list_shortcut_test.dart` (Windows) runs real `powershell.exe` and
  `pwsh.exe` sessions, locally and over the Hub, and checks that the output
  is exactly the command's: no echo, no marker, no `PS>`.

## 1.64.0

### Added

- **`omnyshell update`** updates omnyshell the way it was installed, then the
  hub/node services running it.
  - **Install method:** it works out how the running omnyshell was installed,
    from the `pubspec.lock` either tool leaves beside the package:
    `dart pub global activate` (the pub cache's `global_packages`) or
    `dart install` (its `app-bundles`). It also reads the source: pub.dev,
    another repository, git (URL, ref, path) or a local path. Then it runs
    the same tool with the same source (`dart pub global activate omnyshell`,
    `dart install omnyshell`, `--hosted-url`, `--source git …`,
    `omnyshell@{git: …}`, …).
  - **Versions:** for a hosted package it compares with the repository's
    latest version and does nothing when up to date (`--force` reinstalls).
    `--to <version>` installs a given version, and `--check` only reports.
    `--dry-run` prints the commands; `-y` skips the confirmation.
  - **Services:** it then refreshes each installed `hub`/`node` service by
    running the newly installed binary (`service reinstall`). A service
    records the executable that installed it, and a `dart install` upgrade
    moves that executable to a new version folder. A running service is
    restarted; a stopped one stays stopped. `--no-services` skips this.
  - **System services need administrator rights.** Unless already running as
    root/Administrator, `update` asks for them: `sudo` (password prompt) on
    Linux and macOS, the UAC prompt on Windows (the elevated run's output is
    shown from `~/.omnyshell/update.log`). Where it can't ask (`--no-elevate`,
    no terminal, a remote session on Windows), it prints the exact command to
    run as administrator. System services installed with `sudo` are recorded
    in root's registry, so they are found by their systemd unit or
    LaunchDaemon file.
  - **Inside a node's own session**, the service refresh runs detached (a
    transient `systemd-run` unit on Linux, since a service restart kills its
    whole cgroup; a new session elsewhere), so restarting the node can't kill
    the refresh halfway. Progress goes to `~/.omnyshell/update.log`.
  - **Refused cases:** `sudo omnyshell update` on another user's installation
    is refused, since it would write root-owned files into their pub cache.
    An omnyshell run from a checkout (`dart run`) or built by hand is reported
    as not updatable in place.
  - **Safeguards:**
    - **Latest version unknown:** when it can't be read (offline, or a
      repository that needs a token), `update` changes nothing rather than
      reinstall and restart the services blindly. Use `--to` or `--force`.
    - **Services left on the old binary:** they are named, with the command
      that refreshes them. This covers `--no-services`, a declined prompt, and
      no way to ask. A `dart install` upgrade replaces their binary, so they
      would otherwise fail at their next start.
    - **Declined UAC prompt:** it is reported as a failure, with the
      administrator command, never as success.
    - **Detached refresh:**
      - On Linux, the background unit gets `HOME` and the related variables
        passed on, which a system unit lacks and the service registry needs.
      - On Windows, it starts through WMI (`Win32_Process.Create`), outside
        the node task's job object, which stopping the task would kill.
    - **Administrator log:** the elevated refresh logs to
      `update-admin.log`, so root never takes ownership of the user's
      `update.log`. A log that can't be written no longer fails the refresh.
    - **The version asked for:** the new `dart install` binary is taken from
      the folder of the version installed (not just the newest one), and a
      version mismatch is reported.
    - **Descriptor quoting:** `dart install` descriptor values (URLs, paths,
      constraints like `>=1.60.0`) are single-quoted for YAML.
    - **macOS root:** root's own installation under `/private/var/root` is
      recognised as such under `sudo`.
- **Node sessions carry `OMNYSHELL_NODE`** (the node id), so a program can
  tell it runs inside that node.

### Tests

- New `test/integration/update_command_test.dart` (tagged `windows`, so the
  Windows job runs it through pub's `.bat` wrapper). It path-activates a copy
  of the package into a throwaway pub cache, then runs `update --check`,
  `--dry-run`, `--to` (refused) and a real update through the wrapper. It also
  checks detection from source, and the service-refresh worker in the
  foreground and detached. Every per-user directory points into a temporary
  folder, and the throwaway cache links `hosted`/`git` to the real one so
  `pub get` resolves offline. The copy keeps the activation's `pub get` away
  from the checkout's `.dart_tool`.
- Unit tests for detection, including a path activation through a
  symlinked checkout path (compared resolved; macOS's `/var` → `/private/var`
  had broken it), the update command for every method × source, the
  launcher, the version lookup (timeouts, missing `latest`), the `sudo`
  refusal, and the elevation forms.

### Changed

- `service reinstall` and `update` share the "reinstall from the recorded
  config" step.

## 1.63.4

### Fixed

- **On Windows, new sessions now see environment changes made while the node
  runs** (for example a `PATH` edited in System Properties, `setx`, or an
  installer adding itself to `PATH`).
  - **Cause:** every session inherited the node process's environment, a
    snapshot taken when the node started. A node running as a service runs for
    days, so a tool installed afterwards stayed "not recognized" in every new
    session until the node was restarted.
  - **Now:** each session rebuilds the system and user variables from the
    registry with `CreateEnvironmentBlock`, the way Explorer does for a newly
    launched program: `REG_EXPAND_SZ` values are expanded, and the user `Path`
    is appended to the system one. If the registry can't be read, sessions
    fall back to the node's environment. Applies to the pipe backend (shell
    and exec sessions) and the winpty backend.
  - **What the node's launcher set is kept.** The node compares its own
    environment with the registry as it was when the node started. A
    variable it merely inherited follows the registry: it is updated, added,
    or removed when the registry removes it. A variable the launcher set
    (`OMNYSHELL_HOME`, a venv, a developer prompt, a CI step) is kept, and one
    it removed stays removed. `PATH` entries that only the launcher added stay
    ahead of the registry's current `PATH`, and entries it dropped stay
    dropped, so a node or `omnyshell local` started from such a prompt keeps
    its tools. If the registry can't be read when the node starts, the next
    session tries again, rather than the refresh staying off. A baseline read
    that late may already include later registry additions, so in that case
    variables missing from the node's own environment simply follow the
    registry instead of counting as removed by the launcher.
  - **The node profile still overrides everything, and its `PATH` is now the
    session's only `PATH`.** The session environment is now built in one
    case-insensitive map. Before, Windows' `Path` and a profile's `PATH`
    could reach the child as two variables, and the first one would shadow
    the profile's. Git Bash and PowerShell are looked up on that `PATH`,
    profile entries included. They are not looked up on a `PATH` the client
    sends with its request: that would let a client choose which `bash.exe`
    the node runs, which a node policy (it vets the command) would not catch.
  - **winpty follows the Git install on the session's `PATH`.** It is chosen
    per session, so the DLL always matches the bash it drives, and Git
    installed after the node started is picked up. A failed spawn now only
    disables that install's winpty. A child that `CreateProcess` refuses for
    reasons specific to that request (such as a missing start directory)
    falls back for that session only. When winpty can't be used, the pipe
    backend reuses the environment already computed instead of reading the
    registry and profile again.
  - **The interactive shell choice follows `PATH` too.** Git Bash, `pwsh` and
    `powershell` are looked up on the refreshed `PATH`. The probe result
    (which runs `bash -c "exit 0"` to rule out the WSL stub) is cached until
    `PATH` changes, or until a default install location (`%PROGRAMFILES%\Git`
    and the like) appears or disappears, not for the node's lifetime. So
    installing Git Bash, even "from Git Bash only" without touching `PATH`,
    or PowerShell 7 takes effect for the next session, and TAB completion no
    longer re-probes bash on every request.
- **A running node now applies `profile.yaml` edits to new sessions** (all
  platforms). Before, the profile was read once at `node start`, so an edit,
  or a `node profile sync` run from another terminal, needed a node restart.
  - The node reads the file before each session and re-parses it only when
    its text has changed. Text is compared rather than the modification time,
    which can be too coarse to tell two quick edits apart.
  - `${VAR}` references are expanded per session against the environment the
    session inherits. So `PATH: "C:\tools;${PATH}"` follows a Windows `PATH`
    changed in the registry instead of freezing it.
  - An edit that doesn't parse leaves the last good profile in effect, and the
    node logs one warning for it. A broken profile at start still stops the
    node, as before, and so does one that exists but can't be read
    (permissions, invalid UTF-8). A deleted profile means an empty one. A
    profile that can't be read later (for example while another process holds
    it on Windows) leaves the current one in effect, with one warning.
  - `node profile sync` now writes `profile.yaml` atomically (a temp file
    renamed over it), so a node never reads a half-written profile. A
    symlinked profile (into a dotfiles repo, say) is written through and the
    link kept, and the file's permissions carry over, so a `chmod 600`
    profile holding secrets stays private.
  - A profile `HOME` now sets the start directory per session too.
  - Open sessions keep the environment they started with. `node profile sync`
    now says so instead of asking for a restart.
  - New `LiveNodeProfile`, and an optional `baseEnvironmentFor` on
    `ProcessShellBackend`, `ScriptPtyShellBackend` and `WinptyShellBackend`
    that supplies the base environment per session.
- **A PowerShell session on a node without git no longer prints
  `CommandNotFoundException` errors after every command.**
  - **Cause:** the prompt marker always ran `git rev-parse` and
    `git status`. `2>$null` hides git's own stderr but not PowerShell's
    error when the `git` command does not exist.
  - **Now:** the first marker of a session checks for git with
    `Get-Command -ErrorAction Ignore` and caches the answer, and later markers
    skip the git query when git is absent, leaving branch and status empty.
    The POSIX marker was already silent, because there `2>/dev/null` also
    covers "command not found".
- **The PowerShell marker no longer writes an error on pwsh for Linux and
  macOS.** The admin check used the Windows principal API, which throws there.
  It now checks for the `root` user on those systems.
- **The AI agent now sees the exit code of commands it runs in a PowerShell
  session.** Only the POSIX agent marker reported it, so on PowerShell every
  command counted as a success. The PowerShell agent marker now captures `$?`
  and `$LASTEXITCODE` before its own statements reset them. It reports 0 on
  success, a native program's own code, or 1 for a failed cmdlet. `cmd`
  still reports no exit code.
  - The agent's command first clears `$LASTEXITCODE`, after saving it. So a
    failed cmdlet run after a failed program reports 1, not that program's
    stale code. The user's previous value is restored when the command set
    none.
  - A command that fails with `$LASTEXITCODE` at 0 also reports 1, not 0.
    Two cases: a line that fails after a program in it succeeded
    (`git fetch; Get-Item nope`), and Windows PowerShell 5.1 treating a
    program that wrote to stderr under `2>&1` as failed even though it
    exited 0.
- **`$LASTEXITCODE` in PowerShell now keeps the user's own value.** The
  prompt marker's `git status` used to overwrite it after every command
  (with 0, or 128 outside a repo), so `.\build.exe` followed by
  `$LASTEXITCODE` showed git's code. Both markers now save it first and
  restore it last. If it was unset, the one git created is removed. `$?` is
  read-only and still reflects the marker.

### Changed

- **The prompt marker that runs after each command does less work** (POSIX and
  PowerShell).
  - One `git status --porcelain -b` gives both branch and status. Inside a
    work tree, the `git rev-parse --abbrev-ref HEAD` call is gone, so each
    prompt there runs one git process instead of two. `rev-parse` now runs
    only where `git status` fails, outside a work tree, so the branch still
    shows inside `.git/` or a bare repo. A repo with no commits yet now shows
    its branch name, and a detached HEAD still shows `HEAD`.
  - The privilege (root/Administrator) is resolved by the first marker of a
    session and cached in an unexported shell variable (`__omny_pv`, or
    `$__omnyPv` in PowerShell), so `id -u` (or the Windows principal lookup)
    no longer runs on every prompt.

### Tests

- New `test/unit/backend/live_environment_test.dart` (block parsing,
  case-insensitive overlay) and `test/integration/windows_live_environment_test.dart`
  (tagged `windows`). The Windows test edits `HKCU\Environment` after the test
  process starts, then checks that a new variable, a `REG_EXPAND_SZ` value and
  a program added to the user `Path` all reach a new session, and that the
  profile still wins. The `Path` case edits the real user `Path`, so it runs
  only when `CI=true`.
- New `test/integration/prompt_marker_git_test.dart` runs the real POSIX and
  PowerShell markers in a real shell. It covers no git on PATH, a normal repo,
  staged/modified counts, a clean repo, an unborn branch, a detached HEAD, an
  upstream with ahead/behind, repeated markers, and both caches. It is tagged
  `windows`, so the Windows CI job runs the PowerShell cases too.

### Dependencies

- `omnydrive` ^1.12.4; dev: `dependency_validator` ^5.1.0, `test` ^1.33.0.

## 1.63.3

### Fixed

- **A terminal resize sent right after a PTY session opens is no longer lost**
  (the `script(1)` backend, used on macOS and Linux).
  - **Cause:** live resize sets the size on the child's tty, whose path the
    wrapper records a moment after `script` starts. A resize requested before
    that (for example a client sending its terminal size as soon as it
    attaches) was dropped silently, and the program kept the old geometry
    until the next resize.
  - **Now:** such a resize is kept and applied as soon as the path is known,
    checked every 25ms for up to 5s until the session ends. Only the latest
    size is applied.
  - New `ScriptPtyShellSession.canResizeNow` and `.hasPendingResize` report
    the state.

### Tests

- **De-flaked the macOS PTY resize test.** It resized after a fixed 300ms and
  read the size after a fixed 1s. On slow CI runners (macos-15-intel) the
  wrapper hadn't recorded the tty path within 300ms, the resize was dropped,
  and `stty` printed the original `30 100`.
- The child now waits on stdin and prints its size only when the test says
  so, and the test waits until the tty path is known instead of sleeping.
- A new test resizes immediately after start, before the path is known, and
  checks that the latest of two sizes is applied.
- Both pass in 12 parallel runs.
- **The Windows PTY tests no longer hang CI.** `resize does not throw` slept a
  fixed 400ms before sending `exit`. On a slow runner the shell missed it, the
  test timed out, and its winpty session was never closed. The session's
  reader and waiter isolates stayed blocked in `ReadFile` /
  `WaitForSingleObject`, so the VM could not exit and the job looped on
  "waiting for isolate _readerMain to check in".
  - Every real-PTY Windows test now kills its session in a tear-down.
  - The resize test waits for the shell's answers instead of sleeping.
  - The PTY and VM CI jobs now have a `timeout-minutes` limit.

## 1.63.2

### Fixed

- **The Hub's own `204`/`304` responses no longer claim `Content-Type:
  text/plain`.** The Hub serves HTTP through omnyhub on `dart:io`, which
  pre-sets `Content-Type: text/plain; charset=utf-8` on every response
  (dart-lang/sdk#64442). Requires omnyhub ^1.9.2, which removes that default
  from `204 No Content` and `304 Not Modified` responses unless a type was set.
  A cache in front of the Hub could otherwise merge the bogus type from a `304`
  into a stored page.

## 1.63.1

### Fixed

- **Cached HTTP tunnels no longer turn pages into `text/plain`.** When a
  cached response went stale and the target confirmed it with a `304 Not
  Modified`, the Hub copied the `304`'s headers onto the stored response. A
  Dart `HttpServer` target sends `Content-Type: text/plain; charset=utf-8` on
  every `304`. So after the first revalidation, a cached `text/html` page was
  served as plain text, and browsers showed its source. A `304` now never
  changes the stored body's `Content-*` fields.
- **A cookie set on a `304` is no longer shared with other consumers.** The
  same merge stored a `304`'s `Set-Cookie` in the cache, replaying one
  consumer's cookie (a session id, for example) to every consumer the entry
  was served to. The cookie now goes only to the consumer whose request
  triggered the revalidation.
- Both fixes are in omnyhub 1.9.1, now required (`omnyhub: ^1.9.1`).

### Tests

- `http_tunnel_cache_test.dart` runs through a real Hub, node and Dart
  `HttpServer` target. It adds three cases:
  - a `text/html` page revalidated three times keeps `text/html`;
  - a `304`'s `Set-Cookie` reaches only the consumer that triggered it;
  - a hit carries the same `Content-Type`, `Cache-Control`, `ETag`,
    `Last-Modified`, `Content-Language`, custom headers and `Date` as the
    original.
  
  The first two fail against omnyhub 1.9.0.

## 1.63.0

### Added

- **Response caching for HTTP tunnels: `--cache`.** An HTTP tunnel can keep an
  in-memory response cache on the Hub. Repeated requests for cacheable
  responses are then answered by the Hub without reaching the node. Turn it on
  with any of:
  - `omnyshell tunnel open … --protocol http --cache`
  - `:tunnel … --cache`
  - the dashboard's *HTTP cache* / *Cache private* toggles
  - `openTunnel(cache: TunnelCacheOptions())`
  
  The cache follows `Cache-Control` the way a shared proxy cache does
  (RFC 9111):
  - **Stored:** `public`, `max-age`, `s-maxage` or `Expires`.
  - **Not stored, unless an option allows it:** responses without
    `Cache-Control` or `Expires` (`--cache-default-ttl 5m` caches them), and
    `private` responses (`--cache-private`).
  - **Never stored:** `no-store`, and responses that set a cookie.
  - **Always checked with the target first:** `no-cache`.
  - **Skip the cache:** requests carrying `Authorization`, `Range` or a body.
  
  How it behaves:
  - Stale copies with an `ETag` or `Last-Modified` are checked with the target
    and refreshed by a `304`.
  - The consumer's own `no-cache`, `max-age` and `no-store` are honoured, so a
    browser hard refresh reaches the target.
  - Each `Vary` value is cached separately.
  - A successful `POST`, `PUT`, `PATCH` or `DELETE` drops its path's copies.
  - Responses report `X-Cache: HIT | MISS | REVALIDATED | BYPASS | STALE` and
    `Age`.
  
  Options: `--cache-size` (defaults to the Hub's limit), `--cache-max-entry`
  (default 8 MiB), `--cache-private`, `--cache-default-ttl`.
- **Hub memory limits for tunnel caches.** Caches live only in the Hub's RAM
  and are dropped when their tunnel closes.
  - `hub start --tunnel-cache-max-per-tunnel` (default **32 MiB**): a larger
    `--cache-size` is lowered to it, and the client is told
    (`cache: … (requested 1 GiB, limited by the Hub)`).
  - `hub start --tunnel-cache-max-total` (default **128 MiB**): shared by
    every tunnel, evicting the least recently used entries across them.
  - `0` disables tunnel caching; tunnels then open without a cache and the
    client warns.
  - The Hub prints its limits at start, and `tunnel list`, `:tunnel ls` and
    the dashboard show usage (`cache 1.2 MiB/32 MiB · 340 hit / 41 miss`).
- **HTTP timeouts for every HTTP tunnel**, following common reverse-proxy
  behaviour. `0` disables a limit:
  - `--http-response-header-timeout` (default 60s): no response head in time →
    `504 Gateway Timeout`.
  - `--http-idle-timeout` (default 5m): a started response that stalls is cut
    off.
  - `--http-client-timeout` (default 60s): a consumer that doesn't finish its
    request head → `408 Request Timeout`. Idle keep-alive time is not counted.
  - `--http-max-duration` (off unless given): caps a whole request/response.
  - A target that closes or refuses the connection before responding → `502
    Bad Gateway`.
  - With `--cache`, a `stale-if-error` copy is served instead of a `502`/`504`.
  - After a failure that consumer connection closes, because a late response
    must never answer the wrong request.
- `TunnelCacheOptions`, `TunnelHttpTimeouts` and `TunnelCacheStats`, carried on
  `TunnelOpenRequest`/`TunnelOpened`/`TunnelInfo`/`TunnelHandle`. A request for
  caching or timeouts on a plain TCP tunnel is rejected with `requires_http`.

### Changed

- **HTTP tunnels now apply the default timeouts.** Before, a silent target kept
  the consumer waiting indefinitely; now it gets a `504` after 60s. Pass
  `--http-response-header-timeout 0` (and the other options) to restore the
  old behaviour.
- **Consumers of an HTTP tunnel get a status when the dial fails.** If the node
  can't reach the target, the consumer now gets `502 Bad Gateway` instead of a
  bare connection close.
- Requires `omnyhub` ^1.9.0 (`HttpRelay`, `HttpCache`, `HttpCacheBudget`).

### Fixed

- **`X-OmnyShell-Tunnel-Id` now matches the short id `tunnel list` shows.**
  Tunnel ids are base64url and can contain `-`. The header used a short-id
  helper that strips `-`, so for such ids it disagreed with the listed short
  id, and it couldn't be passed to `tunnel close`.

### Tests

- `test/integration/http_tunnel_cache_test.dart` runs through a real Hub, node
  and HTTP target. It covers:
  - hits shared across consumer connections, with stats in `tunnel list`;
  - private and default-TTL caching, and `Set-Cookie` / `Authorization`
    never being cached;
  - the per-tunnel limit lowering a request, and a Hub with caching disabled;
  - `requires_http`;
  - a real `504` from the response-header timeout, and `502` from a target
    that drops or refuses the connection;
  - the cache's memory returned to the budget on close;
  - `@local` tunnels;
  - pipelined order.
- Unit tests:
  - size and duration parsing;
  - the shared flag rules and messages;
  - wire round-trips for the new fields;
  - `:tunnel` cache and timeout flags, warnings and `ls` usage;
  - the dashboard toggles and cache column.
- 270 of the 272 changed executable lines in `lib/` are covered. The two left
  are a socket-write error handler and an already-closed guard.

## 1.62.0

### Added

- **HTTP tunnels: `--protocol http`.** A tunnel can now say it carries HTTP
  (`omnyshell tunnel open <node> <port> --protocol http`, `:tunnel <port>
  --protocol http`, the dashboard's *HTTP headers* toggle, or
  `openTunnel(protocol: TunnelProtocol.http)`). The Hub then adds forwarding
  headers to every request it relays to the target, keep-alive included:
  `X-Forwarded-For`, `X-Real-IP`, `X-Forwarded-Proto` and `X-Forwarded-Ssl`
  (`http`/`off`, or `https`/`on` with `--secure`), `X-Forwarded-Host`,
  `X-Forwarded-Port`, RFC 7239 `Forwarded`, `Via: 1.1 omnyshell-hub`, a fresh
  `X-Request-Id`, and `X-OmnyShell-Tunnel-Id` / `-Node` / `-Owner`. Values the
  consumer already sent are kept and the Hub's appended, so the target should
  trust the right-most entry; the single-valued `X-Real-IP`, `X-Forwarded-Ssl`
  and `X-Request-Id` are set only when absent. Bodies, responses and upgraded
  (WebSocket) streams are untouched, and non-HTTP/1.x traffic passes through.
  The Hub does the rewriting because only it sees the consumer's address and
  terminates its TLS. A Hub that predates this opens the tunnel as plain TCP
  and the CLI warns; an unknown protocol from a newer client is rejected with
  `unsupported_protocol`. Plain (`tcp`, the default) tunnels are unchanged.
- `TunnelProtocol`, `TunnelInfo.protocol` / `.scheme`, `TunnelHandle.protocol`
  / `.scheme` / `.publicAddress(hubHost)`, and `HubBroker.tunnelViaName`.
- `tunnel list`, `:tunnel ls` and the dashboard show `http://` for HTTP
  tunnels.

### Changed

- Requires `omnyhub` ^1.8.0, which supplies the header rewriter
  (`HttpRequestHeaderRewriter` + `ForwardedHeaders`).

### Tests

- `test/integration/http_tunnel_test.dart`: real `HttpClient` → Hub → node →
  `HttpServer` over one keep-alive connection (including a chunked 300 KB
  upload), checking every header; HTTPS via `--secure`; append behaviour for
  client-sent headers; a WebSocket through an HTTP tunnel; an `@local` HTTP
  tunnel; and a plain TCP tunnel leaving HTTP untouched.
- A broker-level test that an unknown protocol is rejected; wire round-trips
  for `protocol` on `TunnelOpenRequest`, `TunnelOpened` and `TunnelInfo`
  (including a legacy Hub's reply); `TunnelHandle.publicAddress`; `:tunnel
  --protocol` parsing, the downgrade warning and bad values; and the dashboard
  toggle. Every changed executable line in `lib/` is covered.

## 1.61.2

### Added

- **Deep git scan in the IDE file tree (`g`).** Directories used to show a git
  status only when they were entirely untracked, so a collapsed folder gave no
  hint of the changes inside it. Pressing `g` in the tree rescans with
  `git status -uall` and marks every folder above a change. A folder whose
  changes all share one status shows that status (e.g. `?` for only untracked
  files), a mix shows `M`, and a conflict below shows `!`. The status bar
  reports how many files and directories changed. Deep mode then stays on for
  the rest of the session, so saves and agent edits keep folders up to date.

### Changed

- **The IDE file tree shows dot-files by default.** Entries such as `.github`,
  `.gitignore` and `.env` were hidden until `.` was pressed, so they were easy
  to miss. Now they are listed from the start, and `.` hides them. Only
  version-control internals (`.git`, `.hg`, `.svn`) are always left out.

### Fixed

- **Answering `q` at the AI agent's "Abort the AI agent?" prompt now aborts.**
  After a Ctrl-C, `q` was read as "no", so the run kept going. The leftover
  confirmation then made the next Ctrl-C abort without asking.
- **The IDE terminal on a remote node no longer garbles non-ASCII output.** Each
  output chunk was decoded on its own, so a character such as `ü` split across
  two chunks showed as `��`. Output is now decoded across chunks.

### Tests

- Coverage raised for the AI client commands, file transfer and `:drive`
  commands, local commands (`:ping`, `:latency`, `:tunnel`, `:tree`, `:detach`),
  `:ide`, the IDE remote workspace, the WebSocket connection and the tunnel
  registry.
- New optional parameters so tests stay off the real home and terminal:
  `addFileTransferCommands(driveHome:)` sets where `:drive` keeps its mount
  store, `addIdeCommand(launch:)` / `IdeCommand(launch:)` replace the IDE
  launcher, and `runIdeApp` takes `terminal:` and `loadAiConfig:`. Defaults are
  unchanged.

## 1.61.1

### Fixed

- **`service reinstall` no longer duplicates the runtime in the service
  command.** A service installed while omnyshell ran under the Dart VM records
  its pub-cache snapshot ahead of `<role> start`. Reinstalling with no options
  reused those arguments as-is and kept the old snapshot. The AOT binary then
  ran `omnyshell <old snapshot> hub start …`, and after an SDK upgrade the VM
  ran two snapshots. With `dart_service_manager` 1.4.0 the registry records the
  script apart from the command, so reinstall rebuilds from the command alone.
  Reinstalling an affected service once repairs it.
- **`service info` shows the full command** a Dart VM service runs, including
  its script. dart_service_manager 1.4.0 keeps the script out of
  `entry.arguments`, so `info` now prints `entry.commandLine` instead.

### Changed

- Requires `dart_service_manager` ^1.4.0.

## 1.61.0

The installers can hand over a shell, or a `PATH`, that already finds
`omnyshell`, so scripts can use it on the very next line.

### Added

- **`--print-env`**: the installer prints only the `PATH` setup on stdout (all
  other output now goes to stderr), so
  `eval "$(curl … | sh -s -- --print-env)"` applies it to the calling shell.
  `install.ps1` prints PowerShell syntax, for `… | Out-String | Invoke-Expression`.
  An installer cannot change the shell that started it, so until now only new
  terminals found `omnyshell`.
- **`--shell`**: once installed, the installer starts a shell that inherits the
  updated `PATH`. On Linux and macOS it replaces itself with `$SHELL`. On Windows
  it starts `cmd.exe` when launched from `install.bat`, otherwise PowerShell.
- **`--shell-cmd <cmd>`**: runs `<cmd>` in that shell first (implies
  `--shell`). With a terminal, the shell stays open afterwards. Without one, as
  in CI, only `<cmd>` runs and the installer exits with its status.
- All three are also `OMNYSHELL_PRINT_ENV`, `OMNYSHELL_SHELL` and
  `OMNYSHELL_SHELL_CMD`. install.md has a new "Using omnyshell right after
  installing" section.

### Fixed

- **No more misleading pub warning during install.** `dart pub global activate`
  warned that the pub cache's `bin` "is not on your path" and printed an
  `export PATH` line, although the installer adds that directory to `PATH`
  itself. The installer now puts it on its own `PATH` before activating.
- **Windows sessions could get a prompt directory of `\r`.** winpty sometimes
  returns the cursor to column 0 before a line's CRLF, so a completion marker
  arrived as `<token>\r\r\n`. The parser dropped one `\r` and took the other
  as the reported directory. A ping (completion only) then overwrote the
  prompt's cwd with a carriage return, corrupting the prompt and making TAB
  completion's `chdir` fail. Carriage returns are now stripped from every
  marker field. This also made the Windows `winpty_marker_test` fail about one
  run in seven. That test now waits for each marker instead of sleeping a fixed
  800 ms: the Git Bash marker alone takes up to 0.8 s on an idle CI runner.

## 1.60.0

One command installs OmnyShell on Linux, macOS and Windows, and `l` lists the
current directory on any shell.

### Added

- **One-command installers: `install.sh`, `install.ps1` and `install.bat`.**
  `curl -fsSL …/install.sh | sh` (Linux, macOS, WSL) or
  `irm …/install.ps1 | iex` (Windows) installs everything `omnyshell` needs,
  without asking questions. When Dart is missing it comes from the system's
  usual source: Homebrew, Google's apt repository, pacman, winget, Chocolatey
  or Scoop, falling back to the official checksum-verified SDK download in the
  user's home. An existing Dart older than 3.10.9 is upgraded with whatever
  installed it, including `flutter upgrade`, asdf, mise and FVM. The installer
  then adds git, openssl and `script` (Git for Windows and OpenSSL on Windows),
  runs `dart pub global activate omnyshell`, and puts the pub-cache `bin` on
  `PATH` through a marked block in the shell profile, or the user `PATH` on
  Windows. Re-running it updates. Options work as flags or `OMNYSHELL_*`
  variables: `--version`, `--source`, `--git`, `--no-tools`,
  `--no-modify-path`, `--no-sudo`, `--dart-method`, `--no-dart-upgrade`,
  `--reinstall-services`, `--dry-run` and `--uninstall`. `install.md` documents
  them, and a new CI workflow runs the installers on Ubuntu, Debian, Fedora,
  Arch, macOS and Windows.

- **The `l` shortcut.** Typing `l` in an interactive session (`connect`,
  `resume`, `local`, or any embedder of `InteractiveShellController`) lists the directory with hidden entries
  and human-readable sizes, translated for the session's shell: `ls -alh` on
  POSIX shells (GNU and BSD `ls` both accept it), `Get-ChildItem -Force` with a
  1024-based `Size` column on PowerShell, and `dir /a` on `cmd.exe`, which has
  no human-readable size format. Anything typed after `l` (paths, extra flags)
  is passed through. Sessions source no rc file, so a user's own `l` alias was
  never available there. Commands the AI agent runs are not expanded.

## 1.59.0

Sessions can run the Dart CLIs installed on the node — `omnyshell` included.

### Added

- **The pub cache `bin` directory is on every session's `PATH`.** OmnyShell is
  a Dart CLI installed with `dart pub global activate`, and so is much of what
  an operator reaches for once connected; those executables live in the pub
  cache's `bin`, which is on `PATH` only because a shell rc put it there.
  Sessions source no rc, so `omnyshell` was missing from the very shell
  OmnyShell had just opened. Each backend (pipe, `script` PTY and winpty) now
  appends that directory — `$PUB_CACHE/bin`, else `~/.pub-cache/bin`
  (`%LOCALAPPDATA%\Pub\Cache\bin` on Windows) — when the session's `PATH` does
  not already carry it. It is appended, not prepended, so the inherited or
  profile `PATH` keeps precedence, and nothing is added when the directory does
  not exist.

### Fixed

- **A local IDE command whose output nobody read never reported its exit
  code.** `ProcessCommandRunner` awaited the close of its output stream before
  completing `CommandExecution.exitCode`; that stream is single-subscription,
  and a close is only delivered once something listens, so a caller that wanted
  the exit code alone waited forever. The exit code is now reported first and
  the close is left to land on its own — a listener that subscribes later still
  receives the buffered lines and the done event. The remote runner already
  worked this way, so the two now agree.

## 1.58.0

`login` now manages the sessions it saves, not just the one it is creating.

### Added

- **`omnyshell login default <hub>` switches the default Hub.** The credentials
  file has always held several sessions with one remembered default, but the
  only way to move that default was to log in again — re-typing a token that
  was already saved. The new subcommand just adopts a saved session as the
  default (`--hub <url>` works in place of the argument, and `use` is accepted
  as the verb). The Hub may be named loosely: the key verbatim, the same URL
  written differently (case, default port, trailing slash), or any fragment
  matching exactly one key, so `login default foo.example` finds
  `wss://foo.example.com:8080`. An ambiguous fragment lists its candidates
  rather than picking one.

- **`omnyshell login default` with no Hub offers the choice.** On a terminal it
  numbers the saved sessions and asks which should be the default (Enter keeps
  the current one); with no terminal it prints the listing. A bare `omnyshell
  login` — nothing to log in with — does the same, and `--list` prints that
  listing and exits.

- **`omnyshell login validate [<hub>]` re-checks a saved session.** It replays
  the real auth handshake, so a revoked token, a rotated key, a deleted seed
  file or an unreachable Hub is found here rather than in the middle of the
  next command. It checks the default Hub, the Hub named as an argument (or
  with `--hub`, matched as loosely as above), or every saved session with
  `--all`, reporting each as `OK (roles: …)` or `FAILED: <reason>` and exiting
  non-zero if any failed. A `--ca` or `--insecure-skip-verify` passed on the
  command line overrides what the session remembers, so a moved CA can be
  checked without logging in again.

### Changed

- `login` with a `--principal` that disagrees with the saved session for that
  Hub now says so, instead of reporting a missing `--token`: it is a login
  attempt that lost its secret, not a request to switch defaults.

## 1.57.2

A shell now opens where you would expect it to: the user's home.

### Fixed

- **A session starts in the user's home, not wherever the node was launched.**
  `omnyshell node start` already did this — but in the CLI rather than in the
  backend, so any embedder building its own `ProcessShellBackend` (as
  OmnyServer does) got neither. Sessions opened in the node process's own
  working directory, which for an agent installed as a service is wherever its
  binary lives: `/usr/local/bin`.

  The decision now lives in one place, `resolveStartDirectory`, in the order
  that matches who is entitled to make it: what the client asked for, then what
  the node was configured with, then the user's home, and only then the node's
  own directory. `exec` follows the same rule as an interactive shell, so the
  two agree — and `ssh` set that expectation long ago.

  A home that does not exist is skipped rather than used: handing a missing
  path to `Process.start` fails the session outright, which is worse than
  opening somewhere unremarkable.

### Changed

- All three backends (pipe, `script` PTY, winpty) resolve their working
  directory through that one function. They had drifted: the `script` PTY
  backend — the default on Linux and macOS — never expanded a leading `~`, so
  `--cwd ~/project` worked on the other two and not on it. The Windows MSYS
  path translation was duplicated across two of them, and is now applied once,
  where the decision is made.

- `_resolveNodeHome` in the CLI keeps only what is particular to it — letting
  the node profile's `HOME` override the process environment — and defers the
  rest to `existingUserHome`, so the password-database lookup a service-run
  node needs is not reimplemented beside it.

## 1.57.1

A shell on a node run as a service had no `$HOME`.

### Fixed

- **Sessions get a `HOME`, even when the node was handed none.** A node
  installed as a service runs without one: systemd gives a system unit `PATH`,
  `LANG` and even `USER`, but sets `HOME` only if the unit asks. Sessions
  inherit the node's environment, so `$HOME` came back empty on every shell and
  `exec` — and emptily rather than loudly. `cd ~` went nowhere and said nothing
  (landing you in the node's working directory), `~/…` stopped expanding, and
  anything keeping state under a home directory — git, ssh, package managers —
  wrote somewhere else.

  `resolveUserHome` now answers from the password database when the environment
  is silent: by `USER`/`LOGNAME`, then by the process's own uid, which is the
  real key and the only one left in a bare container that sets neither. Root
  falls back to `/root` where there is no password database to read at all. When
  there is genuinely no answer it says so rather than guessing — a wrong home
  would send those same tools somewhere that is not the user's.

  Applied where it matters: the two node shell backends fill `HOME` into a
  session's environment when the node process has none (never overriding one
  that is set), and `expandUserHome` and `omnyshellHome` resolve through the
  same path.

  Mostly invisible on macOS, where zsh sets `HOME` for itself at startup; a
  Debian node running `sh` shows it plainly.

### Changed

- Dependency constraints: `yaml: ^3.1.4` (from `^3.1.3`), and dev-only
  `test: ^1.32.0` (from `^1.31.1`) and `dependency_validator: ^5.0.6` (from
  `^5.0.5`). The suite passes unmodified against these versions.

## 1.57.0

The TUI IDE is now a command of its own: `omnyshell ide [path]` opens it
straight on a local directory, with no `omnyshell local .` session — and no PTY
shell — in between.

### Added

- **`omnyshell ide [directory]`.** Opens the full-screen IDE rooted at
  `[directory]` (`.`, `~/…` and relative paths are resolved; default: the
  current directory), exactly the editor the in-session `:ide` command opens —
  file-tree sidebar, tabs, syntax highlighting, git-change gutter, integrated
  terminal (`Ctrl-T`) and AI agent (`Ctrl-A`). `Ctrl-Q` returns to your shell.
  Both entry points now go through one launcher, `runIdeApp`, so their AI
  provider and `command_shield` wiring cannot drift apart. `:ide` remains the
  way to edit a **remote** node's filesystem from `omnyshell connect`; the new
  command is local-only.
- `resolveLocalIdeRoot` and `runIdeApp` are exported from
  `omnyshell_client.dart` (with `Workspace` and `LocalWorkspace`), so an
  embedder can launch the IDE the same way the CLI does.

### Changed

- **[omnyhub](https://pub.dev/packages/omnyhub) `^1.7.0`** (from `^1.5.1`) and
  `uuid: ^4.6.0` (from `^4.5.3`).

## 1.56.1

A maintenance release: dependency constraints only. No API change, no behaviour
change; the suite passes unmodified against these versions.

### Changed

- **[omnyhub](https://pub.dev/packages/omnyhub) `^1.5.1`** (from `^1.3.0`). 1.4.0
  and 1.5.0 are on-demand TLS releases (async `DomainPolicy`,
  `LetsEncryptTls.autoIssue`, `LetsEncryptTls.renewBefore`) and 1.5.1 is a
  dependency bump beneath them. Their changes are confined to the Let's Encrypt
  TLS provider, which OmnyShell does not use: the hub listener builds its TLS from
  `ReloadableFileTls.directory` or `StaticTls.context`, and nothing in the package
  touches `LetsEncryptTls` or `DomainPolicy`. 1.4.0's one breaking change —
  `LetsEncryptTls.isAllowed` now returning `Future<bool>` — has no caller here.
  The surfaces OmnyShell is built on — `OmnyHub`, `Service`, `TlsProvider`, and
  the node protocol — are unchanged.
- **[omnydrive](https://pub.dev/packages/omnydrive) `^1.12.3`** (from `^1.12.2`),
  itself only a restatement of the omnyhub constraint above.
- **Routine bumps.** `asn1lib: ^1.6.5` (from `^1.6.0`), `ffi: ^2.2.0` (from
  `^2.1.0`), `http: ^1.6.0` (from `^1.2.0`), `meta: ^1.19.0` (from `^1.18.3`),
  `path: ^1.9.1` (from `^1.9.0`).

## 1.56.0

The Hub broker can now be hosted on a listener OmnyShell does not own, so another
Hub — an [OmnyServer](https://pub.dev/packages/omnyserver) Hub, say — can serve
OmnyShell nodes on its own port, at its own path, beside its own surfaces. One Hub,
one certificate, one port, two kinds of node.

Nothing changes for a standalone OmnyShell Hub: `OmnyShellHub`'s API and wire
behaviour are unchanged, and its 808 existing tests pass untouched.

### Added

- **`OmnyShellHubService`** — the broker as an omnyhub `Service`. Mount it on any
  `OmnyHub` and OmnyShell traffic is routed to it:

  ```dart
  await hub.registerService(OmnyShellHubService(broker, mount: '/shell'));
  // nodes then dial wss://host:8443/shell
  ```

  `HubBroker` was already transport-agnostic — driven by `accept`ing connections —
  so this is only an adapter; the whole integration is one method. A node needs no
  change at all: it dials its `hubUri` verbatim, so
  `omnyshell node start --hub wss://hub:8443/shell` already works.

  The broker authenticates **in band** (it speaks first, with a challenge), so this
  route must not be given a `ConnectionAuthenticator` — one would consume the very
  frames the broker is waiting for. Note omnyhub treats a route's `null` connection
  authenticator as *inherit the hub-wide one*, not *none*.

- **`NodeConfig.home`** overrides the directory a node persists its UID under
  (`<home>/.omnyshell/node.uid`). The UID file is keyed by the machine, so two node
  runtimes in one process — an OmnyShell node embedded beside another agent, or
  several nodes in a test — otherwise contend on the same file and warn about the
  UID changing under them. Mirrors the existing `gitCredentialsHome` escape hatch.

### Changed

- **`OmnyShellHub` is rebuilt on omnyhub's `OmnyHub`.** It hosts an
  `OmnyShellHubService` at `/` (which matches every path — a standalone Hub upgrades
  a WebSocket regardless of what the peer asked for, so existing clients dialling
  `wss://host:8443` are unaffected).
  - TLS is now an omnyhub `TlsProvider`: `StaticTls` for a `securityContext`,
    `ReloadableFileTls` for a `tlsDirectory`. Certificate renewal still rebinds the
    listener gap-free — established connections drain on the old one while new ones
    land on the fresh certificate — but omnyhub performs it, and reports it as
    `TLS certificate renewed` rather than the old `…rebound…`.
  - The hub's lifecycle, TLS and unhandled-error messages are bridged into
    `HubConfig.logger`, which would otherwise have gone to omnyhub's default
    no-op logger and vanished.
  - Removed `WsServerEndpoint`, the last user of `shelf` — **`shelf` and
    `shelf_web_socket` are dropped from the dependencies.**
  - `PemTlsSource` is retained: tunnels are separate raw TCP listeners and still
    use it.

## 1.55.3

### Changed

- Raise the [omnydrive](https://pub.dev/packages/omnydrive) constraint to `^1.12.2`,
  which is itself just the same omnyhub `^1.3.0` bump. `^1.12.1` already resolved to
  it, so this only makes the constraint name the version OmnyShell is built and
  tested against. No behaviour change and no API change.

## 1.55.2

### Changed

- Raise the [omnyhub](https://pub.dev/packages/omnyhub) constraint to `^1.3.0`. A
  maintenance bump only: 1.3.0 is an additive, backward-compatible control-plane
  release (heartbeat telemetry, one-way node push, connection lifecycle hooks,
  node retention, injectable node transport) whose changes are confined to its
  node protocol, which OmnyShell does not use — it rides on omnyhub's transport
  primitives (`Connection`, `Message`, `ConnectionCodec`, `TypedConnection`,
  `WebSocketConnection`) via `FrameConnection`, and those are unchanged apart from
  the new optional `TypedConnection.onDecodeError` hook. No behaviour change and
  no API change here; the full suite passes unmodified.

## 1.55.1

### Changed

- Raise the [omnyhub](https://pub.dev/packages/omnyhub) constraint to `^1.2.0` and
  [omnydrive](https://pub.dev/packages/omnydrive) to `^1.12.1`. A maintenance bump
  only: omnyhub 1.2.0 is a purely additive control-plane release (bidirectional
  node RPC, enrolment, application-defined discovery) whose changes are confined
  to its node protocol, which OmnyShell does not use — it rides on omnyhub's
  transport primitives (`Connection`, `Message`, `ConnectionCodec`,
  `TypedConnection`, `WebSocketConnection`), and those are unchanged. omnydrive
  1.12.1 is itself just the same omnyhub bump. No behaviour change and no API
  change here; the full suite passes unmodified.

## 1.55.0

### Changed

- **Transport now rides on [omnyhub](https://pub.dev/packages/omnyhub) 1.1.0.**
  The hand-written `dart:io` WebSocket adapter (`WebSocketConnection`) is replaced
  by `FrameConnection`, which wraps an omnyhub `Connection` in a
  `TypedConnection<OmnyShellFrame>`: OmnyShell's `FrameCodec` is adapted to
  omnyhub's `ConnectionCodec`, mapping control↔text and data↔binary frames.
  Node dials and the Hub listener both hand off `OmnyShellConnection`s produced by
  omnyhub's transport, so the two packages share one connection/TLS stack. The
  protocol core (frames, control messages, channels, broker, runtimes, tunnels)
  and the browser transport (`WsChannelConnection`) are unchanged; the full
  existing suite — including the wss/TLS-dir/e2e/TestCluster integration tests —
  passes as the behavioral gate.
- Bumped `omnydrive` to `^1.12.0` (which is itself now hosted on omnyhub), so all
  three packages share the same omnyhub transport/HTTP stack.

## 1.54.0

### Changed

- **Git-drive sync pushes the node's unpushed commits to their own branch, and
  auto-sync pushes before pulling.** Using omnydrive 1.11.0's pluggable push
  policy, the node protects `main`/`master` **and the branch the drive was mounted
  to track** (those still publish to a fresh feature branch), while a branch the
  node created — or one not yet on the origin — is pushed to **directly** (created
  on the origin if absent; a diverged origin surfaces a conflict, never a force).
  A read-write **auto** sync now **pushes first, then pulls** so local commits
  reach the origin before reconciling. The client threads the mounted branch to
  the node so the policy can protect it.

## 1.53.0

### Added

- **Git drives show the current checked-out branch.** The node reports the working
  tree's branch on clone/sync; it's persisted on the mount (`MountRecord.currentBranch`)
  and shown in `omnyshell drive ls` / `drive status` (a `Branch:` line and `src@branch`
  in the list) and the dashboard TUI (a `Branch` row in the mount detail and `@branch`
  in the list).

### Fixed

- Git-drive **pull no longer crashes** when the node is on a branch that isn't on the
  origin (via omnydrive 1.10.1): the pull no-ops when there's nothing to pull, and
  otherwise fetches the branch by name and fast-forwards `FETCH_HEAD`.

## 1.52.2

### Changed

- **Dashboard: the git-credential view now reports a load summary in the status
  bar** — “No git credentials for you on <node>.” when the node has none, or
  “N git credential(s) on <node>.” — instead of silently clearing the loading
  message.

## 1.52.1

### Fixed

- **Dashboard: listing a node's git credentials no longer sticks on
  “Loading credentials…”.** The background load cleared its status only on error;
  a successful load — including an empty list (node has none registered) — now
  clears it too, so the view shows the credentials (or the empty-state hint)
  instead of a lingering loading message.

## 1.52.0

### Added

- **The dashboard TUI can now manage git credentials.** From a node's detail screen
  (Nodes → Enter), press **`c`** to open the node's git-credential view — the same
  remote, caller-scoped operations as `omnyshell drive credential --node`:
  - list your own credentials on that node (secrets masked),
  - **`a`** add a credential via a form (host + PAT, or username/password),
  - **`x`** remove the selected credential (with confirmation).
  All three go through the existing `DashboardBackend` port (extended with
  `listGitCredentials`/`addGitCredential`/`removeGitCredential`) over `ClientRuntime`,
  so the TUI stays `dart:io`-free and testable. Credentials remain scoped to the
  connected principal and never leave the node — the dashboard is HTTPS-only, matching
  the remote CLI.

### Fixed

- **TUIs no longer freeze or crash on an error.** Both the dashboard and the IDE now
  catch any exception thrown while handling a keypress and show it in the status bar
  instead of hanging or exiting. Dashboard credential loads run in the background so the
  UI stays responsive. And **all client Hub/node RPCs are now time-boxed** (list nodes/
  sessions/tunnels, peek/kill/detach, tunnel open/close, git credentials, AI proxy), so
  a connected-but-silent peer — e.g. an offline or out-of-date node — surfaces an error
  instead of leaving a view stuck (previously “Loading credentials…” could hang forever).

## 1.51.0

### Changed

- **Git credentials moved to `omnyshell drive credential`** and gained **remote
  management**. The v1.50.0 `omnyshell node git-credential` command is **removed**;
  all git-credential management is now under `drive credential`, with the mode chosen
  explicitly:
  - **`--local`** — manage credentials on **this node host**
    (`~/.omnyshell/git-credentials.json`, mode 600), with `--global` (default) or
    `--for-principal <p>`; supports `--ssh-key`/`--passphrase`.
  - **`--node <node>`** — manage **your own** credentials on a **remote** node over the
    hub (HTTPS only: `--pat`, `--username/--password`). Scoped to the calling principal:
    the hub stamps the authenticated principal, so a client can only ever read/modify its
    own credentials on that node — never the global scope or another principal's. Gated by
    the same authorization as opening a drive on the node.
  - Subcommands: `add <host>`, `list`, `remove <host>`; remote mode uses the shared
    connection flags (`--hub`, `-u/--principal`, `-t/--token`, `--key`, `--ca`, …).

## 1.50.0

### Added

- **Git drives can now authenticate to private remotes.** Adopts omnydrive 1.10.0's
  git-credential feature. A new `omnyshell node git-credential` command group manages
  per-host credentials on the **node host** that performs the clone/push:
  - `omnyshell node git-credential add <host> (--pat <t> | --username <u> --password <p> | --ssh-key <path> [--passphrase <p>]) [--principal <p>]`
  - `omnyshell node git-credential list [--principal <p>]` (secrets masked)
  - `omnyshell node git-credential remove <host> [--principal <p>]`
  Each credential is either **global** (node-wide) or scoped to a connecting
  **principal** via `--principal`. At mount time the node resolves a host's credential
  **principal-first, then global**: the connecting (hub-authenticated) principal's
  credential wins, falling back to the node's global one; one principal never sees
  another's. Credentials are stored in `~/.omnyshell/git-credentials.json` (mode 600),
  distinct from the client/hub auth `credentials.json`, and injected on the node's git
  clone/fetch/push. They are **never** sent to the hub, peers, or serialized onto a
  drive (`mounts.json`/`drives.json`). The store is loaded fresh per drive session, so
  newly added credentials take effect without a node restart.

## 1.49.0

### Added

- **The `omnyshell dashboard` TUI now covers tunnels, drive and AI.** The dashboard grew from
  the nodes/sessions view into a four-tab operator console — **Nodes**, **Tunnels**, **Drive**
  and **AI** — switched with `Tab` / `Shift-Tab` or the number keys. Each tab mirrors the full
  surface of its CLI command without typing it:
  - **Tunnels** (`omnyshell tunnel`): list active tunnels, `o` open (a modal form for
    node/port/public-port/`--local`/`--secure`), `c` close. Local tunnels keep serving over the
    dashboard's live connection, so opening one does not block the UI.
  - **Drive** (`omnyshell drive`): list mounts, `m` mount (dir or `--git`), `s` sync, `u`
    unmount, `R` remount, and `Enter` opens a mount detail view showing sync state and
    conflicts with `s` sync · `w` watch (live auto-sync until Ctrl-C) · `x` resolve · `D` diff
    (in a scrollable pager).
  - **AI** (`omnyshell ai`): view the resolved config, `e` edit it in a form (provider, models,
    key, mode, language, base URL, max-steps), and `t` validate the key and models live.
  All three go through the existing `DashboardBackend` port (extended with the tunnel/drive/AI
  operations and implemented over `ClientRuntime`, `DriveManager` and `AiConfigIo`), so the TUI
  stays `dart:io`-free and testable. A reusable modal-form and pager widget back the new input
  and diff/report views.

### Changed

- **The dashboard TUI now uses a blue-free, monochrome dark theme.** The cyan/steel-blue accents
  and dark-blue status/header bars were replaced with a grayscale palette (near-white accents on
  mid-gray bars), kept as three constants local to the dashboard so the shared `:ide` `Palette`
  is untouched. Semantic colours (online-green, success-green, error-red) are preserved.
  `InputDialog.render` gained optional style overrides (defaults unchanged) so the confirm dialog
  can drop its blue border.

### Fixed

- **Opening a node in the dashboard no longer briefly shows the previous node's sessions.** The
  session list is cleared before the newly opened node's sessions load, so the detail view starts
  empty (showing the loading state) instead of flashing stale rows.

## 1.48.0

### Changed

- **The interactive shell prompt now shrinks to fit narrow terminals.** When the full
  `user@node:cwd git(branch +S ~M ?U) $` prompt would leave fewer than 16 columns to type,
  it drops the least-important pieces one level at a time — first the git status counts, then
  `@node`, then it shortens `cwd` to `…/basename`, then it drops the whole git segment — picking
  the least-aggressive form that still fits. The `(⚠ privilege)` warning is always kept. The
  prompt re-evaluates live on terminal resize (`SIGWINCH`), and `width <= 0` (non-TTY or web
  clients) always renders the full form. Implemented in `formatShellPrompt`
  (`lib/src/application/client/shell_prompt.dart`) with the width sourced from
  `_terminalWidth()`.

## 1.47.0

### Added

- **`omnyshell dashboard` — a full-screen TUI over the CLI.** A single interactive entry point
  for the common operator loop: log in to a Hub (pick a saved session or fill the login form),
  browse the visible nodes, open a node to see its platform/labels/capabilities and its
  sessions, **start a new interactive shell**, and **resume / peek / detach / terminate** an
  existing session — without typing individual commands. It reuses the same immediate-mode TUI toolkit as `:ide` (`ScreenBuffer`, `Rect`,
  `Style`, `KeyDecoder`) and drives the existing `ClientRuntime` RPCs (`listNodes`,
  `listSessions`, `peekSession`, `resumeSession`, `detachActiveSession`, `killSession`) plus
  `CredentialStore` through a small, testable `DashboardBackend` port, so the UI itself is
  `dart:io`-free. Resuming or peeking hands the real terminal to the existing interactive-session
  runner (leave the alt-screen → run the live shell → re-enter and refresh on detach/exit); a
  single stdin broadcast is shared between the dashboard and the handoff so stdin is never
  re-listened. Keys: `↑↓` move · `Enter` select/open/resume · `n` new shell · `p` peek ·
  `d` detach · `k` terminate · `r` refresh · `L` logout · `Esc` back · `Ctrl-Q` quit.
  - `_runInteractiveSession` now accepts an optional `inputOverride` stream (defaults to `stdin`,
    so `connect`/`sessions resume` are unchanged) and auto-migrates command history when driven
    externally instead of prompting.
  - UX polish ported from the web client (`omnyshell_web`): a refresh failure **keeps the last
    node/session list** and shows a soft "refresh failed" warning instead of blanking it; sessions
    are **sorted** (last-interacted → running-a-program → detached-before-attached → newest) with a
    `▸` marker on and auto-selection of the last-interacted session; **status colours** on session
    rows (attached green, detached amber, running command green, expired lease red) and `expired`
    rendered for a past lease (previously `0s`); **friendly login errors with a recovery hint**
    (auth / TLS / timeout / unreachable) shown as an inline banner; the login **hub field accepts a
    bare `host:port`** (adds `wss://`) and auto-focuses the first empty field; a **dropped Hub
    connection returns to the login screen**; a live "refreshing…" indicator; and peek notes
    `(full-screen)` when the capture is an alternate-screen program.

## 1.46.0

### Fixed

- **The line editor no longer staircases a fresh prompt per keystroke on a narrow terminal.**
  `LineEditor` repainted the input line with a single-row `\r` + erase-line, which only works
  while the prompt+input fits on one row. Once a completed path or recalled command made the
  line wrap (common on a narrow phone terminal in the web client — reproducible on iOS Safari,
  not desktop Chrome), every subsequent keystroke redrew a new prompt line. The editor now
  takes the terminal `width` (and a `setWidth` for live resizes) and repaints across every
  wrapped row — clearing the old rows and repositioning the cursor with linenoise-style
  multi-line row math, including forcing a deterministic newline at the exact-width boundary to
  avoid terminal-dependent pending-wrap differences. When `width` is `0` (unknown) it falls
  back to the previous single-row behavior. The CLI connect loops pass and update the width from
  `SIGWINCH`; hosts on a width-reporting terminal should do the same.

## 1.45.0

### Added

- **Live terminal resize on the default `script` PTY backend — no FFI.** Until now
  `ScriptPtyShellSession.resize` was a no-op (`script(1)` from pipes leaves the node no pty
  fd), so resizing a shell — including resuming a session on a differently-sized device — had
  no effect on POSIX. The backend now has the wrapper record the child's controlling-tty path
  (`tty` → a per-session temp file) at spawn, and `resize` sets the window size directly on
  that PTS with `stty -F|-f <pts> rows R cols C`. That fires `TIOCSWINSZ`, so the kernel
  delivers `SIGWINCH` to the foreground program and a full-screen app (nano/vim/claude)
  reflows. (The FFI `portable_pty` backend is no longer required for resize.)

### Fixed

- **Resuming a session now applies the resuming device's geometry.** The node's resume handler
  reattached the existing PTY but ignored the resume request's `PtySpec`; it now calls
  `shell.resize(...)` with `open.pty`, so resuming on a different-sized device resizes the
  shell (and reflows a full-screen program). The CLI also emits one resize immediately after
  attaching (its `SIGWINCH` watcher only fires on *future* changes), so a resume lands at the
  current terminal size without a manual resize.

## 1.44.0

### Added

- **Shared, browser-safe client building blocks**, so a web client reuses the
  CLI's logic instead of re-implementing it (and the two can't drift apart):
  - `defaultModelFor(AiProviderKind)` (in `ai_config.dart`) — the single source
    of truth for the per-provider default model id. The native config loader now
    derives its base/executor default from it; the planner default stays
    CLI-only.
  - `formatShellPrompt(...)` (new `shell_prompt.dart`) — the `user@node:cwd
    (git) $` prompt formatter (ANSI or plain), extracted from the CLI's inline
    `_buildPrompt` and now shared.
  - `AnsiTerminalDriver` (new `ide/tui/ansi_terminal_driver.dart`) — the
    `TerminalDriver` base that turns `ScreenBuffer` frames into alt-screen / SGR
    / cursor ANSI; the native TTY `Terminal` now extends it, and a web app can
    too (supplying only the byte sink + size/input/resize).
  - `resolveRemoteIdeRoot` / `ideCommandSyntaxFor` (new
    `ide/ide_command_support.dart`) — the `:ide` remote-root resolution and
    shell-family → `CommandSyntax` mapping, shared by the native `:ide` command
    and a web one.
  - `CommandHistoryStore` (in `command_history.dart`) — the editor↔history seam.
  - `LineEditor` is now exported from the browser barrel
    (`omnyshell_client_web.dart`): its editing core was already `dart:io`-free,
    so the file-backed `CommandHistory` moved to `command_history_file.dart` and
    `LineEditor` now depends on the `CommandHistoryStore` interface rather than
    the concrete file-backed history.

  No behaviour change for the CLI — these are refactors that expose existing
  logic for reuse.

## 1.43.1

### Fixed

- **The web client barrel (`omnyshell_client_web.dart`) was not actually
  `dart:io`-free**, so a web app importing it failed to compile with dart2js
  (`Skipping compiling … because some of its transitive libraries have sdk
  dependencies that are not supported on this platform … local_workspace.dart
  (which imports dart:io)`). The barrel exports `RemoteWorkspace`, whose library
  imported `local_workspace.dart` (a `dart:io` library) solely to reach
  `WorkspaceException`. `WorkspaceException` now lives in the `dart:io`-free
  `workspace.dart` port alongside `Workspace`; `RemoteWorkspace` no longer
  imports `local_workspace.dart`, restoring a genuinely browser-compilable
  barrel. No API change — `WorkspaceException` is still exported from the barrel.

## 1.43.0

### Changed

- **`:ide` now edits the connected node's filesystem.** When launched from
  `omnyshell connect`, the IDE operates on the **remote node** at the remote
  working directory — file tree, open/save, git gutter, the integrated terminal
  and the AI agent's tools all run on the node (file bytes and listing/git/
  commands over the connected client's remote exec). From `omnyshell local` it
  still operates on this machine. The IDE engine was refactored behind an async,
  `dart:io`-free `Workspace` port (`LocalWorkspace` / `RemoteWorkspace`), so the
  same engine now also **compiles to JavaScript for embedding in a web app**:
  the web client barrel exports `IdeApp`, `Workspace`, `RemoteWorkspace`,
  `TerminalDriver`, `ScreenBuffer` and the key decoder — a web app supplies a
  `TerminalDriver` (rendering `ScreenBuffer` frames into a browser terminal) and
  a `RemoteWorkspace` over the connected client.

## 1.42.0

### Added

- **`:ide` — a full-screen TUI IDE inside the session.** A new local command
  opens an IntelliJ/VS Code-style terminal IDE on the **local** filesystem (the
  synced OmnyDrive workspace or this machine's project), so navigation and
  editing are instant with no per-keystroke round-trips. It features:
  - a **file-tree sidebar** (lazy, directory-first, `.git`/dot-files hidden by
    default — toggle with `.`) with per-file git status colouring (M/A/?/D);
  - **tabs** of open files with a modified-dot indicator;
  - **syntax highlighting** chosen per file extension — Dart, YAML, JSON and
    Markdown highlighters (with multi-line block comments, triple-quoted strings
    and fenced code blocks) plus a plain-text fallback;
  - a **git-change gutter** marking added/modified lines and deletions, parsed
    from `git diff`, alongside line numbers and a current-line highlight;
  - a real **text editor** — insert/delete/newline, arrows/Home/End/PageUp/Down,
    `Ctrl-S` to save (with a dirty indicator and an unsaved-changes quit guard).
  Enter it with `:ide [path]` (alias `:edit`; default: the current directory)
  from either `omnyshell connect` or `omnyshell local`; `Ctrl-Q` returns to the
  shell. Key bindings: `Ctrl-B` focus tree/editor, `Ctrl-N`/`Ctrl-P` switch
  tabs, `Ctrl-W` close tab, `Tab`/`Esc` move between panes. The IDE is built on a
  new self-contained, dependency-free TUI engine (alternate-screen + raw-mode
  terminal driver, a double-buffered diff renderer, and a streaming key
  decoder), and the host exposes a `LocalCommandContext.runFullScreen` seam
  (backed by `LineEditor.suspendInput`) so a command can take over the terminal
  and cleanly hand it back. Browser-excluded (needs `dart:io`); native embedders
  opt in with `LocalCommandRegistry.withDefaults()..addIdeCommand()`.

### Added

- **`:ide` create files/folders from the tree** — press `n` for a new file or
  `N` for a new folder in the file-tree panel. A prompt asks for the name
  (nested paths are created as needed); the entry is created inside the selected
  directory (or the selected file's parent), revealed and selected in the tree,
  and a new file is opened in the editor.
- **`omnyshell local [directory]`** — the local shell now accepts an optional
  starting working directory (`.` for the current directory, `~` expanded,
  relative paths resolved against the current directory). Defaults to the home
  directory, as before.
- **`:ide` AI agent panel (`Ctrl-A`)** — a toggleable bottom panel for an AI
  code assistant that operates with the **open file** or the **selected tree
  directory** as context. It is a tool-using agent: it can read, write and edit
  (replace part of) files, list directories, search the workspace, and run
  commands. File edits flow back into open editor tabs; the `run_command` tool is
  gated by `command_shield` (the same risk classifier `:ai` uses) — deny/critical
  commands are blocked and anything not provably safe prompts a confirmation
  dialog. Shares the bottom dock with the terminal (`Ctrl-T`); `Esc` returns
  focus to the editor. Requires an AI provider (`ANTHROPIC_API_KEY` etc. or
  `~/.omnyshell/ai.yaml`); without one the panel shows setup help.
- **`:ide` integrated terminal panel (`Ctrl-T`)** — a toggleable IntelliJ-style
  shell panel across the bottom of the IDE. Type a command and Enter to run it
  in the local shell; stdout/stderr stream into a scrollable output area
  (PageUp/PageDown to scroll, Up/Down for command history). The working
  directory persists across commands via `cd`. `Ctrl-T` opens/focuses/hides it;
  `Esc` returns focus to the editor. (Each command runs in a fresh shell, so
  exported variables and shell functions do not persist between commands, and
  full-screen interactive programs like `vim`/`top` are not supported — the
  panel has no terminal emulator.)
- **`:ide` `Ctrl-F` find** — opens a modal dialog to search the active file.
  The match is found forward from the caret (case-insensitive, wrapping once)
  and the caret jumps to it; the dialog pre-fills the last query so Enter
  repeats the previous search.
- **`:ide` `Ctrl-L` go to line** — opens a modal dialog asking for a line
  number (digits only) and jumps the caret there, clamped to the file's range.

### Fixed

- **`:ide` `Ctrl-Q` (quit) and `Ctrl-S` (save) had no effect on POSIX
  terminals** (e.g. macOS Terminal). Dart's raw mode clears `ICANON` but leaves
  software flow control (`IXON`) on, so the tty driver swallowed `Ctrl-Q` (XON)
  and `Ctrl-S` (XOFF) before they reached the IDE. The terminal driver now
  disables `IXON`/`IXOFF` on entry (via `stty` on the controlling terminal) and
  restores the saved settings on exit.

### Changed

- **`:ide` welcome screen redesigned** — an accent title with the OmnyShell
  version and the shortcuts grouped into File tree / Editor / Panels sections
  with aligned, highlighted keys.
- **`:ide` hint bar is now context-aware** — when the file tree is focused it
  leads with the tree-only keys (`n` new file, `N` new folder, `.` hidden),
  which have no `Ctrl-` form and were otherwise undiscoverable once a file was
  open.
- **`:ide` `Ctrl-W` (close tab) on a file with unsaved changes** now offers a
  confirm-again prompt (`Ctrl-S` to save, or `Ctrl-W` again to discard and
  close), matching the `Ctrl-Q` quit guard — previously it just refused to
  close.
- **`:ide` now shows a persistent key-hint bar** above the status line
  (`^Q quit`, `^S save`, `^F find`, `^L line`, `^W close`, `^B/Tab focus`,
  `^N/^P tabs`, `Enter open`), so the shortcuts are discoverable while editing,
  not just on the welcome screen. It is hidden on very short terminals.

## 1.41.1

### Documentation

- README: added a **Web client (PWA)** section linking the
  [omnyshell_web](https://github.com/OmnyGrid/omnyshell_web) browser client and
  its live PWA (<https://omnygrid.github.io/omnyshell_web/>), with mentions in
  the intro and feature list.
- README: documented `omnyshell local` in the intro and feature list, added the
  `:clear` command to the local-command reference, and noted which Hub-only
  `:commands` are hidden in local mode.

## 1.41.0

### Added

- `omnyshell local` — open the full interactive omnyShell terminal on *this*
  machine, with no Hub, Node, or network. It runs the shell directly through the
  same `ShellBackend` executors a node uses (script(1)/winpty PTY, or a pipe with
  `--pty-backend none`) and drives it with the same terminal UI as `connect` (the
  managed line editor, history under `~/.omnyshell/history/` keyed `local@<host>`,
  TAB completion, and the cwd/git/privilege prompt). A new `LocalShellSession`
  adapts a local shell to the transport-free `ShellSessionPort` seam, so no
  client, protocol or TLS is involved. The AI agent (`:ai`) works locally with
  just an API key (`ANTHROPIC_API_KEY`/`OPENAI_API_KEY`/`GEMINI_API_KEY` or
  `~/.omnyshell/ai.yaml`), running its commands in the live local shell. Hub-only
  local commands (`:ping`, `:latency`, `:tunnel`, `:detach`, `:tree`) are hidden
  in this mode; a new `:clear` clears the screen and scrollback. Options:
  `--shell`, `--pty-backend`, `--profile`, `--profile-sync`.

## 1.40.0

### Changed

- Requires `command_shield` `^1.4.0`. Its bash/POSIX tokenizer now parses
  file-descriptor redirections correctly, so the discard idioms the model
  routinely emits — `cmd 2>&1`, `cmd >/dev/null 2>&1`, `&>/dev/null` — are read
  as a single clean command with the right redirections instead of producing a
  spurious "Redirection without a target" diagnostic and a phantom invocation
  with executable `1`. Stream merges (`2>&1`) and null-sink discards no longer
  over-report a filesystem write, and the new `BenignRedirectionDetector` (part
  of the default suite the `:ai` shield uses) records those merges/discards as
  explicit `safe` findings for audit visibility without ever changing a verdict.

## 1.39.0

### Added

- `:ai` agent: a token-usage statistics line is now shown after every answer —
  right before the "chat to continue / Enter to end" prompt, so the running
  totals are visible before the interaction fully ends — and again on abort or a
  provider error. Example:
  `ai: 12,840 tokens (in 10,210 · out 2,630 · cached 1,024) · 78 tok/s · 4 requests · 14.6s`.
  It reports total tokens (input/output, plus prompt-cache hits when the provider
  reports them), the output-token generation speed (tok/s), the number of model
  requests, and the wall-clock duration. The counts accumulate across a whole
  multi-turn session. Rendered muted (gray) via a new `AgentStyle.stats` category,
  so hosts that supply an `AnsiAgentStyle` (CLI and web) get it colored for free.
- All three providers (Anthropic, OpenAI, Gemini) now parse the `usage` /
  `usageMetadata` object from provider responses into a new `AiUsage` carried on
  `AiResult`; previously this data was discarded.
- Hub HTTP proxy: a successful proxied request now returns an
  `x-omnyshell-proxy-elapsed-ms` header reporting the real upstream provider
  request duration, so a browser client measures generation speed from the Hub's
  timing rather than the browser↔Hub round-trip.

## 1.38.0

### Added

- `:ai` agent: a divider is now drawn just before a presented plan, separating
  it from the preceding investigation output. It uses a distinct char (`╌`) and
  color (magenta) from the cyan `─` rule that frames the interaction, so the
  transition from "investigating" to "here is the plan" reads at a glance. The
  divider is sized to the terminal width and omitted on hosts without framing.
- `:ai` agent: after the final answer the agent now asks whether to keep
  chatting or end. Typing a message continues the conversation in the **same
  context** (the follow-up is appended as a new turn, the in-flight plan state
  resets, and a fresh step budget is granted); pressing Enter ends the agent.
  This streamlines the common case of a follow-up request building on the work
  just done. The cyan frame wraps the whole multi-turn session.

## 1.37.0

### Changed

- `:ai` plan mode: a re-presented plan after a failed step now **continues from
  the point of failure**. The system prompt and the failure feedback fed back to
  the model state that the already-executed commands (and their results) are the
  starting state, so the adjusted plan includes only the fix plus the remaining
  steps and does not re-run steps that already succeeded (which may not be
  idempotent).
- Requires `command_shield` `^1.3.0`, whose informational-form safety gate makes
  version/help probes (`node --version`, `dart --version`, `go version`,
  `java -version`, …) classify read-only/safe instead of `executePrograms`, so
  the agent treats them as harmless investigation rather than mutating commands.

## 1.36.0

### Added

- `omnyshell hub start --ai-config <path>` sets the AI provider config the Hub
  uses to proxy AI requests for web clients. When omitted it loads the same file
  written by `omnyshell ai config` (`~/.omnyshell/ai.yaml`), and provider keys
  may come from the environment (`ANTHROPIC_API_KEY` / `OPENAI_API_KEY` /
  `GEMINI_API_KEY`). When no provider/key resolves, the Hub proxies only with
  client-supplied keys. The startup banner reports the resolved default
  provider, and `service install hub` captures and absolutizes the flag. This
  closes the gap where a CLI-launched Hub had no way to carry default AI
  credentials (previously only embedders could set `HubConfig.aiConfig`).

## 1.35.0

### Added

- AI for the web client: the Hub can now proxy AI provider HTTPS requests on
  behalf of authenticated clients, so a browser (which cannot call provider APIs
  directly because of CORS, and should not hold keys) can drive the `:ai` agent.
  New control messages `http.proxy.request`/`response` and
  `ai.config.request`/`response`, a Hub-side `HttpProxyService` (https + host
  allowlist; optional Hub-side credential injection per provider), and
  `ClientRuntime.proxyHttp` / `fetchHubAiConfig`. A new browser-safe
  `HubHttpClient` (an `http.Client`) routes the existing Anthropic/OpenAI/Gemini
  providers through the Hub unchanged via `providerFor(config, HubHttpClient(...))`.
- `HubConfig.aiConfig` (e.g. `AiConfigIo.load()`) lets operators give the Hub a
  default provider/model/key; clients may instead supply their own key, which the
  Hub forwards verbatim. The key is never sent to the client.

### Changed

- The native `:ai` CLI now builds its `command_shield` with the knowledge-base
  risk detector enabled (on top of the structural detectors), so a command whose
  knowledge-base risk is `critical` — e.g. `mkfs`, `dd of=/dev/...` — is
  hard-blocked in **every** mode, while `highRisk`/`mediumRisk` commands carry an
  accurate risk tag without stalling routine work. Requires `command_shield`
  `^1.2.0`, which greatly widens command coverage (so fewer commands are unknown)
  and refines per-subcommand/argument risk.

## 1.34.0

### Added

- AI agent: a new local `:ai <prompt>` command that investigates the connected
  node, plans, and executes commands to accomplish a natural-language goal.
  Provider-agnostic (Anthropic, OpenAI, Gemini) with the user's own API key, and
  three modes — `standard` (confirm each command), `plan` (investigate, present a
  plan, approve all/step-by-step), and `auto` (autonomous). Every command is first
  scored by the `command_shield` package; DENY/critical commands are auto-blocked
  in all modes. The agent core (`AgentService`, providers, `AiConfig`, `AgentAbort`,
  `AgentStyle`, `AiCommand`) is pure Dart and exported from
  `omnyshell_client_web.dart`, so a browser client can drive it too.
- Commands run in the **current interactive shell session** (with its PTY, shared
  cwd/env and cached sudo credentials) on interactive POSIX sessions, streaming
  live and letting the user answer prompts such as a sudo password; other cases
  fall back to a one-off exec. Adds `InteractiveShellController.runAgentCommand`
  and an exit-code-carrying shell-integration marker.
- Per-phase models: an optional stronger `plannerModel` for investigation/planning
  and a cheaper `executorModel` for running commands, selected per turn (falls back
  to a single `model`); plus an `explainerModel` for the on-demand command
  explanation (falls back to `model`). Each provider ships sensible defaults — a
  cheaper `model` (also the executor/explainer default) and a stronger `plannerModel`.
  `omnyshell ai config` accepts `default` (or `off`/`none`) for any model option (and
  `--base-url`) to clear the override back to the default, and `omnyshell ai show`
  marks `model`/`planner` with `[default]` when they come from the built-in default.
- Abort an in-progress run with Ctrl-C (confirmed) or an `abort`/`q` answer at a
  prompt; replan-and-re-confirm after a failed command; a `talk` option at plan
  approval to send the agent notes; and a `?` option at a command confirmation that
  has the agent explain the command (generated on demand).
- Reply-language selection (free-form, e.g. `portuguese`): `ai.yaml` default,
  `:ai lang <x>` (session) and `:ai --lang <x> <prompt>` (one-shot). Affects the
  agent's prose/plans/explanations/summaries; shell commands and output are
  unchanged.
- `omnyshell ai` CLI: `config` (provider, model, planner/executor models, key,
  mode, language, base URL, max-steps — stored in `~/.omnyshell/ai.yaml`, mode 600),
  `show` (resolved configuration, key masked), and `test` (validate the key and
  models with a live request).
- The agent output is color-coded (planning, executing, proposed vs executing
  command, prompts, blocked) and the interaction is framed with a cyan rule; the
  idle shell prompt is hidden while the agent owns the screen.

### Changed

- `LocalCommandContext` gains `runInSession`, `onInterruptRequest` and
  `horizontalRule` hooks; `LocalCommand`/`LocalCommandRegistry` gain `dispose()`,
  and the CLI disposes registered commands on exit/detach so the AI agent's HTTP
  client cannot keep the process alive.
- `LineEditor` clears the current line when entering passthrough and can hide the
  idle prompt, so AI-agent output renders cleanly.

## 1.33.0

### Added

- Storage-agnostic command-history primitives, now shared by every client:
  `CommandHistoryBuffer` (the entry rules — newest-last, capped, skip blanks and
  consecutive duplicates, plus migration splice) and `HistoryCursor` (Up/Down
  prefix navigation). Both are pure Dart and exported from
  `omnyshell_client_web.dart`, so a browser client persists the buffer to its own
  storage (e.g. `localStorage`) and drives the cursor from its shell host while
  matching the CLI's history behaviour exactly.

### Changed

- The CLI's file-backed `CommandHistory` and `LineEditor` history navigation now
  delegate to the shared `CommandHistoryBuffer`/`HistoryCursor` instead of
  re-implementing the entry rules and cursor state. No behavioural change.

## 1.32.0

### Added

- `omnyshell_client_web.dart` now exports `omnyShellVersion`, so browser
  embedders can display the OmnyShell version they are built against (it was
  already exported from the full `omnyshell.dart` barrel).

## 1.31.0

### Added

- Browser-safe local `:` commands. The local-command layer
  (`LocalCommand`, `LocalCommandContext`, `LocalCommandRegistry` and the
  built-ins `:help`, `:info`, `:whoami`, `:os`, `:arch`, `:host`, `:node`,
  `:capabilities`, `:session`, `:latency`, `:ping`, `:tunnel`, `:tree`,
  `:detach`, `:exit`) is now pure Dart and exported from
  `omnyshell_client_web.dart`, so a browser client can intercept and run `:`
  commands exactly as the CLI does — without pulling `dart:io`.
- `FileTransferCommands` extension (`addFileTransferCommands()`) installs the
  filesystem/OmnyDrive commands (`:download`, `:upload`, `:drive`) that need
  `dart:io`. The CLI opts in with
  `LocalCommandRegistry.withDefaults()..addFileTransferCommands()`; the
  browser-safe defaults omit them.
- `LocalCommandContext.registry` so `:help` lists the exact command set the
  embedder installed (e.g. the CLI's file-transfer commands) rather than a fixed
  default set.

### Changed

- `LocalCommandRegistry.withDefaults()` now returns only the browser-safe
  commands. Native embedders that need `:download`/`:upload`/`:drive` must add
  them via `addFileTransferCommands()` (the CLI already does). The filesystem
  commands moved from `local_command.dart` to `file_transfer_commands.dart`, and
  shared remote-path helpers to `remote_path.dart`.

## 1.30.0

### Added

- `InteractiveShellController` — an embeddable, terminal-agnostic controller that
  drives a session as an interactive shell (the pipe-mode prompt/echo/completion
  loop the CLI implements). It primes the prompt, wraps each command with a
  `CwdMarker` tail via the `ShellDialect`, strips marker lines from output,
  tracks cwd/git state, and toggles raw passthrough — calling back to the host
  for line editing and prompt rendering (`onOutput`/`onStderr`/`onPrompt`/
  `onPassthrough`). Runs over a narrow `ShellSessionPort` that `RemoteSession`
  implements directly. Pure Dart (browser-safe); exported from both
  `omnyshell_client.dart` and `omnyshell_client_web.dart`. SDK embedders no
  longer need to hand-wire the marker/dialect/passthrough state machine.
- `omnyshell_client_web.dart` now also exports the interactive shell-integration
  primitives the controller builds on — `CwdMarker`, `ShellDialect`, and the
  command classifiers (`mayChangeCwdOrGit`, `launchesForegroundProgram`). These
  are pure Dart, so a browser client can reuse the exact logic the CLI uses
  without importing from `src/` (which would force the dev compiler, DDC, to
  pull the package's `dart:io` modules and break the browser build).

### Changed

- The CLI's interactive `connect`/`resume` loop now delegates its protocol core
  to `InteractiveShellController`, keeping only terminal/`dart:io` concerns
  (line editor, history, tab-completion, local `:` commands, raw-mode,
  SIGWINCH/SIGINT, welcome/closure). Behaviour is unchanged; this removes the
  duplicated orchestration so the CLI and embedders share one implementation.

## 1.29.0

### Added

- Browser support for the OmnyShell **client**. `ClientRuntime` (and everything
  it imports) now compiles to JavaScript and runs in a browser over the platform
  WebSocket — enabling a pure web client with no `dart:io`. Introduced a
  transport seam: `ClientConfig.connectionFactory` (a `ConnectionFactory`), with
  a conditional import that selects a `dart:io` `wss://` socket on the VM and the
  browser WebSocket under dart2js. A browser-safe barrel,
  `package:omnyshell/omnyshell_client_web.dart`, exports only the
  JS-compatible subset (import it from web code instead of `omnyshell_client.dart`).
- `ClientConfig.onDisconnected` — a callback invoked when the Hub connection
  drops, so embedders (e.g. a web UI) can react to lost links.
- `ioConnectionFactory({securityContext, onBadCertificate, pingInterval})` —
  exported from `omnyshell_client.dart` — builds a `dart:io` connection factory
  with TLS trust overrides for native embedders.

### Changed

- **Breaking (client API):** `ClientConfig` no longer accepts `securityContext`
  or `onBadCertificate` directly (those `dart:io` types would prevent browser
  compilation). Native callers that need TLS trust overrides pass
  `connectionFactory: ioConnectionFactory(securityContext: ..., onBadCertificate:
  ...)` instead. The CLI's `--ca` / `--insecure-skip-verify` behaviour is
  unchanged. `HubConfig` and `NodeConfig` are unaffected.
- `PlatformInfo.local()` moved to a `dart:io`-only extension
  (`PlatformInfoLocal.local(...)` in `platform_info_io.dart`); the `PlatformInfo`
  entity itself is now `dart:io`-free. Hub/Node internals updated accordingly.

## 1.28.0

### Added

- TLS (HTTPS) support for tunnel public ports. Open a tunnel with `--secure`
  (`omnyshell tunnel open <node> <port> --secure`, the interactive `:tunnel
  --secure`, or `ClientRuntime.openTunnel(secure: true)`) to have the Hub
  terminate TLS on the public port; the Hub→exposer→target hops stay plaintext.
  Configure the Hub's certificate with `omnyshell hub start --tunnel-tls-dir
  <dir>`, a directory holding `fullchain.pem` + `privkey.pem` (LetsEncrypt
  layout) that should match `--tunnel-public-host`. The Hub re-checks the
  certificate files periodically (every 12h) and reloads the TLS context
  automatically when they change, so renewals are picked up without a restart;
  a renewal caught mid-write is skipped, keeping the previous certificate in
  service. Requesting `--secure` against a Hub with no certificate configured
  fails with `secure_unavailable`. Tunnels remain plain TCP by default; the
  `--tunnel-tls-dir` flag is also carried through `service
  install`/`reconfigure`.

## 1.27.4

### Fixed

- Fixed a `LateInitializationError` ("Field '_root' has already been
  initialized") that crashed `NodeDriveService` when a Windows node opened a
  drive session with an MSYS/Git-Bash mount root. The 1.27.3 MSYS translation
  assigned the `late final _root` field twice on Windows (once on resolve, again
  on translation), taking the node down right after it began serving. Root
  resolution now computes a single value (`NodeDriveService.resolveRoot`)
  assigned to `_root` exactly once. POSIX nodes were unaffected.

## 1.27.3

### Fixed

- Fixed `drive mount` onto a Windows node mangling an MSYS/Git-Bash style remote
  root. A path like `windows-2gpu:/c/Users/foo/dir-x` was passed to the node
  verbatim, and `dart:io` on Windows treats `/c/...` as relative to the current
  drive — creating `C:\c\Users\foo\dir-x` (surfacing as `/c/c/Users/foo/dir-x`).
  `NodeDriveService` now translates the mount root via `windowsPathFromMsys`
  (guarded by `Platform.isWindows`), mirroring the shell-exec backends, so the
  mirror lands at the intended `C:\Users\foo\dir-x`. POSIX nodes are unaffected.

## 1.27.2

### Fixed

- Synced `lib/src/version.dart` (`omnyShellVersion`) to the published package
  version. It was left at `1.27.0` when `1.27.1` shipped, so the CLI banner and
  the version a node reported as its `agentVersion` were stale.

## 1.27.1

### Changed

- Bumped `pointycastle` to `^4.0.0`. The CA-pinning TLS verification path
  (`lib/src/infrastructure/tls/ca_pinning.dart`) is the only consumer and its
  APIs are unchanged; analyzer and CA-pinning integration tests pass.

## 1.27.0

### Changed

- **`--ca` now verifies self-signed/dev hubs reached by IP or an alias, so
  `--insecure-skip-verify` is rarely needed.** Passing `--ca` already trusted the
  Hub certificate chain, but Dart additionally enforces a hostname/SAN match,
  which fails (`CERTIFICATE_VERIFY_FAILED`) when connecting to a hub whose
  certificate only lists `localhost`/`127.0.0.1`. The `--ca` path now performs
  "verify-ca": the presented certificate is cryptographically checked to be
  issued by the pinned CA (or to be the pinned certificate itself), and only the
  hostname check is relaxed. Certificates not issued by the CA are still
  rejected, so this is not a downgrade to `--insecure-skip-verify` (which
  disables *all* verification and remains available as a last resort). Applies to
  `login`, `connect`, `exec`, `node start` and other client commands, and the
  setting is carried on the saved session.

## 1.26.0

### Changed

- **Reusing a mount now makes the node mirror the local copy, never touching the
  local directory.** When `run` / `exec --mount` reuse a matching mount, the
  first sync previously ran the two-way auto-merge, which could pull remote
  changes down into the local directory, delete local files, or surface a
  conflict if the node had moved since the last session. It is now an
  authoritative local→remote mirror: the node is made to match the local tree
  exactly (local-only files added, remote-only files removed, local edits win),
  reusing content already present on the node, while the local directory is never
  read-back, modified, or deleted — and no conflict is raised. The periodic
  sync-back during the command and the final sync-back after it remain two-way,
  so the node's output still pulls down. `--fresh` still creates a brand-new
  mount. Internally this shares the `resolve --accept-local` push path
  (`DriveManager.pushLocalMirror`).

## 1.25.0

### Added

- **Real PTY for interactive sessions on Windows nodes (`WinptyShellBackend`).**
  Windows had no pseudo-terminal — `ScriptPtyShellBackend` is POSIX-only, so
  sessions fell back to pipes, where cooked-mode readers (`read`, `npm init`,
  confirmation prompts, password fields) received no terminal driver and **typed
  input was never echoed**. The node now allocates a real Windows pseudo-console
  through Git for Windows' bundled `libwinpty` (`winpty.dll`) via `dart:ffi`,
  mirroring the `script(1)` approach on POSIX: it decorates the pipe fallback and
  is used only on Windows when a `PtySpec` and a usable Git bash + `winpty.dll`
  are present, degrading cleanly to pipes otherwise. Input now echoes correctly,
  full-screen apps render, and `resize` propagates via `winpty_set_size`. (The
  `winpty.exe` CLI is intentionally not used — driven from pipe stdio it derives
  geometry from `ioctl(STDIN, TIOCGWINSZ)`, gets 0×0 and asserts before the child
  starts; calling the library with an explicit size avoids that.)

- **Two-way auto-merge for read-write directory mounts.** When both the local
  copy and the node moved off the baseline, `drive sync` previously refused
  outright (`both local and remote changed`). It now does a per-path 3-way merge
  against a persisted baseline manifest: non-overlapping edits are applied
  automatically (local-only changes pushed, remote-only changes pulled) and only
  a path edited on *both* sides surfaces a conflict — whose message now lists the
  diverging paths. The baseline manifest is stored on the mount record
  (`baselineManifest`); legacy mounts without one degrade safely to the old
  flag-everything behavior and gain a snapshot on the next clean sync.

- **`drive diff <mount-id> <file-path>`** shows how one file differs between the
  local copy and the node — a size/hash header per side plus a unified line diff
  for small text files, falling back to the header alone for binary or oversized
  files. It also classifies the change (local-only / remote-only / both-sided) so
  you can see how a sync would reconcile it.

- **`drive conflicts <mount-id> [--diff]`** lists every diverging path grouped by
  which side changed (true conflicts, local-only, remote-only) without performing
  any sync, exiting non-zero when real conflicts exist so scripts can gate on it.
  `--diff` embeds each conflicting file's diff under the summary.

- **Per-file resolve: `drive resolve <mount-id> <file-path> [--accept-*]`.**
  Resolve a single path one way (`--accept-local` overwrites the node,
  `--accept-origin` overwrites the local copy) instead of the whole mount; the
  mount re-anchors clean once its last divergence is resolved.

### Fixed

- **winpty VT escapes leaked into the parsed cwd, breaking Windows TAB
  completion.** A real Windows PTY renders the cwd marker line through a console
  scraper that injects erase-line and cursor show/hide escapes (`\x1b[K`,
  `\x1b[?25h/l`) around the fields and can split the marker from its trailing
  newline across reads. `CwdMarker` now strips ANSI/VT escapes from the marker
  fields and retains a complete-but-unterminated token until its newline arrives,
  so the cached cwd stays clean (a polluted cwd later fails completion's `chdir`)
  and the completion signal is never lost or leaked.

- **TAB completion on Windows bash nodes did nothing.** Completion runs as a
  fresh `exec` reusing the session's cached cwd, which Git Bash reports in MSYS
  form (`/c/Users/...`); the node handed that verbatim to
  `Process.start(workingDirectory:)`, which Windows cannot `chdir` into, so the
  completion process failed to spawn and returned no candidates. The node now
  translates an MSYS cwd to a Windows path (`windowsPathFromMsys`) before
  spawning, fixing path and command completion. Normal commands were unaffected
  (they run inside the long-lived shell, which tracks its own cwd).

## 1.24.1

### Fixed

- **`service reinstall` crash-loop on the Dart VM** via `dart_service_manager`
  1.3.1. `resolveSelfExecutable` unconditionally prepended `Platform.script` to
  the arguments, so re-deriving a descriptor from already-resolved arguments —
  exactly what `reinstall` does when it replays the registry's stored arguments
  — doubled the snapshot path (`dart <snapshot> <snapshot> <command> …`). The
  service then treated the extra snapshot as an argument before its command and
  exited, triggering an endless `Restart=always` loop. The prepend is now
  idempotent. Affects every backend (systemd, launchd, Windows SCM and Task
  Scheduler).

## 1.24.0

### Added

- **`service info <hub|node>` and `service reinstall <hub|node>`.** `info` shows
  an installed service's parameters (status, scope, install time, restart
  policy, environment) and the **actual command the OS runs it with** (the real
  executable path + arguments, plus the native unit/plist/Task-Scheduler
  definition). `reinstall` rebuilds the service for the *current* executable —
  refreshing the binary while reusing the stored config — or, when install flags
  are passed, reinstalls with a fresh config.

### Changed

- **Service management now goes through `dart_service_manager` 1.3.0 uniformly
  on every OS, including Windows (Task Scheduler).** The bespoke
  `WindowsTaskService` backend moved into the package as a first-class
  `WindowsTaskSchedulerDriver`, so the registry is the single source of truth and
  `info`/`reinstall` work everywhere. Windows services installed by an older
  build are not recorded in the registry; reinstall once (with flags) to adopt
  them.

### Fixed

- **TAB path/command completion on Windows nodes (bash, PowerShell, cmd).**
  Completion previously emitted a POSIX `sh`-only snippet and ran it through the
  node's default exec shell (always `cmd.exe` on Windows), so nothing completed.
  The snippet is now shell-family aware (`ShellDialect.completionCommand`) and the
  one-off exec is routed to the interactive session's shell family via a new
  `shellFamily` hint on the exec request. Command-position TAB now also completes
  executables on `$PATH` on every OS.

## 1.23.0

### Added

- **Drive sync preserves the executable (`+x`) bit (omnydrive 1.8.0).** When
  `:drive sync` pushes or pulls a file that carries a POSIX execute bit, the
  destination now marks it executable too. The flag rides the drive RPC `write`
  and `copy` operations, so the node applies `chmod +x` after a remote write. A
  chmod-only change (identical content) is detected and synced. No-op on
  Windows.

## 1.22.0

### Fixed

- **`.omnyignore` now excludes nested files (omnydrive 1.7.0).** A slash-less
  pattern such as `*.dill` previously matched only files at the mount root, so
  nested artifacts like `bin/backend_server.dill` were still uploaded. Patterns
  without a `/` now match at any depth, matching gitignore semantics; patterns
  with a leading or internal `/` (e.g. `/build`, `a/b`) stay anchored to the root.
- **`run --with` now honors `.omnyignore`.** When co-mounting dependencies via
  `--with`, each member directory's own `.omnyignore` (or `--ignore-file`) is now
  applied, scoped to that member's subtree under the mounted wrapper. Previously
  the derived include whitelist suppressed the ignore file entirely, so e.g.
  `omnyshell run <node> "dart analyze ." --with ../dep` uploaded `dep`'s ignored
  build output. The member whitelist is now anchored to the wrapper root so the
  gitignore depth change does not widen it.

## 1.21.0

### Added

- **`.omnyignore` default-ignore file (omnydrive 1.6.0).** A directory mounted
  with neither `--include` nor `--exclude` now consults a gitignore-style
  `.omnyignore` at its root and turns those patterns into the drive's default
  **exclude** set, baked into the mount so every subsequent sync skips the ignored
  sub-paths. Lines are trimmed; blank lines and `#` comments are skipped;
  `!`-negation is unsupported (ignored). `--ignore-file <name>` selects a different
  file name (defaults to `.omnyignore`); explicit `--include`/`--exclude` override
  the file entirely. Honored across every directory-mount entry point — `omnyshell
  drive mount`, the in-session `:drive mount`, and the ephemeral mounts of
  `omnyshell run` / `exec --mount` (the resolved filter is computed before the
  mount-reuse lookup, so reuse still matches). Git mounts reject `--ignore-file`,
  as they already do for `--include`/`--exclude`.

## 1.20.0

### Added

- **Live per-file sync progress (omnydrive 1.5.0).** Directory-drive sync now
  reports each concurrent upload as its bytes stream, so the CLI draws a live
  multi-bar transfer view — one bar per in-flight file, tagged transferred (`↑`)
  vs deduplicated/copied (`≡`) — over an overall `N/M files` line, and prints a
  final report of file counts and raw vs on-wire (compressed) bytes. Pass
  `-v`/`--verbose` to `omnyshell drive sync` to list every transferred / copied /
  removed path. The in-session `:drive sync` command prints a per-path line as
  each file settles, plus the same summary.
- True socket-paced upload progress over the drive channel: `Channel.sendStdin`
  gained an optional `onFlushed` callback that reports cumulative bytes as the
  credit window lets each chunk onto the wire; `DriveRpcClient.write` /
  `ChannelContentSource.writeBytes` thread it into omnydrive's new
  `ContentSource.writeBytes(onProgress:)`, so the bars fill at the real transfer
  pace rather than jumping on completion.
- `SyncOutcome` now surfaces the run's `transferredPaths`, `copiedPaths`,
  `removedPaths`, `bytesTransferred` and `bytesOnWire` from omnydrive's enriched
  `SyncMetrics`.

### Changed

- Bumped the `omnydrive` dependency to `^1.5.0`.

## 1.19.0

### Added

- **Directory-drive sync deduplicates identical content (omnydrive 1.4.0).** When a
  pushed file's content already exists on the node — in an existing file or in
  another file sent the same run — the bytes now cross the wire once and the node
  copies them into place rather than receiving the payload again. Duplicate build
  artifacts, vendored files and the like sync for the cost of a single transfer.
  omnyshell tunnels omnydrive's new `ContentSource.copy`/`supportsCopy` over the
  drive channel via a new `copy` op: `ChannelContentSource` issues it and
  `NodeDriveService` executes the verified in-place copy against its
  `LocalContentSource`, falling back to a byte transfer if the source drifted.

### Changed

- Bumped the `omnydrive` dependency to `^1.4.0`.

## 1.18.1

### Fixed

- **`exec`/`run` no longer stall or truncate on long output.** A command that
  produced more than the channel's 256 KiB send window would stop streaming
  partway through. Two causes: the client never replenished the node's send
  window as it consumed output (so the credit drained to zero and the stream
  stalled permanently), and on process exit the node closed the channel — which
  discards the credit-gated outbox — before that queued output had transmitted
  (truncating the tail). The client now grants window credit per consumed chunk
  in `ClientRuntime.executeStreaming`, and the node waits for the channel outbox
  to drain (bounded) before closing the session.

## 1.18.0

### Changed

- **`omnyshell exec` and `omnyshell run` stream output live.** Both commands
  previously buffered all remote stdout/stderr and printed it only after the
  command exited, so a long-running command (e.g. `exec web-01 "make build"`)
  showed nothing until completion. They now forward each output chunk to the
  terminal as it arrives. A new `ClientRuntime.executeStreaming(...)` delivers
  chunks via `onStdout`/`onStderr` callbacks and returns the exit code; the
  existing buffered `ClientRuntime.execute(...)` is unchanged and now builds on
  top of it.

## 1.17.0

### Added

- **Gzip compression for directory-drive sync (omnydrive 1.3.0).** Drive content
  now transfers gzip-compressed over the `DriveMessage` channel. omnyshell carries
  drive content over its own Hub-brokered channel rather than omnydrive's HTTP
  transport, so the HTTP layer's automatic gzip never applied here; this brings the
  same saving to the channel by reusing omnydrive's transport-agnostic
  `ContentCompression` policy (gzip level 4) at the wire edges. File reads, file
  writes and the JSON manifest are compressed; payloads below 1 KiB and already-
  compressed file types (jpeg, png, mp4, zip, pdf, …) are sent verbatim. Each
  message carries a `gz` header flag so the receiver inflates only what was
  compressed. Git drives are unaffected (they move data via the git CLI).

## 1.16.0

### Added

- **`omnyshell run --with <dir>` co-mounts sibling dependencies.** When a remote
  run needs a directory the project references by a relative path (e.g. a build
  that reads `../dependency-project`), the repeatable `--with` option mounts the
  **nearest common ancestor** of `--dir` and every `--with` — a *wrapper* — and
  sets the remote working directory to `wrapper/<--dir>`, so the same relative
  reference resolves on the node. Only the named directories are synced (an
  `--include` whitelist built from their wrapper-relative paths is applied
  automatically); the rest of the wrapper is never pushed or pulled. Mount reuse
  now also keys on the filter, so changing the `--with` set creates a fresh mount
  instead of reusing one with a stale whitelist. This is the safe alternative to
  `..` traversal: every synced path stays within the mounted wrapper root.

## 1.15.0

### Added

- **Partial directory mounts via `--include`/`--exclude` (omnydrive 1.2.0).**
  `omnyshell drive mount` and the inner `:drive mount` gain repeatable
  `--include`/`--exclude` options (gitignore-style globs: `*`, `**`, `?`,
  trailing-slash subtree matching) so a mount can sync only part of a local
  directory. Exclude wins over include; include acts as a whitelist. The filter
  is rejected when combined with `--git` (directory mounts only). It is persisted
  on the mount record and enforced node-side at the serving boundary: the node
  applies it to every manifest/read/write/delete, so excluded files are never
  hashed, pushed, pulled, or deleted, and baseline hashes stay consistent across
  both sides of a sync.

### Changed

- **Bumped omnydrive 1.1.4 → 1.2.0.** The upgrade is backward-compatible for
  existing mounts: the new `PathFilter` defaults to empty (whole-tree sync) and
  the `Drive`/`LocalContentSource`/`ManifestBuilder` filter parameters are
  optional, so unfiltered mounts behave exactly as before.

## 1.14.0

### Changed

- **Faster directory manifests (omnydrive 1.1.4).** Bumped omnydrive, whose
  `ManifestBuilder` now backs each build with a persisted stat-cache
  (`<root>/.omnydrive/manifest-cache.json`), reusing a file's recorded hash when
  its `(size, mtime)` are unchanged. An unchanged mount with thousands of files
  now costs one `stat()` per file instead of a full read + SHA-256. The produced
  `FileManifest` — and therefore the content-addressed `SyncRef` OmnyShell's
  drive sync compares — is byte-identical to a full rebuild, so no OmnyShell code
  change was required. The cache is advisory: a missing, stale, or unwritable
  cache silently falls back to a full rebuild. The `.omnydrive` directory is
  excluded from manifests, so it is never synced.

## 1.13.0

### Changed

- **Faster directory drive sync (omnydrive 1.1.3).** Bumped omnydrive, whose
  `DirectorySynchronizer` now transfers changed files concurrently (up to 8 in
  flight) instead of one at a time, hiding per-file round-trip latency. This is
  safe over OmnyShell's single drive channel: request frames are written
  atomically per message (`Channel._sendData`) and the node serializes effects
  in arrival order (`NodeDriveService`), with replies matched by correlation id.
  No OmnyShell code change was required.

### Added

- **`omnyshell run` reuses a matching mount across repeated calls.** Running the
  same local directory against the same node no longer mints a new ephemeral
  mount and re-pushes the whole tree each time. If a registered read-write
  directory mount matches, `run` (and `exec --mount`) reuses it and only syncs
  the changed files before running. Matching: an explicit `--mount-path` matches
  on node + local dir + remote path; an ephemeral run (no `--mount-path`)
  reuses a previous *ephemeral* mount for the same node + local dir (its recorded
  path is reused). The most recently mounted match wins. Pass `--fresh` to force
  a brand-new mount. Mount records now persist an `ephemeral` flag to support
  this.

## 1.12.1

### Fixed

- **`omnyshell run` (and `exec --mount`) failed on the default directory.**
  Mounting `.` / `./` threw `Invalid drive id "<node>/."`: the absolute form of
  `.` ends in `/.`, so the derived mount name became `.`. `DriveManager`
  now normalizes the local path before deriving the mount name and sync root.
- **`omnyshell run` ephemeral mount failed when the node's working directory was
  not writable** (`PathAccessException: Creation failed, path = '.omnyshell'`,
  errno 13). The default ephemeral mount path was relative, so the node resolved
  it against its process working directory (often a non-writable system dir).
  It is now rooted at the node user's home (`~/.omnyshell/run/...`); the node
  expands a leading `~` in both the drive mount root and the exec working
  directory, so the mount lands somewhere writable and the command still runs in
  the same place. A user-supplied `~/...` `--mount-path` / `--cwd` is expanded
  too.

## 1.12.0

### Added

- **`omnyshell run` — edit locally, run remotely, get results back.** A new
  top-level command that mounts a local directory onto the node (pushing the
  files up), runs a command **inside** it, then syncs whatever the command
  produced back down to local. It wraps the existing OmnyDrive mount machinery,
  so it rides the same authenticated `wss` session — no extra ports. By default
  the mount is left registered (re-run, `drive sync`, or `drive unmount` later);
  the remote path is ephemeral unless `--mount-path` is given, and the command's
  working directory defaults to the mount path. Flags: `--dir` (local directory,
  defaults to the current dir), `--mount-path`, `--mount-name`, `--initial-sync`,
  `--sync-interval` (periodic sync-back while running), `--cwd`, `--unmount` and
  `--clean-remote` (delete the node copy on teardown).
- **`omnyshell exec` gains a working directory and the same mount lifecycle.**
  `--cwd <dir>` sets the remote command's working directory. `--mount <local-dir>`
  (with the same `--mount-path` / `--sync-interval` / `--unmount` / `--clean-remote`
  options as `run`) mounts a directory, runs the command in it, and syncs the
  results back — `run` is the convenience form that mounts a directory by default.

## 1.11.1

### Fixed

- **Windows service ran a stale version after an upgrade.** A
  `dart pub global activate` install launches as `dart <snapshot>`, and Windows
  **locks that pub-cache snapshot while the service runs** — so `pub global
  activate <new version>` could not rewrite it, and uninstalling then
  reinstalling the service just re-pinned the same stale snapshot, so the latest
  omnyshell never took effect. `service install` now stages a private copy of
  the runtime under `%LOCALAPPDATA%\OmnyShell\bin` (or `%OMNYSHELL_HOME%\bin`)
  and points the Task Scheduler task there: upgrades can rewrite the pub-cache
  snapshot freely, and each (re)install refreshes the copy from the
  currently-installed version. The installer also stops a running task first so
  its lock is released before the copy is replaced, and `uninstall` cleans up the
  staged copy.

## 1.11.0

### Added

- **TCP tunnels / port forwarding.** Expose an internal TCP port — a connected
  node's, or your own machine's (`--local`) — on a public port of the Hub, so
  external clients reach an otherwise-unreachable service (a NAT'd node's
  database, a localhost dev server) through `hub-host:PUBLIC_PORT`. Forwarded
  bytes ride the existing authenticated, multiplexed `wss` connection — no extra
  listener on the node and no new credential. The Hub binds the public listener
  within an operator-configured range (`hub start --tunnel-port-range
  20000-20100`, **fail-closed** when unset) and authorizes each open with the
  same `RoleBasedAuthorizer`. Ownership is by principal, so a node-exposed tunnel
  outlives the requesting client and can be listed or closed from a later
  connection. Use `omnyshell tunnel open <node> <port>` (or `--local <port>`),
  `omnyshell tunnel list` / `close`, the in-session `:tunnel` command, or the
  Client SDK (`openTunnel` / `listTunnels` / `closeTunnel`). Built on
  [`tcp_tunnel`](https://pub.dev/packages/tcp_tunnel)'s `PortRange`.
- **`:tree` local command.** Prints a sized directory tree of a remote path from
  inside an interactive session.

## 1.10.2

### Added

- **`:info` now reports the shell protocol family and more.** The listing adds the
  remote shell's command-language family (`POSIX (sh/bash)`, `PowerShell`, or
  `cmd.exe`) — useful on Windows nodes where the node picks the shell — alongside
  the node display name, global UID, connected Hub URI, operator labels, and the
  session id/mode.

### Fixed

- **Windows node service no longer leaves a black console window open.** A
  user-scope `service install` registered the Task Scheduler task with an
  interactive logon token, so the `cmd.exe` action's console window stayed
  visible on the desktop for as long as the node ran. User-scope tasks now use an
  **S4U** principal ("run whether the user is logged on or not"), so the daemon
  runs in a non-interactive session: no window appears, and it keeps running
  after logoff. System-scope installs (session 0) are unaffected.

- **`:tree` no longer crashes with a `FormatException` against a non-UTF-8 node.**
  The command decoded the remote `find`/`stat` output (and error text) with a
  strict UTF-8 decoder, so a Windows node's OEM-codepage error message threw
  `FormatException: Missing extension byte` and took down the session. Remote
  command output in the local commands is now decoded tolerantly
  (`allowMalformed: true`), matching the rest of the client. (Note: `:tree` still
  relies on POSIX `find`/`stat`, so it only produces a tree on nodes that provide
  them; on a bare Windows shell it now reports the error cleanly instead of
  crashing.)

## 1.10.1

### Fixed

- **Windows `connect` no longer fails when WSL is present but has no distro.** The
  shell probe picked `C:\Windows\System32\bash.exe` (the WSL launcher) because it
  exists on `%PATH%`; with no distro installed it prints "no distributions
  installed" and exits 1, closing the session immediately. Each `bash` candidate
  is now verified by running `bash -c "exit 0"` and is only chosen when it exits
  cleanly — an unusable WSL `bash.exe` is skipped and the probe falls through to
  PowerShell. A working WSL bash still wins; the check runs at most once per node
  process.

## 1.10.0

### Added

- **`connect` now works against Windows nodes.** The interactive session protocol
  was POSIX-only (`trap`, `eval`, `stty`, and a `printf`/`git`/`id` prompt
  marker), so connecting to a Windows node — which spawned `cmd.exe` — produced
  only "command not recognized" errors. The node now selects the best interactive
  shell on Windows, preferring **bash** (Git Bash / WSL), then **PowerShell**
  (`pwsh`/`powershell`), then **`cmd.exe`**, and reports the chosen shell *family*
  to the client (via `SessionOpened`). The client speaks a matching `ShellDialect`
  for that family:
  - **bash** reuses the proven POSIX protocol unchanged;
  - **PowerShell** emits a PowerShell-native prompt marker (cwd, git branch/status
    counts, and an `Administrator` → `root` privilege flag) with the per-line
    prompt suppressed;
  - **`cmd.exe`** is a degraded last resort that tracks the working directory
    (`%CD%`) only.

  POSIX nodes (Linux/macOS) and Windows-with-bash are byte-identical to before;
  Windows `exec` mode still runs through `cmd.exe /c` unchanged.

## 1.9.1

### Added

- **`omnyshell --version` (`-V`).** Prints `omnyshell <version>` and exits,
  following the usual console convention. The program name and version now also
  head the CLI `--help` output and the interactive `:help` listing.

### Fixed

- **Windows `service install` no longer fails with "cannot switch encoding".**
  The Task Scheduler definition that `schtasks /Create /XML` imports must be a
  UTF-16 file; it was written as UTF-8, so `schtasks` rejected it ("the XML is
  malformed … cannot switch encoding"). The file is now declared and written as
  UTF-16 (little-endian with a BOM).

## 1.9.0

### Added

- **`:tree` local command — a sized directory tree of a remote path.** Prints a
  `tree -lh`-style listing of a path on the connected node (default: the current
  remote directory), annotating every file with its size and every directory
  with its aggregated total in human-readable form. Supports `:tree [path]`,
  `-L <depth>` to limit display depth (`0` = unlimited), and `-a` to include
  hidden entries (dot-files are skipped by default). Symlinks are shown as
  non-followed leaves. The tree is built client-side from a single
  `find … -exec stat …` run on the node (GNU or BSD `stat` chosen by node OS),
  so directory totals stay accurate even when the display depth is truncated.

### Fixed

- **Installing the Node/Hub as a Windows service no longer fails with error
  1053.** `sc start dart_omnyshell_node` failed with "The service did not respond
  to the start or control request in a timely fashion" because a plain Dart
  console app cannot perform the in-process Service Control Manager handshake
  (`StartServiceCtrlDispatcher` → `SetServiceStatus`), so the SCM killed it after
  its timeout. On Windows the `service` commands now run the daemon through
  **Task Scheduler** (`schtasks.exe`) instead of the SCM: a boot-triggered task
  (system scope, runs as LocalSystem) or logon-triggered task (user scope) with
  no execution time limit and restart-on-failure, wrapping the run in `cmd.exe`
  to set `OMNYSHELL_HOME` and capture a log. Linux (systemd) and macOS (launchd)
  are unchanged.

## 1.8.3

### Fixed

- **`sessions list` now shows the real COMMAND and PATH.** The COMMAND column
  was always `-` and PATH was frozen at the directory each session was opened in
  (it never followed `cd`), for both attached and detached sessions. The default
  PTY backend runs the interactive shell *under* a `script(1)` wrapper, so the
  session pid is the wrapper's — whose controlling terminal is the node's, not
  the session's pty, and whose cwd never changes. Process inspection now descends
  to the real shell beneath the wrapper before reading its foreground command and
  working directory.

## 1.8.2

### Fixed

- **Detach no longer leaves stray escape sequences on the local terminal.** A
  local `:detach` returned early without restoring the terminal, so DEC private
  modes a full-screen remote program (vim, claude…) had enabled — mouse
  tracking, bracketed paste, alt-screen, hidden cursor, SGR — stayed on and the
  terminal kept emitting special characters (e.g. `ESC[<…M` mouse reports on
  every mouse move). Both detach paths now share one reset sequence and clean up
  the terminal.

## 1.8.1

### Changed

- **Upgraded `omnydrive` to `^1.1.2`.** Picks up the fix that prevents a mount
  sync from silently discarding local-only changes. OmnyShell already guards
  this in `DriveManager._autoDirection` (read-only mounts only push, read-write
  mounts only pull when the local copy is unchanged, and a two-sided change
  surfaces a conflict); added regression tests covering remote→local pulls of
  new node files, read-only mounts never pulling, and divergent syncs refusing
  to clobber local work.

## 1.8.0

### Added

- **Peek at a session's current screen without attaching.** The new
  `omnyshell sessions peek <node> <session-id>` prints a session's current
  screen — the same bytes a resume would paint, captured by the node's
  alt-screen-aware replay buffer — without connecting to it or delivering any
  input. Works for both running (attached) and detached sessions you own.
- **`sessions list` now shows the current command and path.** Each row gains a
  `COMMAND` (the foreground command, or `-` at the prompt) and `PATH` (the
  session's working directory) column, queried best-effort by the node from the
  OS (Linux/macOS).
- **New sessions start in your home directory.** A freshly opened session now
  starts in the node user's home directory (like `cd ~`) instead of wherever the
  node process was launched. An explicit per-request working directory still
  takes precedence.

### Changed

- **Profile `PATH` is deduplicated on export.** When syncing the node profile,
  the captured `PATH` now has empty and duplicate entries removed (first
  occurrence wins, order preserved) before it is written to `profile.yaml`.
- **Clearer `omnyshell node profile sync` reporting.** When nothing changes it
  reports `Node PATH already up to date.`; when it writes a change it now also
  reminds you to restart the node for the new `PATH` to take effect. (The
  restart hint is omitted during `node start`, which re-loads the profile
  immediately.)

## 1.7.0

### Added

- **Node environment profile (`~/.omnyshell/profile.yaml`).** Sessions run the
  node's shell non-interactively, so no rc file is sourced and `$PATH` starts
  bare. The node now applies an `env:` map from `~/.omnyshell/profile.yaml`
  (values support `${VAR}` expansion) as the `baseEnvironment` of every shell
  **and** exec session. On an interactive `node start` the node derives `PATH`
  from your login shell rc (`~/.zshrc`, `~/.bash_profile`, …) and prompts before
  writing it when it differs; non-interactive starts leave the profile untouched
  and print a hint. New flags `--profile <path>` and `--no-profile-sync`, plus an
  `omnyshell node profile sync [--yes]` subcommand to refresh on demand.
- **Remember `--insecure-skip-verify` at login.** Logging in with
  `--insecure-skip-verify` now asks whether to persist the setting for that Hub;
  when stored, later commands reusing the saved session skip TLS verification
  without re-passing the flag. A non-interactive login defaults to not storing
  it, and re-running `login` without the flag (or `logout`) clears it.

## 1.6.1

- Dependency updates in `pubspec.yaml`:
  - `cryptography`: updated from ^2.7.0 to ^2.9.0
  - `omnydrive`: updated from ^1.1.0 to ^1.1.1
  - `lints`: updated from ^6.0.0 to ^6.1.0
  - `test`: updated from ^1.25.6 to ^1.31.1

## 1.6.0

### Added

- **Manage OmnyDrive mounts from inside a session with `:drive`.** The new local
  command is the in-session counterpart of the top-level `omnyshell drive` CLI:
  because the session is already attached to one node, the node is implicit, so
  paths take no `<node>:` prefix and every operation is scoped to the connected
  node. Subcommands mirror the CLI — `:drive ls`, `:drive mount <local-dir>
  <remote-path>` (or `--git <url> <remote-path>`, with `--rw`,
  `--no-initial-sync`, `--name`, `--branch`, `--depth`), `:drive status`,
  `:drive sync [--push|--pull]`, `:drive resolve [--accept-local|--accept-origin|
  --reclone]`, `:drive remount`, and `:drive unmount [--sync-first]
  [--no-keep-remote]`. A mount-id belonging to a different node is refused, and
  mounts share the same on-disk registry as the CLI.
- **Background `:drive watch`.** `:drive watch <mount-id> [--interval S]
  [--debounce MS]` auto-syncs a mount in the background while the shell stays
  usable, logging each sync above the prompt; `:drive unwatch [<mount-id>]` stops
  one or all watchers (teardown also runs automatically when the session ends or
  the mount is unmounted). Background output repaints around the input line via a
  new `LocalCommandContext.printAbove` hook.
- **Live drive sync progress.** Every drive operation now reports progress as it
  runs instead of only a final count: `sync`, `mount`, `resolve`, `remount` and
  `watch`, for both the `omnyshell drive` CLI and the in-session `:drive` command.
  The top-level CLI renders an in-place bar
  (`[##########----] 71%  5/7 files  src/main.dart`); in-session prints a
  throttled `syncing N/M: path` line above the prompt. Per-file granularity for
  directory mounts comes from omnydrive ≥ 1.1.0's per-file `ProgressEvent`s; git
  push/clone show a coarse `pushing…` / `cloning…` phase. Threaded through a new
  `DriveManager` `onProgress` callback and a `SyncProgressBar` renderer.

## 1.5.1

### Fixed

- **No more stray characters on the terminal after a session detaches.** Two
  separate leaks were writing to the local terminal once a session was already
  gone. (1) The `connect` client never cancelled its remote stdout/stderr
  listeners on detach, so bytes still buffered in the channel were flushed
  afterwards — at an idle prompt the line editor repainted around them, smearing
  erase/prompt escape sequences onto the detached terminal. The listeners are now
  guarded against the detached state and cancelled on teardown. (2) When a session
  was detached from another window mid full-screen program, the terminal reset
  undid the alternate screen, cursor and color attributes but **not** mouse
  reporting, so every later mouse move spewed SGR mouse reports (`ESC[<…M`) onto
  the terminal. The detach reset now also disables every mouse-tracking mode
  (1000/1002/1003 and the 1005/1006/1015 encodings) and bracketed paste (2004).

- **Interactive sessions no longer freeze on heavy output.** The `connect`
  client consumed remote stdout/stderr without ever replenishing the channel's
  send window, so after a cumulative 256 KiB the node's flow-control credit
  drained and all further output stalled — the session appeared frozen. This
  surfaced most often with full-screen TUIs that repaint the whole screen on
  every scroll (e.g. `claude`'s plan view, `vim`, `less`, `htop`), which exhaust
  the window within a handful of redraws. The client now grants window credit for
  every chunk it consumes. The node grants stdin credit symmetrically, so a large
  paste into a full-screen program can't stall input either.

## 1.5.0

### Added

- **Detachable sessions.** Leave a node without killing the remote shell and
  reconnect later. From the interactive prompt, `:detach [timeout]` parks the
  session — the PTY, shell and child processes keep running on the node — and
  prints a short id to resume with (`:detach`, `:detach 30m`, `:detach 2h`,
  `:detach 1d`; units `s`/`m`/`h`/`d`). Manage detached sessions from the CLI:
  `omnyshell sessions list <node>`, `omnyshell sessions resume <node> <id>` (a
  full id, short handle or unambiguous prefix), and
  `omnyshell sessions kill <node> <id>`. Sessions are owned by one
  authenticated user on one node; the node enforces ownership and never reveals
  another user's sessions. A dropped client connection **auto-detaches** by
  default (preserving the shell) rather than terminating it. Output produced
  while detached is retained in an in-memory capture and replayed on resume.
  Detached-session state lives only in node memory — nothing is written to disk
  and it is lost on node restart by design. The Hub only authenticates, routes
  and correlates replies; it never persists detached-session metadata. New
  client APIs: `RemoteSession.detach()`, `ClientRuntime.resumeSession()`,
  `listDetachedSessions()`, `killDetachedSession()`; new `NodeConfig`
  `autoDetachOnDisconnect`, `autoDetachTimeout`, `cleanupInterval`.

- **Detach a running session from another window.** Because `:detach` can't be
  typed while a full-screen program (vim, top, less, a REPL) owns the terminal,
  `omnyshell sessions detach <node> [session-id] [timeout]` detaches a *running*
  session from a separate terminal — the attached window drops out of the
  full-screen app with its terminal restored and prints a resume hint, and the
  remote shell keeps running. With no `session-id` it targets your sole active
  session on that node (errors if several). `omnyshell sessions list <node>` now
  shows **active** sessions too (STATUS `attached`/`detached`) so you can find
  the id. New client APIs: `ClientRuntime.detachActiveSession()`,
  `listSessions()`, and `RemoteSession.wasDetached` / `detachOutcome`.

- **`sessions kill` terminates running sessions too.** `omnyshell sessions kill
  <node> <id>` now resolves both **active** (attached) and detached sessions, so
  you can kill a running session from another window; the attached client is
  disconnected. New `ClientRuntime.killSession()` (the old `killDetachedSession`
  remains as a deprecated alias).

- **Resume restores full-screen programs.** The node now keeps a continuous,
  alt-screen-aware capture of recent output for every session (not just while
  detached), so resuming into `nano`/`vim`/`htop`/`less` repaints the program's
  current screen — the frame it had drawn *before* detaching — instead of a
  blank terminal. Resume into a full-screen program attaches in passthrough
  without injecting a prompt marker (which previously typed into the program);
  the program's existing completion marker restores the prompt when it exits.
  Restoration is at the detached geometry. `SessionOpened` gains an `altScreen`
  flag (exposed as `RemoteSession.resumedInAltScreen`). The prompt-completion
  marker token is derived from the stable session id (reported unchanged across
  connect and resume), so a resumed client recognizes the marker the running
  program leaves behind and reliably repaints the prompt after the program
  exits — with the correct working directory.

## 1.4.0

### Added

- **Detachable sessions.** Leave a node without killing the remote shell and
  reconnect later. From the interactive prompt, `:detach [timeout]` parks the
  session — the PTY, shell and child processes keep running on the node — and
  prints a short id to resume with (`:detach`, `:detach 30m`, `:detach 2h`,
  `:detach 1d`; units `s`/`m`/`h`/`d`). Manage detached sessions from the CLI:
  `omnyshell sessions list <node>`, `omnyshell sessions resume <node> <id>` (a
  full id, short handle or unambiguous prefix), and
  `omnyshell sessions kill <node> <id>`. Sessions are owned by one
  authenticated user on one node; the node enforces ownership and never reveals
  another user's sessions. A dropped client connection **auto-detaches** by
  default (preserving the shell) rather than terminating it. Output produced
  while detached is retained in an in-memory capture and replayed on resume.
  Detached-session state lives only in node memory — nothing is written to disk
  and it is lost on node restart by design. The Hub only authenticates, routes
  and correlates replies; it never persists detached-session metadata. New
  client APIs: `RemoteSession.detach()`, `ClientRuntime.resumeSession()`,
  `listDetachedSessions()`, `killDetachedSession()`; new `NodeConfig`
  `autoDetachOnDisconnect`, `autoDetachTimeout`, `cleanupInterval`.

- **Detach a running session from another window.** Because `:detach` can't be
  typed while a full-screen program (vim, top, less, a REPL) owns the terminal,
  `omnyshell sessions detach <node> [session-id] [timeout]` detaches a *running*
  session from a separate terminal — the attached window drops out of the
  full-screen app with its terminal restored and prints a resume hint, and the
  remote shell keeps running. With no `session-id` it targets your sole active
  session on that node (errors if several). `omnyshell sessions list <node>` now
  shows **active** sessions too (STATUS `attached`/`detached`) so you can find
  the id. New client APIs: `ClientRuntime.detachActiveSession()`,
  `listSessions()`, and `RemoteSession.wasDetached` / `detachOutcome`.

- **`sessions kill` terminates running sessions too.** `omnyshell sessions kill
  <node> <id>` now resolves both **active** (attached) and detached sessions, so
  you can kill a running session from another window; the attached client is
  disconnected. New `ClientRuntime.killSession()` (the old `killDetachedSession`
  remains as a deprecated alias).

- **Resume restores full-screen programs.** The node now keeps a continuous,
  alt-screen-aware capture of recent output for every session (not just while
  detached), so resuming into `nano`/`vim`/`htop`/`less` repaints the program's
  current screen — the frame it had drawn *before* detaching — instead of a
  blank terminal. Resume into a full-screen program attaches in passthrough
  without injecting a prompt marker (which previously typed into the program);
  the program's existing completion marker restores the prompt when it exits.
  Restoration is at the detached geometry. `SessionOpened` gains an `altScreen`
  flag (exposed as `RemoteSession.resumedInAltScreen`). The prompt-completion
  marker token is derived from the stable session id (reported unchanged across
  connect and resume), so a resumed client recognizes the marker the running
  program leaves behind and reliably repaints the prompt after the program
  exits — with the correct working directory.

### Changed

- **Interactive `connect` now hands the terminal to the remote while a command
  runs, instead of guessing from the command text.** The managed prompt is drawn
  only when the shell is idle; the moment a command is dispatched the client
  enters raw passthrough and lets the remote program own the terminal until the
  `CwdMarker` completion signal returns. This fixes full-screen programs (vim,
  nano, less, top) and interactive line-readers (`read`, `y/N` confirmations,
  REPLs) corrupting — or being corrupted by — the local prompt, and replaces the
  fragile alternate-screen detection plus hardcoded foreground-program list.

- **Cooked-mode input now echoes correctly.** Because the remote shell runs with
  `stty -echo`, the dispatched command is wrapped to re-enable echo just for the
  program's runtime input (`stty echo ; eval '<cmd>' ; <marker> ; stty -echo`),
  so `read`/`cat`/`y-N` prompts show what you type while password prompts stay
  hidden (those programs disable echo themselves). No node-side change is needed.

### Fixed

- **Output arriving at the idle prompt no longer tangles with the input line.**
  A backgrounded job (`cmd &`) printing while you type now erases and repaints
  the prompt around its output.

## 1.3.3

- dart_service_manager: ^1.2.2

## 1.3.2

### Added

- **`--verbose` (`-v`) flag on every `omnyshell service` subcommand.** Drops the
  service manager's console logger to debug level so the underlying
  install/lifecycle steps (and the 1.2.0 user-systemd/privilege diagnostics)
  are printed; without it, info and warnings are shown as before.

- dart_service_manager: ^1.2.1

## 1.3.1

### Changed

- **Bumped `dart_service_manager` to `^1.2.0`.** `omnyshell service install`
  now benefits from the package's new install-time safeguards with no flag
  changes: on Linux, user-scoped installs auto-configure a persistent per-user
  systemd environment (enables lingering, resolves the user D-Bus bus and
  `XDG_RUNTIME_DIR`) so a `--user` Hub/Node survives logout/reboot and no longer
  hits `Failed to connect to bus`; and `install` now warns when the requested
  scope mismatches the current privilege level (e.g. running under sudo with the
  default user scope, or `--system` without elevation).

## 1.3.0

### Added

- **`omnyshell service` — install the Hub or Node as a native OS service.** A new
  command group registers the running `omnyshell` executable with the platform
  service manager (systemd on Linux, launchd on macOS, the Service Control Manager
  on Windows) via [`dart_service_manager`](https://pub.dev/packages/dart_service_manager),
  so a Hub or Node starts at boot and is restarted on failure. The flags passed to
  `service install <hub|node> …` are the exact `hub start` / `node start` flags and
  are captured into the generated unit/plist; path flags (`--cert`, `--key`,
  `--ca`, `--authorized-keys`) are absolutized. Subcommands: `install`,
  `uninstall`, `start`, `stop`, `restart`, `status`, and `reconfigure`. Installs to
  the current user by default; `--system` installs machine-wide and runs with
  `OMNYSHELL_HOME=/var/lib/omnyshell` (override with `--data-dir`). `--dry-run`
  prints the rendered definition without touching the system, and `--force`
  replaces an existing service.

## 1.2.2

### Fixed

- **Nodes now report their real OmnyShell version.** `NodeConfig.agentVersion`
  defaults to `omnyShellVersion` instead of a hardcoded `0.1.0`, so a node's
  advertised `Agent:` version (shown in `:info` and node details) reflects the
  actual build. `omnyShellVersion` is now the single source of truth and is kept
  in sync with `pubspec.yaml`, guarded by a new `version`-tagged test.

## 1.2.1

### Added

- **`--insecure-skip-verify` flag to bypass TLS verification.** Available on all
  connection commands (`login`, `node start`, `connect`, `exec`, `drive`, …), it
  disables both CA-trust and hostname verification so clients/nodes can reach a
  Hub presenting a self-signed certificate or a cert whose CN/SAN does not match
  the connection hostname (common with self-hosted hubs). Opt-in and insecure:
  it prints a `[security] WARNING` to stderr whenever active and is intended only
  for trusted self-signed/dev hubs. The setting is per-invocation and is not
  persisted into saved sessions.

## 1.2.0

### Added

- **`omnyshell drive` mounts directories and git repos onto remote node paths
  (OmnyDrive integration).** A new command group binds a local directory — or a
  git repository — to a path on a connected node and synchronizes the two over
  the same authenticated `wss` session (no extra ports or credentials). Built on
  [OmnyDrive](https://github.com/OmnyGrid/omnydrive): content-addressed manifests
  and explicit conflict detection (never a silent merge).
  - `drive mount <local-dir> <node>:<remote-path>` (and `--git <url>` with
    `--branch`/`--depth`) creates a mount; `--rw` makes the node mirror writable,
    `--name` overrides the mount name, `--no-initial-sync` skips the first push.
  - `drive ls`, `drive status <id>` inspect mounts (read local state, no Hub);
    `drive sync <id>` (`--push`/`--pull`/auto) synchronizes once; `drive watch
    <id>` (`--interval`/`--debounce`) auto-syncs live on filesystem changes.
  - `drive resolve <id>` (`--accept-local`/`--accept-origin`/`--reclone`) clears a
    conflict; `drive unmount <id>` (`--sync-first`, `--no-keep-remote`) tears one
    down; `drive remount <id>` re-establishes it after a node/CLI restart.
  - Direction is automatic: read-only mounts push, read-write mounts push/pull/no-op
    based on which side changed; a two-sided change surfaces a conflict instead of
    clobbering work.
  - Transport: a new `SessionMode.drive` carries a framed request/response RPC
    (`NodeDriveService` on the node serves a sandboxed content source and git ops;
    the client runs OmnyDrive's directory synchronizer against a
    `ChannelContentSource`). Mount state persists in `~/.omnyshell/mounts.json`.
  - Nodes advertise a `drive` capability and accept mounts by default; the
    `NodeConfig.driveEnabled` / `driveRoots` options gate and path-restrict them.
  - New client APIs: `DriveManager`, `MountStore`/`MountRecord`,
    `ChannelContentSource`, `DriveRpcClient`.

## 1.1.0

### Added

- **`omnyshell cert gen` generates the TLS files a Hub needs.** A new `cert gen`
  command builds a local CA and a Hub server certificate signed by it, writing
  `ca.crt` / `ca.key` / `server.crt` / `server.key` — the set the Hub uses
  (`hub start --cert/--key`) and that nodes and clients trust (`--ca`). Options:
  `--out` (output directory, default `certs`), `--host` (repeatable, adds SAN
  entries beyond the default `localhost`/`127.0.0.1`), `--cn`, `--days`,
  `--ca-days`, and `--force` (overwrite existing certs). It is the built-in
  equivalent of the `tool/gen-dev-certs.sh` script; both shell out to `openssl`,
  which must be on `PATH`. The generation logic is also exposed in the API as
  `CertGenerator`.

## 1.0.0

### Added

- **`:download` can fetch a remote path as a compressed archive.** Pass `--gz` or
  `--zip` for a file, or `--tar.gz` or `--zip` for a directory, e.g. `:download
  /var/log --tar.gz` or `:download /etc/hosts --gz`. The archive is built on the
  node (via `gzip`/`tar`/`zip` in a temp file, removed afterward) so only the
  compressed bytes are transferred. The local file is named `<base>.<ext>` by
  default, or written into a destination directory / explicit path if given.
  Invalid combinations (e.g. `--gz` on a directory) and missing remote tools are
  reported clearly. Plain `:download` is unchanged.

- **`:ping` accepts a count**, e.g. `:ping 3` sends three pings in sequence and
  prints each round-trip plus a `min · avg · max` summary. `:ping` with no
  argument behaves as before (a single ping).

- **Prefix-aware history search in `connect`.** When you have typed something at
  the prompt, Up/Down now walk only the history entries that start with that
  prefix (the text before the cursor), newest-first — e.g. type `git ` then press
  Up to cycle just your previous `git` commands. With an empty line it behaves as
  before, walking all entries; editing the line recomputes the prefix.

- **TAB completion in `connect`, like a normal `ssh` shell.** Pressing Tab now
  completes the word under the cursor: command names (first word) are resolved by
  scanning the node's `$PATH`, and arguments are completed as file/directory
  paths (directories get a trailing `/`). A unique match is inserted (with a
  trailing space for non-directories); several matches complete the longest
  common prefix, and pressing Tab again lists them. Candidates are produced by a
  one-off remote `exec` run in the session's current directory (portable POSIX
  `sh`, no `bash`-only `compgen`), so relative paths resolve correctly.

### Fixed

- **Interactive confirmation prompts now work (e.g. `:download`'s "Proceed? [y/N]").**
  The line editor previously paused all input while a local command was running,
  so the answer line could never be read — the prompt appeared to ignore `y` +
  Enter. Prompts are now read through the editor directly while a command is in
  flight; Ctrl-C cancels a prompt (counts as "no"), and non-interactive sessions
  auto-proceed. Stray keystrokes during a running transfer are still ignored.

- **The cwd/git prompt marker no longer interferes with foreground programs.**
  When a command launches an interactive program (editor/pager/monitor such as
  `nano`/`vim`/`less`/`top`, or a bare REPL like `python`/`node`), the `connect`
  client now switches to raw passthrough immediately — detected from the typed
  command, not just from the alternate-screen output sequence. This fixes the
  marker being injected into the program's stdin (e.g. on each Enter inside
  `nano`) on backends where the alternate screen is never reported to the client,
  such as the macOS `script(1)` PTY whose stdout is not a tty. The Ctrl-C prompt
  resync is likewise suppressed while a foreground program owns the terminal.

- **Enter is now recognised inside remote full-screen apps and their prompts**
  (e.g. confirming nano's "File Name to Write" on `Ctrl-X`). Raw passthrough now
  forwards the Enter key as a carriage return (`\r`), matching `ssh`: Dart's raw
  mode leaves `ICRNL` enabled, so the local terminal delivers Enter as `\n`,
  which some apps accept in their editor body but ignore at status-bar prompts.

### Changed

- **No `git` queries after read-only commands.** Commands that cannot change the
  working directory or git state (e.g. `ls`, `cat`, `pwd`, `git
  status`/`log`/`diff`) now enqueue a lightweight completion *ping* instead of
  the full cwd/git marker: the prompt still repaints in the right place (after
  the command's output) and keeps its current cwd/branch/status, but the remote
  no longer runs `git rev-parse`/`git status`. Blank input lines repaint the
  prompt locally with no remote round-trip at all.

### Removed

- **Disabled the `portable_pty`/native PTY backend**: the PTY exports are removed.

### Added

- **Default PTY backend now uses the system `script(1)` utility — no FFI, no
  native library.** Nodes serve interactive `connect` shells on a real
  pseudo-terminal allocated by the OS `script` command, launched as an ordinary
  child process. The child gets a genuine tty (`isatty()` true; full-screen apps
  like `vim`/`htop` work) at the client's requested geometry. Selectable via
  `node start --pty-backend script|native|none` (default `script`). This avoids
  the native `portable_pty` crash entirely. Trade-off: this backend cannot
  propagate live resize (`SIGWINCH`) to the remote terminal — only the initial
  geometry is honoured; use `--pty-backend native` if you need live resize.
  The client still advertises its local `TERM`/columns/rows when opening the
  session; when no PTY is available (Windows, or `script` missing) the node falls
  back to the pipe-based shell and conveys the initial geometry via
  `TERM`/`COLUMNS`/`LINES` environment variables.

- **Command history keyed by node UID, with change detection.** Interactive
  history is now scoped to the node's deterministic UID rather than its logical
  id, under `~/.omnyshell/history/<user>@<nodeUid>.history`. The last-seen UID
  for each `<user>@<node>` connection target is tracked under
  `~/.omnyshell/node-uids/`; when a node reconnects with a **changed UID** the
  user is alerted and — interactively — prompted whether to **migrate** the prior
  UID's history into the new UID's history (non-interactive sessions migrate
  automatically). The old history file is always left intact as a backup. Nodes
  that report no UID fall back to the legacy `<user>@<node>` key.

- **Deterministic global UIDs for nodes and hubs.** Each node and hub now derives
  a stable identifier from its own identity material rather than a random/time
  seed, so the same machine resolves to the same UID on every start and across
  hubs. A **node UID** (`nod_…`) combines the node's Ed25519 public key (empty for
  token/keyless nodes) with stable hardware/platform attributes — a per-OS
  machine id (`/etc/machine-id`, macOS `IOPlatformUUID`, Windows `MachineGuid`),
  os, arch and hostname. A **hub UID** (`hub_…`) combines the TLS certificate's
  public key (SPKI, so it survives cert renewal when the keypair is reused) with
  the same hardware/platform attributes. Inputs are length-prefixed (TLV) and
  SHA-256 hashed under a per-kind domain-separation tag, then rendered as URL-safe
  base64 — every UID is also a valid node id. The UID is **persisted under
  `~/.omnyshell/{node,hub}.uid`, recomputed on every start, and a change is
  reported loudly** (the previous value is retired into the file's history). The
  node advertises its UID in `node.register` (surfaced in discovery and `:info`);
  the hub advertises its UID in the challenge `hello` so peers can identify and
  pin it. Both are printed at startup by the CLI.

- **Command history with arrow-key navigation.** While connected to a node, the
  interactive prompt now supports a real line editor: **Up/Down** walk
  backward/forward through previously entered commands, and **Left/Right**,
  **Home/End** (also `Ctrl-A`/`Ctrl-E`), **Backspace**, **Delete**, `Ctrl-C`
  (discard line) and `Ctrl-D` (EOF on an empty line) edit the line. History is
  **persisted per node + user** under `~/.omnyshell/history/` (mode `600`), so
  different nodes or principals never share a history; blank
  lines and consecutive duplicates are skipped and the file is capped at 1000
  entries. Both remote shell commands and local `:commands` are recorded;
  confirmation-prompt answers are not. The prompt switches stdin to raw mode on a
  TTY and restores it on exit; piped/non-interactive input falls back to plain
  line reading with history disabled.

### Changed

- **`connect` banners now span the full terminal width.** The welcome banner's
  horizontal rules stretch to the terminal width (no longer capped at 72 columns),
  and exiting/disconnecting now prints a full-width rule before `Session closed`,
  visually separating the finalized session from the local terminal output. The
  closing line also names where you were connected (`Session closed (exit 0) ·
  <node> @ <hub>`).

- **`connect` prompt colors refreshed.** The working directory is now cyan and
  the git segment is blue with a red branch name and green status counts (was a
  blue cwd and a yellow git segment).

- **The `portable_pty` (FFI) PTY backend is temporarily deprecated.**
  `PtyShellBackend`/`PtyShellSession` are retained and still opt-in via
  `node start --pty-backend native` (they support live resize), but are no longer
  the default: the underlying native library has a `SIGCHLD`-handler memory-safety
  bug that races the Dart VM's child reaper and can intermittently crash the node
  (`EXC_BAD_ACCESS` inside `portable_pty_open`). Reported upstream; once fixed this
  backend will be promoted back to the default and the deprecation removed.

### Fixed

- **Ctrl-C interrupts the remote command instead of closing `connect`.** Raw mode
  clears `ICANON` but not `ISIG`, so the terminal raised `SIGINT` on Ctrl-C and
  terminated omnyshell before the keystroke ever reached the line editor.
  Interactive sessions now intercept `SIGINT` at the process level (so omnyshell
  stays alive) and relay it to the remote foreground command, discarding the
  local input line first (or passing straight through to a full-screen app). The
  remote shell installs a no-op `INT` trap at session start so it survives the
  signal — interrupting a running command without killing the (non-interactive)
  shell, while the command itself still receives the default disposition and
  stops. Non-interactive runs keep the default behaviour so a scripted session
  can still be killed with Ctrl-C.

- **Full-screen apps (`nano`/`vim`/`less`/`top`) now work over `connect`.** Two
  problems are fixed. (1) The cwd-marker `printf` was sent on its own line right
  after the command, so the non-interactive remote shell left it in the PTY input
  buffer where a foreground program read it as typed input (every newline in
  `nano` echoed the marker, and a stray `pico.save` could appear). The command and
  marker are now sent as one logical line — `eval '<cmd>' ; <marker>` — so the
  shell consumes both before executing; the marker runs only after the command/app
  exits. `eval` keeps this valid for any command (pipes, trailing `&`, `cd`).
  (2) The client line editor kept buffering keystrokes while a full-screen app was
  running. The client now watches the output stream for the alternate-screen
  sequences (`ESC[?1049h`/`ESC[?1049l`) and, while the app owns the screen,
  switches the editor to raw passthrough so keystrokes reach the app verbatim;
  on exit it restores local line editing and repaints the prompt. (Non-alternate-
  screen interactive programs such as a bare REPL still have no client-observable
  signal and remain best-effort.)

- **`connect` no longer shows the remote shell's own prompt over a real PTY.**
  On a PTY the node's shell ran interactively and printed its own PS1/theme prompt
  and echoed every keystroke — duplicating the client's managed prompt. The
  `script(1)` backend now runs the shell **non-interactively** for `shell` mode,
  reading its command stream from `/dev/stdin` with terminal echo disabled, so the
  client's prompt is the only one shown. A real PTY is still allocated (full-screen
  apps and the requested geometry keep working), matching the prompt-free behaviour
  of the pipe fallback the `CwdMarker` design assumes.

- **Prompt no longer corrupts the cursor on a real PTY.** A PTY's `ONLCR` rewrites
  the cwd-marker line's trailing `\n` as `\r\n`; the stray `\r` was captured as the
  marker's last (privilege) field, so a non-root session rendered `(⚠ \r)` into the
  prompt and the carriage return jumped the cursor to column 0. The marker parser
  now drops a trailing `\r` before splitting fields.

- **PTY sessions now terminate correctly on Linux.** The `portable_pty` native
  library keeps the pty slave fd open for the handle's lifetime, so on Linux the
  master never reports EOF after the child exits (macOS does), leaving the output
  stream open forever — interactive sessions appeared to hang and the real-PTY
  tests timed out on CI. The session now detects child exit explicitly via
  `tryWait()` once all readable output has drained, instead of relying solely on
  master EOF.

## 0.3.0

### Changed

- **Local commands now use a `:` prefix** (`:help`, `:info`, `:exit`, …) instead
  of `/`. The old `/` prefix collided with ordinary shell input that legitimately
  starts with `/` — most notably absolute binary paths such as `/bin/bash`, which
  were intercepted as unknown local commands instead of running. A colon never
  begins a real shell command, so local commands and remote shell input are no
  longer ambiguous. **Breaking:** scripts or muscle-memory using `/help`, `/exit`,
  etc. must switch to `:help`, `:exit`.

### Added

- **`:download` / `:upload` file transfer.** Inside an interactive session,
  `:download <remotePath> [localDest]` and `:upload <localPath> [remoteDest]`
  move files and directories between the client and the node. Transfers run over
  a **separate, parallel Hub connection** (a dedicated `transfer`-mode session),
  so the interactive shell stays responsive. The payload is streamed per file and
  compressed with **GZip level 4** (built-in `dart:io` codec), **resumable** by
  byte offset (re-run to continue a partial copy), and every file's **SHA-256 is
  verified** end-to-end — a mismatch drops the file so a re-run fetches it
  cleanly. Implemented purely over the existing binary channel + credit-window
  flow control, with no Hub changes (handshake/metadata ride a self-framed record
  stream on stdin/stdout). A progress bar is shown on a TTY.
  - **Destination may be a file or a directory** (`cp`/`scp` semantics, resolved
    on the receiving side): an existing directory or a path ending in `/` means
    *write into it* (keeping the source's top-level name); otherwise the
    destination names the result itself (a single file is written to exactly that
    path; a directory copied onto a non-existent path becomes the new root);
    copying a directory onto an existing file is refused.
  - **Pre-transfer confirmation** spells out the resolved destination, the chosen
    mode, and the exact target path of each file (tagged `new` / `overwrite` /
    `resume`) before anything is written.
- **Git branch, status, and privilege in the prompt.** When the remote working
  directory is git-managed, the `connect` prompt now shows the branch and a
  compact status — `user@node:cwd git(branch +S ~M ?U) $` — where `+S ~M ?U`
  counts staged/modified/untracked files and appears only when there are changes.
  A superuser session also shows a `(⚠ root)` indicator. Both are gathered over
  the existing per-command `$PWD` marker (no extra round trip) and ANSI-colorized
  on a TTY (branch yellow, status counts red, root warning bold red; `NO_COLOR`
  honored).
- **Welcome banner on `connect`.** Opening an interactive session now prints a
  rule-separated welcome banner summarizing the connection: the OmnyShell CLI
  version, the node (id, display name, online status, platform, hostname, agent
  version), advertised capabilities (shells, features, max sessions), operator
  labels, the authenticated user and roles, the Hub URL, measured round-trip
  latency, and the session id/mode. Colorized on a TTY (honors `NO_COLOR`) and
  falls back to a plain banner when piped.
- **`login` / `logout` commands.** `omnyshell login` authenticates to a Hub once
  (verifying the credentials with a real auth handshake) and saves the session to
  `~/.omnyshell/credentials.json` (file mode `600`). Subsequent client commands
  (`connect`, `exec`, `nodes list`, `whoami`) then run without credential flags.
  Sessions are keyed by Hub URL with a remembered default, so multiple Hubs are
  supported; explicit `--principal`/`--token`/`--key` still take precedence.
  `omnyshell logout` removes a saved session (`--hub`) or all of them (`--all`).
  Key-based logins reference the existing Ed25519 seed file by path rather than
  copying the secret.

### Documentation

- Document the `login` / `logout` flow and the credential-free command usage in
  the README, and refresh the badge row (status, tag, commits, PRs, code size).

## 0.2.0

### Added

- **Interactive prompt line.** `omnyshell connect` now shows a `user@node:cwd $`
  prompt before each command. The working directory is tracked live via
  lightweight shell integration (a hidden per-session marker that reports `$PWD`
  after each command), and the prompt is ANSI-colorized when stdout is a TTY
  (honoring `NO_COLOR`).

## 0.1.0

Initial release — Stage 1: secure core and a working `Client → Hub → Node`
vertical slice.

### Added

- **Hub-centric architecture.** Clients connect to a Hub by node identity, not
  by `host:port`. The Hub discovers nodes, authenticates and authorizes
  principals, and brokers sessions.
- **WebSocket-on-TLS transport.** All connections are encrypted; there is no
  plaintext or raw-TCP mode. Nodes dial the Hub outbound and hold a persistent
  control connection (NAT-friendly).
- **Multiplexed channel protocol.** SSH-channel-style multiplexing over a single
  connection: JSON control messages on WebSocket text frames, binary stream data
  (stdin/stdout/stderr) behind a compact 10-byte header on binary frames.
- **Pluggable authentication.** `Authenticator` contract with two
  implementations: `PublicKeyAuthenticator` (Ed25519, `authorized_keys`-style,
  replay-resistant nonce challenge) and `TokenAuthenticator` (bearer).
- **Authorization.** `Authorizer` contract with a default role-based
  implementation enforced by the Hub on every session open.
- **Node runtime.** Connect → authenticate → register → advertise capabilities →
  serve sessions, with automatic reconnect and exponential backoff.
- **Hub broker.** `NodeRegistry`, `SessionRouter` (tunnel relay), and a
  `Clock`-driven `HeartbeatMonitor`.
- **Client SDK.** `execute()` for one-shot commands and `startInteractiveShell()`
  for real-time streaming sessions, plus an extensible local `/` command system.
- **Process shell backend.** `ProcessShellBackend` runs commands via
  `Process.start` behind a `ShellBackend` interface (PTY backend can plug in
  later).
- **CLI.** `omnyshell hub start`, `node start`, `connect`, `exec`, `nodes list`,
  and `whoami`, all built on the public Dart APIs.
- **Tests.** Unit, integration and end-to-end coverage over real `wss` loopback
  connections with a self-signed test certificate.
