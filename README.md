# ssh-socks-edge

Browse as if you were sitting at a remote machine, without a screen-sharing session.

`ssh-socks-edge` opens an SSH dynamic port forward (a local SOCKS5 proxy) to any host you
can already `ssh` into, and launches a dedicated Microsoft Edge profile that routes
its traffic and DNS through it. Your normal Edge profile is untouched and can run at
the same time.

macOS. Requires `ssh`, `lsof`, and `curl`. The optional menu bar app needs the Xcode
command line tools for `swiftc`.

## Install

    git clone <this-repo> ~/src/ssh-socks-edge
    ln -sf ~/src/ssh-socks-edge/bin/ssh-socks-edge ~/.local/bin/ssh-socks-edge

Then set the host you want to tunnel through, either per-invocation:

    SSH_SOCKS_HOST=my-remote-host ssh-socks-edge

or once, in an untracked local config:

    mkdir -p ~/.config/ssh-socks-edge
    printf 'SSH_SOCKS_HOST="${SSH_SOCKS_HOST:-my-remote-host}"\n' > ~/.config/ssh-socks-edge/config

Use the `${VAR:-default}` form in the config so environment variables still win.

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
the tunnel, opens the tunneled Edge profile, and reports the exit IP on request.

    make install     # build and install to ~/Applications, then launch it
    make run         # build and launch from build/ without installing
    make uninstall   # quit and remove the installed copy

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

The suite stubs `ssh` and the Edge binary, so it needs no network and never
contacts a real host. It also ignores your local config.
