# ssh-socks-edge

Browse as if you were sitting at a remote machine, without a screen-sharing session.

`ssh-socks-edge` opens an SSH dynamic port forward (a local SOCKS5 proxy) to any host you
can already `ssh` into, and launches a dedicated Microsoft Edge profile that routes
its traffic and DNS through it. Your normal Edge profile is untouched and can run at
the same time.

macOS 13 or later. `ssh`, `lsof`, and `curl` ship with the system. The optional menu
bar app is built from source, so it also needs the Xcode command line tools.

Before you start, make sure `ssh my-remote-host` already works from a terminal,
including the host key prompt. The rest of this tool assumes that.

## Install

    git clone https://github.com/kuzco77/ssh-socks-edge.git ~/src/ssh-socks-edge
    mkdir -p ~/.local/bin
    ln -sf ~/src/ssh-socks-edge/bin/ssh-socks-edge ~/.local/bin/ssh-socks-edge

If `ssh-socks-edge` is not found afterwards, `~/.local/bin` is not on your `PATH`:

    echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc && exec zsh

Then pick the host you want to tunnel through:

    ssh-socks-edge --setup

It lists every `Host` alias in `~/.ssh/config`, including files pulled in with
`Include`, and leaves out wildcard patterns such as `Host *`. Type the number of the host
you want. It then asks whether the tunnel should reopen by itself whenever the
connection drops. Answer `y` to turn auto-reconnect on (see [Staying up](#staying-up)).

You only do this once per machine. The choice is saved to
`~/.config/ssh-socks-edge/config`, and every later `ssh-socks-edge` uses that host. A
first plain `ssh-socks-edge` in a terminal runs the same setup if no host is saved yet.

To switch hosts later, run `--setup` again, or name the host directly. The host does
not have to be in `~/.ssh/config`:

    ssh-socks-edge --host another-alias
    ssh-socks-edge --host user@203.0.113.5

Switching moves a running tunnel to the new host. With auto-reconnect on, launchd
supervises the new host from then on.

The config file is yours alone and is never committed. An environment variable still
overrides it for a one-off host:

    SSH_SOCKS_HOST=another-host ssh-socks-edge

Check it works:

    ssh-socks-edge --start
    ssh-socks-edge --ip        # should print the remote host's public IP, not yours
    ssh-socks-edge --stop

If you skipped auto-reconnect during setup, turn it on at any time:

    ssh-socks-edge --auto on

### Menu bar app

    xcode-select --install     # only if 'swiftc' is missing
    cd ~/src/ssh-socks-edge
    make install

`make install` builds the app, copies it to `~/Applications`, and launches it. Its icon
is a globe, crossed out while the tunnel is down. Use **Open at Login** in its menu if
you want it back after a restart.

If you run a menu bar manager such as Ice or Thaw, new items start in its hidden
section. Move `SSH SOCKS Edge` to the visible section in that app's layout settings, or
hold ⌘ and drag the icon along the menu bar.

Build the app yourself rather than passing a built `.app` around. The bundle is only
ad-hoc signed, so a copy that arrives over Slack or a download carries a quarantine flag
and macOS refuses to open it.

## Usage

    ssh-socks-edge [url ...]   Ensure the tunnel, then launch the tunneled Edge profile
    ssh-socks-edge --setup     Pick the host from ~/.ssh/config and choose auto-reconnect
    ssh-socks-edge --host [name]
                               Show or set the saved host, moving a running tunnel to it
    ssh-socks-edge --hosts     List the host aliases defined in ~/.ssh/config
    ssh-socks-edge --start     Ensure the tunnel without launching a browser
    ssh-socks-edge --status    Report tunnel state and the observed exit IP
    ssh-socks-edge --state     Report tunnel state as key=value lines, without any network call
    ssh-socks-edge --ip        Print the exit IP observed through the tunnel
    ssh-socks-edge --stop      Stop the tunnel, and auto-reconnect with it
    ssh-socks-edge --auto [on|off]
                               Show or set auto-reconnect for the tunnel
    ssh-socks-edge --keep-running [on|off]
                               Show or set login start and crash restart for the menu bar app
    ssh-socks-edge --help      Show usage

`--state` is the machine-readable form. It only inspects the local listener, so it is
cheap enough to poll and it never reaches the network:

    state=up
    pid=42311
    port=1080
    host=my-remote-host
    auto=on
    keep=on

## Staying up

Two independent switches, both backed by a per-user launchd agent in
`~/Library/LaunchAgents`. Neither needs root, and either can be set from the CLI or
from the menu bar app.

**Auto-Reconnect Tunnel** (`--auto on`) hands the tunnel to launchd. The supervised
`ssh` runs in the foreground, so when the connection dies launchd sees it exit and
opens a new one about ten seconds later. It also starts at login.

Two things make a drop detectable rather than silent. `ssh` is asked to probe the peer
every 10 seconds and to give up after 3 missed probes, so a sleeping laptop or a
changed network produces an exit instead of a listening socket that forwards nothing.
And `ExitOnForwardFailure` makes a session that cannot open the forward fail outright.
Worst case, a drop costs about 40 seconds before the tunnel is back.

`--stop` turns auto-reconnect off along with the tunnel. A supervised tunnel would
otherwise reappear within seconds and make the stop look broken. `--auto off` leaves a
running tunnel running, it only stops supervising it.

Logs are at `~/Library/Logs/ssh-socks-edge/tunnel.log`.

The agent records the path of whichever `ssh-socks-edge` turned it on, so switching it
on from the menu points it at the copy inside the app bundle. Run `--auto off` before
`make uninstall` if you ever remove the app while supervision is on.

**Keep Running** (`--keep-running on`) does the same for the menu bar app: launchd
starts it at login and restarts it if it ever crashes. Quitting from the menu is an
ordinary exit, so Quit still means quit. `make install` turns this on for you.

Turning it off removes the agent, so the app no longer starts at login. The copy
already in the menu bar keeps running until you quit it.

## Menu bar app

A small menu bar agent wraps the same CLI. It shows tunnel state as its icon, toggles
the tunnel, opens the tunneled Edge profile, reports the exit IP on request, and owns
the two switches above. Its **Host** submenu lists the aliases from `~/.ssh/config` and
works like `--host`. Picking one saves it and moves a running tunnel there.

The app cannot run the interactive `--setup`. On a new machine, either run `--setup` once
in a terminal or pick a host from the submenu.

    make install     # build, install to ~/Applications, and keep it running
    make run         # build and launch from build/ without installing
    make uninstall   # stop the agent, quit, and remove the installed copy

Supervision only works from a stable location, so turn **Keep Running** on after
`make install`, not on a `make run` build. If the app is already in the menu bar when
you switch it on, launchd takes over at the next login rather than putting a second
icon up beside the first.

The app carries no tunnel logic. Every action shells out to `ssh-socks-edge`, resolved
in this order:

1. `SSH_SOCKS_EDGE_CLI`
2. the copy inside the app bundle, refreshed by each `make app`
3. `~/.local/bin/ssh-socks-edge`, then `/usr/local/bin`, then `/opt/homebrew/bin`

Rebuild after editing `bin/ssh-socks-edge` so the bundled copy keeps up.

### SSH authentication

A GUI app has no terminal. If `ssh` needs to prompt — a key passphrase that is not in
`ssh-agent`, a password, or an unknown host key to confirm — the tunnel cannot start and
the app reports the ssh error in an alert. Use a key already loaded in `ssh-agent`, and
connect once from a terminal first so the host key is known.

The supervised tunnel is stricter: it runs under `BatchMode=yes`, because a prompt with
no terminal to answer it would hang forever instead of failing and being retried. So
auto-reconnect needs key authentication that never prompts. A passphrase-protected key
works if it is in `ssh-agent`, which on macOS is easiest with `UseKeychain yes` and
`AddKeysToAgent yes` in `~/.ssh/config`.

The tunnel also sets `ControlPath=none`, so it never joins a connection your `~/.ssh/config`
is multiplexing. If it did, it would hand the forward to the master process, exit
successfully with nothing left to wait for, and take the forward down on the way out.
The port would never start listening, and launchd would retry that forever.

## Configuration

| Variable | Default |
| --- | --- |
| `SSH_SOCKS_HOST` | host saved by `--setup` or `--host`; set it to override for one run |
| `SSH_SOCKS_CONFIG` | `~/.config/ssh-socks-edge/config` |
| `SSH_SOCKS_SSH_CONFIG` | `~/.ssh/config` — where `--setup` and `--hosts` look for hosts |
| `SSH_SOCKS_PORT` | `1080` |
| `SSH_SOCKS_EDGE_PROFILE` | `~/.local/share/ssh-socks-edge` |
| `SSH_SOCKS_EDGE_BIN` | `/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge` |
| `SSH_SOCKS_TUNNEL_WAIT` | `5` |
| `SSH_SOCKS_MENUBAR_APP` | `~/Applications/ssh-socks-edge.app` |
| `SSH_SOCKS_ALIVE_INTERVAL` | `10` — seconds between ssh keepalive probes |
| `SSH_SOCKS_ALIVE_COUNT` | `3` — missed probes before ssh gives up |

## Notes and limitations

- The SOCKS proxy binds to `127.0.0.1` only. It is not reachable from the network.
- Inside the tunneled profile, `localhost` refers to the *remote host's* loopback, so
  services running on that host are directly reachable.
- All tunneled traffic is visible to the remote host and the network it sits on. This
  is a network-location tool, not a privacy or anonymity tool.
- WebRTC in Chromium can still reveal your local IP to a page. Accepted, not mitigated.

## Tests

    ./tests/run.sh

The suite stubs `ssh`, `curl`, `launchctl`, and the Edge binary, so it needs no network,
never contacts a real host, and never bootstraps a real launchd agent. It also ignores
your local config, `~/.ssh/config`, agents and logs.

## License

MIT. See [LICENSE](LICENSE).
