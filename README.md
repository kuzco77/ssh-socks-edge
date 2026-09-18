# ssh-socks-edge

Browse as if you were sitting at a remote machine, without a screen-sharing session.

`ssh-socks-edge` opens an SSH dynamic port forward (a local SOCKS5 proxy) to any host you
can already `ssh` into, and launches a dedicated Microsoft Edge profile that routes
its traffic and DNS through it. Your normal Edge profile is untouched and can run at
the same time.

macOS. Requires `ssh`, `lsof`, and `curl`.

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
    ssh-socks-edge --status    Report tunnel state and the observed exit IP
    ssh-socks-edge --stop      Stop the tunnel
    ssh-socks-edge --help      Show usage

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
