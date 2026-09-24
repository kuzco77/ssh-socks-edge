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

Then name the host you want to tunnel through. Replace `my-remote-host` with your own
ssh host or `~/.ssh/config` alias:

    mkdir -p ~/.config/ssh-socks-edge
    printf 'SSH_SOCKS_HOST="${SSH_SOCKS_HOST:-my-remote-host}"\n' > ~/.config/ssh-socks-edge/config

That file is yours alone and is never committed. Use the `${VAR:-default}` form so an
environment variable can still override it for a one-off host:

    SSH_SOCKS_HOST=another-host ssh-socks-edge

Check it works:

    ssh-socks-edge --start
    ssh-socks-edge --ip        # should print the remote host's public IP, not yours
    ssh-socks-edge --stop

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
    ssh-socks-edge --start     Ensure the tunnel without launching a browser
    ssh-socks-edge --status    Report tunnel state and the observed exit IP
    ssh-socks-edge --state     Report tunnel state as key=value lines, without any network call
    ssh-socks-edge --ip        Print the exit IP observed through the tunnel
    ssh-socks-edge --stop      Stop the tunnel
    ssh-socks-edge --help      Show usage

`--state` is the machine-readable form. It only inspects the local listener, so it is
cheap enough to poll and it never reaches the network:

    state=up
    pid=42311
    port=1080
    host=my-remote-host

## Menu bar app

A small menu bar agent wraps the same CLI. It shows tunnel state as its icon, toggles
the tunnel, opens the tunneled Edge profile, reports the exit IP on request, and can
register itself as a login item.

    make install     # build and install to ~/Applications, then launch it
    make run         # build and launch from build/ without installing
    make uninstall   # quit and remove the installed copy

**Open at Login** uses `SMAppService`, so the app appears under System Settings →
General → Login Items and can be turned off from there too. Registration only works
from a stable location: turn it on after `make install`, not on a `make run` build.
Logging in starts the app, not the tunnel — the tunnel stays a deliberate action.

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

## Configuration

| Variable | Default |
| --- | --- |
| `SSH_SOCKS_HOST` | *required* — ssh host or alias to tunnel through |
| `SSH_SOCKS_CONFIG` | `~/.config/ssh-socks-edge/config` |
| `SSH_SOCKS_PORT` | `1080` |
| `SSH_SOCKS_EDGE_PROFILE` | `~/.local/share/ssh-socks-edge` |
| `SSH_SOCKS_EDGE_BIN` | `/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge` |
| `SSH_SOCKS_TUNNEL_WAIT` | `5` |

## Notes and limitations

- The SOCKS proxy binds to `127.0.0.1` only. It is not reachable from the network.
- Inside the tunneled profile, `localhost` refers to the *remote host's* loopback, so
  services running on that host are directly reachable.
- All tunneled traffic is visible to the remote host and the network it sits on. This
  is a network-location tool, not a privacy or anonymity tool.
- WebRTC in Chromium can still reveal your local IP to a page. Accepted, not mitigated.

## Tests

    ./tests/run.sh

The suite stubs `ssh`, `curl`, and the Edge binary, so it needs no network and never
contacts a real host. It also ignores your local config.

## License

MIT. See [LICENSE](LICENSE).
