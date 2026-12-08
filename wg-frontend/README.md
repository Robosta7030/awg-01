# wg-headless — Headless frontend for wireguard-install.sh

`wg-headless.sh` is a headless (non-interactive) frontend for
[wireguard-install.sh](https://github.com/angristan/wireguard-install). It reads
configuration from a config file, environment variables, or command-line flags,
and drives `wireguard-install.sh` without any interactive prompts. Ideal for
CI/CD, automation, provisioning, and headless servers.

## Files

| File | Purpose |
|------|---------|
| `wg-headless.sh` | The headless frontend script |
| `headless.conf.example` | Example configuration file |
| `README.md` | This document |

## Usage

```bash
wg-headless.sh [options] [command]
```

### Commands

| Command | Description |
|---------|-------------|
| `install` | Install and configure WireGuard (default) |
| `uninstall` | Remove WireGuard and generated configuration |
| `client add <name>` | Add a new WireGuard client |
| `client list` | List WireGuard clients |
| `client revoke <name>` | Revoke a WireGuard client |
| `server status` | Show WireGuard peer status |
| `interactive` | Launch the interactive menu |

### Global options

| Option | Description |
|--------|-------------|
| `--config <path>` | Path to a headless config file (`KEY=VALUE` format) |
| `--dry-run` | Show what would be executed without running it |
| `--force` | Skip confirmation prompts (uninstall / revoke) |
| `--verbose` | Show detailed command output |
| `--log <path>` | Log file path (default: `wireguard-install.log`) |
| `--no-log` | Disable file logging |
| `--no-color` | Disable colored output |
| `--format <fmt>` | Output format: `table` or `json` (default: `table`) |
| `--idle-timeout <sec>` | Fail if no output for this many seconds (`0` = disabled) |
| `-h, --help` | Show help |

### Install options

All install options can be set via command-line flags, environment variables
(`WG_*` prefix), or config file. Priority: **CLI flag > env var > config file
> default**.

| Flag | Env var | Config key | Description |
|------|---------|------------|-------------|
| `--endpoint <host>` | `WG_ENDPOINT` | `endpoint` | Public IP/hostname for client configs |
| `--public-interface <if>` | `WG_PUBLIC_INTERFACE` | `public_interface` | Public network interface |
| `--wg-interface <if>` | `WG_WG_INTERFACE` | `wg_interface` | WireGuard interface name (default: `wg0`) |
| `--server-ipv4 <addr>` | `WG_SERVER_IPV4` | `server_ipv4` | Server WG IPv4 (default: `10.66.66.1`) |
| `--server-ipv6 <addr>` | `WG_SERVER_IPV6` | `server_ipv6` | Server WG IPv6 (default: `fd42:42:42::1`) |
| `--client-ipv4` / `--no-client-ipv4` | `WG_CLIENT_IPV4` | `client_ipv4` | Enable/disable IPv4 clients |
| `--client-ipv6` / `--no-client-ipv6` | `WG_CLIENT_IPV6` | `client_ipv6` | Enable/disable IPv6 clients |
| `--port <num>` | `WG_PORT` | `port` | WireGuard UDP port |
| `--port-random` | `WG_PORT_RANDOM` | `port_random` | Use random port (49152-65535) |
| `--dns <provider>` | `WG_DNS` | `dns` | DNS provider (cloudflare, quad9, ...) |
| `--dns-primary <addr>` | `WG_DNS_PRIMARY` | `dns_primary` | Custom primary DNS resolver |
| `--dns-secondary <addr>` | `WG_DNS_SECONDARY` | `dns_secondary` | Custom secondary DNS resolver |
| `--route-internet` / `--no-route-internet` | `WG_ROUTE_INTERNET` | `route_internet` | Route client internet via VPN |
| `--client-to-client` / `--no-client-to-client` | `WG_CLIENT_TO_CLIENT` | `client_to_client` | Allow clients to reach each other |
| `--local-network <cidr>` | `WG_LOCAL_NETWORKS` | `local_networks` | Local network CIDR (repeatable) |
| `--allowed-ips <list>` | `WG_ALLOWED_IPS` | `allowed_ips` | AllowedIPs for generated clients |
| `--mtu <size>` | `WG_MTU` | `mtu` | WireGuard MTU (576-65535) |
| `--client <name>` | `WG_CLIENT_NAME` | `client` / `client_name` | Initial client name (default: `client`) |
| `--output <path>` | `WG_CLIENT_OUTPUT` | `output` | Output path for client config |
| `--no-client` | `WG_NO_CLIENT` | `no_client` | Skip initial client creation |
| `--interactive` | `WG_INTERACTIVE` | `interactive` | Run interactive install wizard |

### Client options

| Flag | Env var | Config key | Description |
|------|---------|------------|-------------|
| `client add <name> --ipv4 <addr>` | `WG_CLIENT_IPV4_ADDR` | `client_ipv4_addr` | Client WG IPv4 |
| `client add <name> --ipv6 <addr>` | `WG_CLIENT_IPV6_ADDR` | `client_ipv6_addr` | Client WG IPv6 |
| `client add <name> --output <path>` | `WG_CLIENT_OUTPUT` | `client_output` | Output path for client config |
| `client revoke <name> --force` | `WG_FORCE` | `force` | Skip revocation confirmation |
| `client list --format <fmt>` | `WG_FORMAT` | `format` | Output format (table/json) |

### Server options

| Flag | Env var | Config key | Description |
|------|---------|------------|-------------|
| `server status --format <fmt>` | `WG_FORMAT` | `format` | Output format (table/json) |

### Config file format

```
# Comments start with #
key=value

command=install
endpoint=vpn.example.com
port=51820
dns=cloudflare
client=client1
```

Values are used verbatim — no quoting needed unless the value contains spaces.
Keys use underscores (`client_ipv4`), but dashes are also accepted and
converted (`client-ipv4` → `CLIENT_IPV4`).

### Examples

**Install from config file:**
```bash
wg-headless.sh --config /etc/wireguard/headless.conf
```

**Install with CLI flags:**
```bash
wg-headless.sh --endpoint vpn.example.com --port 51820 --dns adguard \
  --client alice --output /tmp/alice.conf --no-client-ipv6
```

**Install via environment variables:**
```bash
WG_ENDPOINT=vpn.example.com WG_PORT=51820 WG_DNS=adguard \
  WG_CLIENT_NAME=alice wg-headless.sh
```

**Dry-run (preview without executing):**
```bash
wg-headless.sh --dry-run --endpoint vpn.example.com --port 51820
```

**Add a client:**
```bash
wg-headless.sh client add bob --output /tmp/bob.conf
```

**List clients as JSON:**
```bash
wg-headless.sh client list --format json
```

**Revoke a client (skip confirmation):**
```bash
wg-headless.sh client revoke alice --force
```

**Uninstall WireGuard (skip confirmation):**
```bash
wg-headless.sh uninstall --force
```

## Requirements

- bash 4+
- `wireguard-install.sh` in the same directory tree, or set `WIREGUARD_INSTALL`
  to its path
- root privileges (WireGuard installation modifies system state)

## Priority

Configuration sources are checked in this order (later wins):

1. Defaults (built into the script)
2. Config file (`--config` or `WG_CONFIG_FILE`)
3. Environment variables (`WG_*` prefix)
4. Command-line flags

So a CLI flag always wins over an env var, which always wins over the config
file.