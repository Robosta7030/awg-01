#!/bin/bash
# shellcheck disable=SC1090,SC2034,SC2086
# SC1090: Config file is sourced dynamically by path
# SC2034: Variables used by helper functions / exported state
# SC2086: Intentional word-splitting of option lists

#===============================================================================
# wg-headless.sh — Headless frontend for wireguard-install.sh
#
# Reads configuration from a config file (or environment variables) and drives
# wireguard-install.sh without any interactive prompts. Suitable for CI/CD,
# automation, provisioning, and headless servers.
#
# Config file format (KEY=VALUE, # comments, blank lines ignored):
#
#   command=install
#   endpoint=vpn.example.com
#   public_interface=eth0
#   wg_interface=wg0
#   server_ipv4=10.66.66.1
#   server_ipv6=fd42:42:42::1
#   client_ipv4=y
#   client_ipv6=y
#   port=51820
#   dns=cloudflare
#   route_internet=y
#   client_to_client=n
#   local_networks=192.168.1.0/24,10.0.0.0/8
#   mtu=1420
#   client=client1
#   output=/root/client1.conf
#
# Environment variables take precedence over the config file. Use the WG_
# prefix: WG_ENDPOINT, WG_PORT, WG_CLIENT, etc.
#===============================================================================

set -uo pipefail

readonly SCRIPT_NAME="wg-headless"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Location of wireguard-install.sh (overridable via WIREGUARD_INSTALL env).
readonly DEFAULT_WIREGUARD_INSTALL="${SCRIPT_DIR}/../wireguard-install/wireguard-install.sh"
WIREGUARD_INSTALL="${WIREGUARD_INSTALL:-${DEFAULT_WIREGUARD_INSTALL}}"

# Headless defaults.
CONFIG_FILE="${WG_CONFIG_FILE:-}"
DRY_RUN="${WG_DRY_RUN:-0}"
FORCE="${WG_FORCE:-0}"
VERBOSE="${WG_VERBOSE:-0}"
OUTPUT_FORMAT="${WG_OUTPUT_FORMAT:-table}"
LOG_FILE="${WG_LOG_FILE:-wireguard-install.log}"
NO_COLOR="${WG_NO_COLOR:-0}"
IDLE_TIMEOUT="${WG_IDLE_TIMEOUT:-0}"

# Command / subcommand (default: install).
COMMAND="${WG_COMMAND:-install}"
CLIENT_SUBCOMMAND="${WG_CLIENT_SUBCOMMAND:-}"

# Install options (mirror wireguard-install.sh flags).
ENDPOINT="${WG_ENDPOINT:-}"
PUBLIC_INTERFACE="${WG_PUBLIC_INTERFACE:-}"
WG_INTERFACE="${WG_WG_INTERFACE:-}"
SERVER_IPV4="${WG_SERVER_IPV4:-}"
SERVER_IPV6="${WG_SERVER_IPV6:-}"
CLIENT_IPV4="${WG_CLIENT_IPV4:-y}"
CLIENT_IPV6="${WG_CLIENT_IPV6:-y}"
PORT="${WG_PORT:-}"
PORT_RANDOM="${WG_PORT_RANDOM:-0}"
DNS="${WG_DNS:-}"
DNS_PRIMARY="${WG_DNS_PRIMARY:-}"
DNS_SECONDARY="${WG_DNS_SECONDARY:-}"
ROUTE_INTERNET="${WG_ROUTE_INTERNET:-y}"
CLIENT_TO_CLIENT="${WG_CLIENT_TO_CLIENT:-n}"
LOCAL_NETWORKS="${WG_LOCAL_NETWORKS:-}"
ALLOWED_IPS="${WG_ALLOWED_IPS:-}"
MTU="${WG_MTU:-}"
CLIENT_NAME="${WG_CLIENT_NAME:-}"
CLIENT_OUTPUT="${WG_CLIENT_OUTPUT:-}"
NO_CLIENT="${WG_NO_CLIENT:-0}"
INTERACTIVE="${WG_INTERACTIVE:-0}"

# Client add options.
CLIENT_IPV4_ADDR="${WG_CLIENT_IPV4_ADDR:-}"
CLIENT_IPV6_ADDR="${WG_CLIENT_IPV6_ADDR:-}"

# Client revoke / uninstall options.
REMOVE="${WG_REMOVE:-}"

# Output format for list / status.
FORMAT="${WG_FORMAT:-}"

# Track which variables were set by CLI flags (highest priority).
declare -A CLI_SET
cli_set() { CLI_SET["$1"]=1; }

# Colors (mirror wireguard-install.sh behavior).
if [[ -t 1 ]] || [[ ${FORCE_COLOR:-0} == "1" ]]; then
    COLOR_RESET='\033[0m'
    COLOR_RED='\033[0;31m'
    COLOR_GREEN='\033[0;32m'
    COLOR_YELLOW='\033[0;33m'
    COLOR_BLUE='\033[0;34m'
    COLOR_CYAN='\033[0;36m'
    COLOR_DIM='\033[0;90m'
    COLOR_BOLD='\033[1m'
else
    COLOR_RESET=''
    COLOR_RED=''
    COLOR_GREEN=''
    COLOR_YELLOW=''
    COLOR_BLUE=''
    COLOR_CYAN=''
    COLOR_DIM=''
    COLOR_BOLD=''
fi

if [[ $NO_COLOR == "1" ]]; then
    COLOR_RESET='' COLOR_RED='' COLOR_GREEN='' COLOR_YELLOW=''
    COLOR_BLUE='' COLOR_CYAN='' COLOR_DIM='' COLOR_BOLD=''
fi

#===============================================================================
# Logging helpers
#===============================================================================

log_info()  { [[ $OUTPUT_FORMAT == "json" ]] && return; echo -e "${COLOR_BLUE}[INFO]${COLOR_RESET} $*"; }
log_warn()  { [[ $OUTPUT_FORMAT == "json" ]] && return; echo -e "${COLOR_YELLOW}[WARN]${COLOR_RESET} $*"; }
log_error() { echo -e "${COLOR_RED}[ERROR]${COLOR_RESET} $*" >&2; }
log_fatal() { echo -e "${COLOR_RED}[ERROR]${COLOR_RESET} $*" >&2; exit 1; }
log_success(){ [[ $OUTPUT_FORMAT == "json" ]] && return; echo -e "${COLOR_GREEN}[OK]${COLOR_RESET} $*"; }
log_debug() { [[ $VERBOSE -eq 1 && $OUTPUT_FORMAT != "json" ]] && echo -e "${COLOR_DIM}[DEBUG]${COLOR_RESET} $*"; }

log_headless() {
    # Print a single log line that is safe to parse from automation.
    echo -e "${COLOR_DIM}[wg-headless]${COLOR_RESET} $*"
}

log_dry_run() {
    # Always print dry-run notices, even in json mode.
    echo -e "${COLOR_DIM}[wg-headless][dry-run]${COLOR_RESET} $*"
}

#===============================================================================
# Help
#===============================================================================

show_help() {
    cat <<EOF
${SCRIPT_NAME} — Headless frontend for wireguard-install.sh

Usage: ${SCRIPT_NAME} [options] [command]

Commands:
  install         Install and configure WireGuard (default)
  uninstall       Remove WireGuard and generated configuration
  client          Manage WireGuard clients (add | list | revoke)
  server          Show WireGuard peer status (status)
  interactive     Launch the interactive menu (ignores config)

Global options:
  --config <path>       Path to a headless config file (KEY=VALUE format)
  --dry-run             Show what would be executed without running it
  --force               Skip confirmation prompts (uninstall / revoke)
  --verbose             Show detailed command output
  --log <path>          Log file path (default: wireguard-install.log)
  --no-log              Disable file logging
  --no-color            Disable colored output
  --format <fmt>        Output format: table or json (default: table)
  --idle-timeout <sec>  Fail if no output for this many seconds (0 = disabled)
  -h, --help            Show this help

Install options (also read from config / WG_* env vars):
  --endpoint <host>            Public IP or hostname for client configs
  --public-interface <if>      Public network interface
  --wg-interface <if>          WireGuard interface name (default: wg0)
  --server-ipv4 <addr>         Server WireGuard IPv4 (default: 10.66.66.1)
  --server-ipv6 <addr>         Server WireGuard IPv6 (default: fd42:42:42::1)
  --client-ipv4 / --no-client-ipv4   Enable/disable IPv4 client addressing
  --client-ipv6 / --no-client-ipv6   Enable/disable IPv6 client addressing
  --port <num>                 WireGuard UDP port
  --port-random                Use a random port (49152-65535)
  --dns <provider>             Client DNS provider (cloudflare, quad9, ...)
  --dns-primary <addr>         Custom primary DNS resolver
  --dns-secondary <addr>       Custom secondary DNS resolver
  --route-internet / --no-route-internet   Route client internet via VPN
  --client-to-client / --no-client-to-client   Allow clients to reach each other
  --local-network <cidr>       Local network clients can reach (repeatable)
  --allowed-ips <list>         AllowedIPs for generated clients
  --mtu <size>                 WireGuard MTU (576-65535)
  --client <name>              Initial client name (default: client)
  --output <path>              Output path for the initial client config
  --no-client                  Skip initial client creation
  --interactive                Run the interactive install wizard

Client options:
  client add <name> [--ipv4 <addr>] [--ipv6 <addr>] [--output <path>]
  client list [--format <fmt>]
  client revoke <name> [--force]

Server options:
  server status [--format <fmt>]

Environment:
  Every option above is also read from a WG_ prefixed environment variable,
  e.g. WG_ENDPOINT, WG_PORT, WG_CLIENT_NAME, WG_CONFIG_FILE.
  Environment variables override the config file; command-line flags override
  both.

Examples:
  ${SCRIPT_NAME} --config /etc/wireguard/headless.conf
  ${SCRIPT_NAME} --dry-run --endpoint vpn.example.com --port 51820
  ${SCRIPT_NAME} client add alice --output /tmp/alice.conf
  WG_PORT=51820 WG_DNS=adguard ${SCRIPT_NAME}
EOF
}

#===============================================================================
# Config file parsing
#===============================================================================

# Read a KEY=VALUE config file into the corresponding WG_ variables.
# Values may be quoted with single or double quotes.
load_config() {
    local file="$1"
    [[ -f $file ]] || log_fatal "Config file not found: $file"

    local line key value
    while IFS= read -r line || [[ -n $line ]]; do
        # Strip leading/trailing whitespace.
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"

        # Skip blank lines and comments.
        [[ -z $line || $line == \#* ]] && continue

        # Must contain '='.
        [[ $line == *=* ]] || continue

        key="${line%%=*}"
        value="${line#*=}"

        # Strip surrounding quotes.
        if [[ ${#value} -ge 2 ]]; then
            if [[ ($value == \'*\' && $value == \'* ) || ($value == '\"'* && $value == *\" ) ]]; then
                value="${value:1:${#value}-2}"
            fi
        fi

        # Normalize key to uppercase, replace dashes with underscores.
        key=$(echo "$key" | tr '[:lower:]' '[:upper:]' | tr '-' '_')
        # Values are used verbatim.

        # CLIENT is a shorthand for CLIENT_NAME.
        if [[ $key == "CLIENT" ]]; then
            key=CLIENT_NAME
        fi

        # Don't override values set by CLI flags (highest priority).
        if [[ -n ${CLI_SET[$key]:-} ]]; then
            log_debug "Config key $key skipped (set via CLI)."
            continue
        fi

        # Only set known keys; ignore unknown ones gracefully.
        case "$key" in
            ENDPOINT|PUBLIC_INTERFACE|WG_INTERFACE|SERVER_IPV4|SERVER_IPV6 \
            |CLIENT_IPV4|CLIENT_IPV6|PORT|PORT_RANDOM|DNS|DNS_PRIMARY|DNS_SECONDARY \
            |ROUTE_INTERNET|CLIENT_TO_CLIENT|LOCAL_NETWORKS|ALLOWED_IPS|MTU \
            |CLIENT_NAME|CLIENT_OUTPUT|NO_CLIENT|INTERACTIVE \
            |CLIENT_IPV4_ADDR|CLIENT_IPV6_ADDR|REMOVE|FORMAT \
            |DRY_RUN|FORCE|VERBOSE|OUTPUT_FORMAT|LOG_FILE|NO_COLOR|IDLE_TIMEOUT \
            |COMMAND|CLIENT_SUBCOMMAND|CONFIG_FILE)
                # shellcheck disable=SC2163
                export "${key}=${value}"
                ;;
            *)
                log_debug "Ignoring unknown config key: $key"
                ;;
        esac
    done < "$file"
}

#===============================================================================
# Argument parsing
#===============================================================================

parse_args() {
    local cmd=""
    local client_subcmd=""
    local -a positional=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --config)
                [[ -z ${2:-} ]] && log_fatal "--config requires an argument"
                CONFIG_FILE="$2"
                cli_set CONFIG_FILE
                shift 2
                ;;
            --dry-run)
                DRY_RUN=1
                cli_set DRY_RUN
                shift
                ;;
            --force)
                FORCE=1
                cli_set FORCE
                shift
                ;;
            --verbose)
                VERBOSE=1
                cli_set VERBOSE
                shift
                ;;
            --log)
                [[ -z ${2:-} ]] && log_fatal "--log requires an argument"
                LOG_FILE="$2"
                cli_set LOG_FILE
                shift 2
                ;;
            --no-log)
                LOG_FILE=""
                cli_set LOG_FILE
                shift
                ;;
            --no-color)
                NO_COLOR=1
                cli_set NO_COLOR
                shift
                ;;
            --format)
                [[ -z ${2:-} ]] && log_fatal "--format requires an argument"
                case "$2" in
                    table|json) OUTPUT_FORMAT="$2" ;;
                    *) log_fatal "Invalid output format: $2. Use 'table' or 'json'." ;;
                esac
                cli_set OUTPUT_FORMAT
                shift 2
                ;;
            --idle-timeout)
                [[ -z ${2:-} ]] && log_fatal "--idle-timeout requires an argument"
                [[ $2 =~ ^[0-9]+$ ]] || log_fatal "Invalid idle-timeout: $2 (must be a number)"
                IDLE_TIMEOUT="$2"
                cli_set IDLE_TIMEOUT
                shift 2
                ;;
            -h|--help)
                show_help
                exit 0
                ;;
            --endpoint|--public-interface|--wg-interface|--server-ipv4|--server-ipv6 \
            |--dns-primary|--dns-secondary|--port|--dns|--allowed-ips|--mtu \
            |--client|--output|--local-network)
                local opt="$1"
                [[ -z ${2:-} ]] && log_fatal "$opt requires an argument"
                case "$opt" in
                    --endpoint) ENDPOINT="$2"; cli_set ENDPOINT ;;
                    --public-interface) PUBLIC_INTERFACE="$2"; cli_set PUBLIC_INTERFACE ;;
                    --wg-interface) WG_INTERFACE="$2"; cli_set WG_INTERFACE ;;
                    --server-ipv4) SERVER_IPV4="$2"; cli_set SERVER_IPV4 ;;
                    --server-ipv6) SERVER_IPV6="$2"; cli_set SERVER_IPV6 ;;
                    --dns-primary) DNS_PRIMARY="$2"; cli_set DNS_PRIMARY ;;
                    --dns-secondary) DNS_SECONDARY="$2"; cli_set DNS_SECONDARY ;;
                    --port) PORT="$2"; cli_set PORT ;;
                    --dns) DNS="$2"; cli_set DNS ;;
                    --allowed-ips) ALLOWED_IPS="$2"; cli_set ALLOWED_IPS ;;
                    --mtu) MTU="$2"; cli_set MTU ;;
                    --client) CLIENT_NAME="$2"; cli_set CLIENT_NAME ;;
                    --output) CLIENT_OUTPUT="$2"; cli_set CLIENT_OUTPUT ;;
                    --local-network) LOCAL_NETWORKS="${LOCAL_NETWORKS:+$LOCAL_NETWORKS,}$2"; cli_set LOCAL_NETWORKS ;;
                esac
                shift 2
                ;;
            --client-ipv4) CLIENT_IPV4=y; cli_set CLIENT_IPV4; shift ;;
            --no-client-ipv4) CLIENT_IPV4=n; cli_set CLIENT_IPV4; shift ;;
            --client-ipv6) CLIENT_IPV6=y; cli_set CLIENT_IPV6; shift ;;
            --no-client-ipv6) CLIENT_IPV6=n; cli_set CLIENT_IPV6; shift ;;
            --port-random) PORT_RANDOM=1; cli_set PORT_RANDOM; shift ;;
            --route-internet|--no-route-internet|--client-to-client|--no-client-to-client \
            |--no-client|--interactive)
                # Boolean flag; optionally consume a trailing y/n value.
                case "$1" in
                    --route-internet) ROUTE_INTERNET=y; cli_set ROUTE_INTERNET ;;
                    --no-route-internet) ROUTE_INTERNET=n; cli_set ROUTE_INTERNET ;;
                    --client-to-client) CLIENT_TO_CLIENT=y; cli_set CLIENT_TO_CLIENT ;;
                    --no-client-to-client) CLIENT_TO_CLIENT=n; cli_set CLIENT_TO_CLIENT ;;
                    --no-client) NO_CLIENT=1; cli_set NO_CLIENT ;;
                    --interactive) INTERACTIVE=1; cli_set INTERACTIVE ;;
                esac
                if [[ $# -gt 1 && ( $2 == "y" || $2 == "n" ) ]]; then
                    case "$1" in
                        --route-internet|--no-route-internet) ROUTE_INTERNET="$2"; cli_set ROUTE_INTERNET ;;
                        --client-to-client|--no-client-to-client) CLIENT_TO_CLIENT="$2"; cli_set CLIENT_TO_CLIENT ;;
                    esac
                    shift
                fi
                shift
                ;;
            install|uninstall|client|server|interactive)
                cmd="$1"; cli_set COMMAND; shift ;;
            add|list|revoke|status)
                client_subcmd="$1"; cli_set CLIENT_SUBCOMMAND; shift ;;
            --ipv4|--ipv6)
                [[ -z ${2:-} ]] && log_fatal "$1 requires an argument"
                case "$1" in
                    --ipv4) CLIENT_IPV4_ADDR="$2" ;;
                    --ipv6) CLIENT_IPV6_ADDR="$2" ;;
                esac
                shift 2
                ;;
            *)
                positional+=("$1")
                shift
                ;;
        esac
    done

    # Assign positional arguments based on command/subcommand context.
    local pi=0
    if [[ $cmd == "client" ]]; then
        case "$client_subcmd" in
            add|revoke)
                if [[ $pi -lt ${#positional[@]} && -z $CLIENT_NAME ]]; then
                    CLIENT_NAME="${positional[$pi]}"
                    cli_set CLIENT_NAME
                    ((pi++)) || true
                fi
                ;;
        esac
    fi

    COMMAND="${cmd:-$COMMAND}"
    CLIENT_SUBCOMMAND="${client_subcmd:-$CLIENT_SUBCOMMAND}"
}

#===============================================================================
# Environment variable promotion (WG_* overrides everything)
#===============================================================================

apply_env_overrides() {
    # Map of env var -> internal variable name. Only set if the env var is
    # present and non-empty.
    local -a mappings=(
        "WG_CONFIG_FILE:CONFIG_FILE"
        "WG_DRY_RUN:DRY_RUN"
        "WG_FORCE:FORCE"
        "WG_VERBOSE:VERBOSE"
        "WG_OUTPUT_FORMAT:OUTPUT_FORMAT"
        "WG_LOG_FILE:LOG_FILE"
        "WG_NO_COLOR:NO_COLOR"
        "WG_IDLE_TIMEOUT:IDLE_TIMEOUT"
        "WG_COMMAND:COMMAND"
        "WG_CLIENT_SUBCOMMAND:CLIENT_SUBCOMMAND"
        "WG_ENDPOINT:ENDPOINT"
        "WG_PUBLIC_INTERFACE:PUBLIC_INTERFACE"
        "WG_WG_INTERFACE:WG_INTERFACE"
        "WG_SERVER_IPV4:SERVER_IPV4"
        "WG_SERVER_IPV6:SERVER_IPV6"
        "WG_CLIENT_IPV4:CLIENT_IPV4"
        "WG_CLIENT_IPV6:CLIENT_IPV6"
        "WG_PORT:PORT"
        "WG_PORT_RANDOM:PORT_RANDOM"
        "WG_DNS:DNS"
        "WG_DNS_PRIMARY:DNS_PRIMARY"
        "WG_DNS_SECONDARY:DNS_SECONDARY"
        "WG_ROUTE_INTERNET:ROUTE_INTERNET"
        "WG_CLIENT_TO_CLIENT:CLIENT_TO_CLIENT"
        "WG_LOCAL_NETWORKS:LOCAL_NETWORKS"
        "WG_ALLOWED_IPS:ALLOWED_IPS"
        "WG_MTU:MTU"
        "WG_CLIENT_NAME:CLIENT_NAME"
        "WG_CLIENT_OUTPUT:CLIENT_OUTPUT"
        "WG_NO_CLIENT:NO_CLIENT"
        "WG_INTERACTIVE:INTERACTIVE"
        "WG_CLIENT_IPV4_ADDR:CLIENT_IPV4_ADDR"
        "WG_CLIENT_IPV6_ADDR:CLIENT_IPV6_ADDR"
        "WG_REMOVE:REMOVE"
        "WG_FORMAT:FORMAT"
    )

    local mapping env_var internal_var value
    for mapping in "${mappings[@]}"; do
        env_var="${mapping%%:*}"
        internal_var="${mapping##*:}"
        value="${!env_var:-}"
        if [[ -n $value ]]; then
            # Don't override values set by CLI flags (highest priority).
            if [[ -n ${CLI_SET[$internal_var]:-} ]]; then
                log_debug "Env override $internal_var skipped (set via CLI)."
                continue
            fi
            eval "${internal_var}=\${value}"
            log_debug "Env override: $internal_var=$value (from $env_var)"
        fi
    done
}

#===============================================================================
# Validation
#===============================================================================

is_valid_port() {
    local port="$1"
    [[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535))
}

is_valid_mtu() {
    local mtu="$1"
    [[ $mtu =~ ^[0-9]+$ ]] && ((mtu >= 576 && mtu <= 65535))
}

is_valid_client_name() {
    local name="$1"
    [[ $name =~ ^[a-zA-Z0-9_-]+$ ]] && [[ ${#name} -le 64 ]]
}

is_valid_interface_name() {
    local name="$1"
    [[ $name =~ ^[a-zA-Z0-9_]+$ ]] && [[ ${#name} -le 15 ]]
}

is_valid_public_interface_name() {
    local name="$1"
    [[ $name =~ ^[a-zA-Z0-9_.-]+$ && $name != "." && $name != ".." ]] && [[ ${#name} -le 15 ]]
}

is_valid_ipv4() {
    local ip="$1" octet
    [[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS='.' read -r -a octets <<<"$ip"
    for octet in "${octets[@]}"; do
        ((octet >= 0 && octet <= 255)) || return 1
    done
}

is_valid_ipv6() {
    local ip="$1"
    [[ $ip =~ ^[0-9a-fA-F:]+$ ]] && [[ $ip == *:* ]]
}

is_valid_dns() {
    local dns="$1"
    [[ -z $dns ]] && return 0
    is_valid_ipv4 "$dns" || is_valid_ipv6 "$dns"
}

is_valid_ipv4_cidr() {
    local cidr="$1" address prefix
    [[ $cidr == */* ]] || return 1
    address=${cidr%/*}
    prefix=${cidr##*/}
    is_valid_ipv4 "$address" || return 1
    [[ $prefix =~ ^(0|[1-9][0-9]?)$ ]] && ((prefix >= 1 && prefix <= 32)) || return 1
}

is_valid_ipv6_cidr() {
    local cidr="$1" prefix
    [[ $cidr == */* ]] || return 1
    prefix=${cidr##*/}
    [[ $prefix =~ ^(0|[1-9][0-9]{0,2})$ ]] && ((prefix >= 1 && prefix <= 128)) || return 1
    # Lightweight check — delegate full validation to wireguard-install.sh
    return 0
}

validate_yn() {
    local value="$1" field="$2"
    [[ $value == "y" || $value == "n" ]] || log_fatal "Invalid $field: $value (use y or n)"
}

validate_install_config() {
    validate_yn "$CLIENT_IPV4" "CLIENT_IPV4"
    validate_yn "$CLIENT_IPV6" "CLIENT_IPV6"
    validate_yn "$ROUTE_INTERNET" "ROUTE_INTERNET"
    validate_yn "$CLIENT_TO_CLIENT" "CLIENT_TO_CLIENT"

    if [[ $CLIENT_IPV4 != "y" && $CLIENT_IPV6 != "y" ]]; then
        log_fatal "At least one of CLIENT_IPV4 or CLIENT_IPV6 must be enabled."
    fi

    if [[ -n $PORT && $PORT != "random" ]]; then
        validate_port "$PORT"
    fi

    if [[ -n $SERVER_IPV4 && $CLIENT_IPV4 == "y" ]]; then
        is_valid_ipv4 "$SERVER_IPV4" || log_fatal "Invalid server WireGuard IPv4: $SERVER_IPV4"
    fi
    if [[ -n $SERVER_IPV6 && $CLIENT_IPV6 == "y" ]]; then
        is_valid_ipv6 "$SERVER_IPV6" || log_fatal "Invalid server WireGuard IPv6: $SERVER_IPV6"
    fi

    if [[ -n $ENDPOINT ]]; then
        if [[ $ENDPOINT == *:* && $ENDPOINT != \[* ]]; then
            ENDPOINT="[${ENDPOINT}]"
        fi
    fi

    if [[ -n $DNS ]]; then
        local provider
        for provider in cloudflare quad9 quad9-unfiltered google opendns adguard custom; do
            [[ $DNS == "$provider" ]] && break
        done
        if [[ $provider != "$DNS" ]]; then
            log_fatal "Unknown DNS provider: $DNS"
        fi
    fi

    if [[ -n $DNS_PRIMARY ]]; then
        is_valid_dns "$DNS_PRIMARY" || log_fatal "Invalid primary DNS resolver: $DNS_PRIMARY"
    fi
    if [[ -n $DNS_SECONDARY ]]; then
        is_valid_dns "$DNS_SECONDARY" || log_fatal "Invalid secondary DNS resolver: $DNS_SECONDARY"
    fi

    if [[ -n $MTU ]]; then
        is_valid_mtu "$MTU" || log_fatal "Invalid MTU: $MTU"
    fi

    if [[ -n $CLIENT_NAME ]]; then
        is_valid_client_name "$CLIENT_NAME" || log_fatal "Invalid client name: $CLIENT_NAME"
    fi

    if [[ -n $PUBLIC_INTERFACE ]]; then
        is_valid_public_interface_name "$PUBLIC_INTERFACE" || log_fatal "Invalid public interface name: $PUBLIC_INTERFACE"
    fi
    if [[ -n $WG_INTERFACE ]]; then
        is_valid_interface_name "$WG_INTERFACE" || log_fatal "Invalid WireGuard interface name: $WG_INTERFACE"
    fi

    # Validate local networks.
    if [[ -n $LOCAL_NETWORKS ]]; then
        local network
        IFS=',' read -r -a networks <<<"$LOCAL_NETWORKS"
        for network in "${networks[@]}"; do
            network="${network#"${network%%[![:space:]]*}"}"
            network="${network%"${network##*[![:space:]]}"}"
            if [[ $network == *.* ]]; then
                is_valid_ipv4_cidr "$network" || log_fatal "Invalid local network (IPv4 CIDR): $network"
            elif [[ $network == *:* ]]; then
                is_valid_ipv6_cidr "$network" || log_fatal "Invalid local network (IPv6 CIDR): $network"
            else
                log_fatal "Invalid local network: $network (expected a CIDR such as 192.168.1.0/24)"
            fi
        done
    fi
}

validate_client_name_arg() {
    local name="$1"
    [[ -n $name ]] || log_fatal "Client name cannot be empty."
    is_valid_client_name "$name" || log_fatal "Invalid client name: $name"
}

validate_port() {
    local port="$1"
    is_valid_port "$port" || log_fatal "Invalid port: $port. Must be a number between 1 and 65535."
}

#===============================================================================
# Dry-run / execution
#===============================================================================

# Build the argument array for wireguard-install.sh install.
build_install_args() {
    local -a args=()

    [[ $VERBOSE -eq 1 ]] && args+=(--verbose)
    [[ -n $LOG_FILE ]] && args+=(--log "$LOG_FILE")
    [[ $LOG_FILE == "" ]] && args+=(--no-log)
    [[ $NO_COLOR -eq 1 ]] && args+=(--no-color)

    if [[ $INTERACTIVE -eq 1 ]]; then
        args+=(--interactive)
    fi

    [[ -n $ENDPOINT ]] && args+=(--endpoint "$ENDPOINT")
    [[ -n $PUBLIC_INTERFACE ]] && args+=(--public-interface "$PUBLIC_INTERFACE")
    [[ -n $WG_INTERFACE ]] && args+=(--wg-interface "$WG_INTERFACE")
    [[ -n $SERVER_IPV4 ]] && args+=(--server-ipv4 "$SERVER_IPV4")
    [[ -n $SERVER_IPV6 ]] && args+=(--server-ipv6 "$SERVER_IPV6")

    if [[ $PORT_RANDOM -eq 1 ]]; then
        args+=(--port-random)
    elif [[ -n $PORT ]]; then
        args+=(--port "$PORT")
    fi

    if [[ -n $DNS ]]; then
        args+=(--dns "$DNS")
    else
        [[ -n $DNS_PRIMARY ]] && args+=(--dns-primary "$DNS_PRIMARY")
        [[ -n $DNS_SECONDARY ]] && args+=(--dns-secondary "$DNS_SECONDARY")
    fi

    [[ $CLIENT_IPV4 == "y" ]] && args+=(--client-ipv4)
    [[ $CLIENT_IPV4 == "n" ]] && args+=(--no-client-ipv4)
    [[ $CLIENT_IPV6 == "y" ]] && args+=(--client-ipv6)
    [[ $CLIENT_IPV6 == "n" ]] && args+=(--no-client-ipv6)

    [[ $ROUTE_INTERNET == "y" ]] && args+=(--route-internet)
    [[ $ROUTE_INTERNET == "n" ]] && args+=(--no-route-internet)
    [[ $CLIENT_TO_CLIENT == "y" ]] && args+=(--client-to-client)
    [[ $CLIENT_TO_CLIENT == "n" ]] && args+=(--no-client-to-client)

    if [[ -n $LOCAL_NETWORKS ]]; then
        local network
        IFS=',' read -r -a networks <<<"$LOCAL_NETWORKS"
        for network in "${networks[@]}"; do
            network="${network#"${network%%[![:space:]]*}"}"
            network="${network%"${network##*[![:space:]]}"}"
            [[ -n $network ]] && args+=(--local-network "$network")
        done
    fi

    [[ -n $ALLOWED_IPS ]] && args+=(--allowed-ips "$ALLOWED_IPS")
    [[ -n $MTU ]] && args+=(--mtu "$MTU")
    [[ -n $CLIENT_NAME ]] && args+=(--client "$CLIENT_NAME")
    [[ -n $CLIENT_OUTPUT ]] && args+=(--output "$CLIENT_OUTPUT")
    [[ $NO_CLIENT -eq 1 ]] && args+=(--no-client)

    printf '%s\n' "${args[@]}"
}

# Build the argument array for wireguard-install.sh client add.
build_client_add_args() {
    local -a args=()
    [[ $VERBOSE -eq 1 ]] && args+=(--verbose)
    [[ -n $LOG_FILE ]] && args+=(--log "$LOG_FILE")
    [[ $LOG_FILE == "" ]] && args+=(--no-log)
    [[ $NO_COLOR -eq 1 ]] && args+=(--no-color)
    [[ -n $CLIENT_IPV4_ADDR ]] && args+=(--ipv4 "$CLIENT_IPV4_ADDR")
    [[ -n $CLIENT_IPV6_ADDR ]] && args+=(--ipv6 "$CLIENT_IPV6_ADDR")
    [[ -n $CLIENT_OUTPUT ]] && args+=(--output "$CLIENT_OUTPUT")
    printf '%s\n' "${args[@]}"
}

# Build the argument array for wireguard-install.sh client revoke.
build_client_revoke_args() {
    local -a args=()
    [[ $VERBOSE -eq 1 ]] && args+=(--verbose)
    [[ -n $LOG_FILE ]] && args+=(--log "$LOG_FILE")
    [[ $LOG_FILE == "" ]] && args+=(--no-log)
    [[ $NO_COLOR -eq 1 ]] && args+=(--no-color)
    [[ $FORCE -eq 1 ]] && args+=(--force)
    printf '%s\n' "${args[@]}"
}

# Build the argument array for wireguard-install.sh client list.
build_client_list_args() {
    local -a args=()
    [[ $VERBOSE -eq 1 ]] && args+=(--verbose)
    [[ -n $LOG_FILE ]] && args+=(--log "$LOG_FILE")
    [[ $LOG_FILE == "" ]] && args+=(--no-log)
    [[ $NO_COLOR -eq 1 ]] && args+=(--no-color)
    [[ -n $FORMAT ]] && args+=(--format "$FORMAT")
    [[ -n $OUTPUT_FORMAT ]] && [[ $OUTPUT_FORMAT != "table" ]] && args+=(--format "$OUTPUT_FORMAT")
    printf '%s\n' "${args[@]}"
}

# Build the argument array for wireguard-install.sh server status.
build_server_status_args() {
    local -a args=()
    [[ $VERBOSE -eq 1 ]] && args+=(--verbose)
    [[ -n $LOG_FILE ]] && args+=(--log "$LOG_FILE")
    [[ $LOG_FILE == "" ]] && args+=(--no-log)
    [[ $NO_COLOR -eq 1 ]] && args+=(--no-color)
    [[ -n $FORMAT ]] && args+=(--format "$FORMAT")
    [[ -n $OUTPUT_FORMAT ]] && [[ $OUTPUT_FORMAT != "table" ]] && args+=(--format "$OUTPUT_FORMAT")
    printf '%s\n' "${args[@]}"
}

# Build the argument array for wireguard-install.sh uninstall.
build_uninstall_args() {
    local -a args=()
    [[ $VERBOSE -eq 1 ]] && args+=(--verbose)
    [[ -n $LOG_FILE ]] && args+=(--log "$LOG_FILE")
    [[ $LOG_FILE == "" ]] && args+=(--no-log)
    [[ $NO_COLOR -eq 1 ]] && args+=(--no-color)
    [[ $FORCE -eq 1 ]] && args+=(--force)
    printf '%s\n' "${args[@]}"
}

run_wireguard_install() {
    local desc="$1"
    shift
    log_headless "$desc"
    log_debug "Executing: $*"

    if [[ $DRY_RUN -eq 1 ]]; then
        log_dry_run "Would execute: $*"
        return 0
    fi

    if [[ $IDLE_TIMEOUT -gt 0 ]]; then
        # Run with an idle timeout so a hung install doesn't block forever.
        local output_file
        output_file=$(mktemp)
        local start_time now elapsed
        start_time=$(date +%s)
        "$@" >"$output_file" 2>&1 &
        local pid=$!
        while kill -0 "$pid" 2>/dev/null; do
            now=$(date +%s)
            elapsed=$((now - start_time))
            if [[ $elapsed -ge $IDLE_TIMEOUT ]]; then
                kill "$pid" 2>/dev/null || true
                wait "$pid" 2>/dev/null || true
                cat "$output_file" >&2 || true
                rm -f "$output_file"
                log_fatal "Command timed out after ${IDLE_TIMEOUT}s with no completion: $*"
            fi
            # Check for new output to reset the idle timer.
            if [[ -s $output_file ]]; then
                # Output present — reset start time and drain.
                cat "$output_file"
                : >"$output_file"
                start_time=$(date +%s)
            fi
            sleep 1
        done
        wait "$pid"
        local ret=$?
        cat "$output_file"
        rm -f "$output_file"
        return $ret
    else
        "$@"
    fi
}

#===============================================================================
# Idempotency checks
#===============================================================================

is_wireguard_installed() {
    [[ -e /etc/wireguard/params ]]
}

check_idempotent_install() {
    if is_wireguard_installed; then
        log_warn "WireGuard is already installed (params file exists at /etc/wireguard/params)."
        if [[ $FORCE -eq 1 ]]; then
            log_info "Forcing reinstall (--force set)."
        else
            log_info "Skipping install. Use --force to reinstall, or use 'client add' to add clients."
            return 1
        fi
    fi
    return 0
}

#===============================================================================
# Command dispatch
#===============================================================================

cmd_install() {
    validate_install_config

    if [[ $INTERACTIVE -ne 1 ]]; then
        # Non-interactive headless install: check idempotency unless forcing.
        check_idempotent_install || return 0
        export NON_INTERACTIVE_INSTALL=y
        export APPROVE_INSTALL=y
    fi

    mapfile -t install_args < <(build_install_args)

    if [[ $INTERACTIVE -eq 1 ]]; then
        run_wireguard_install "Running interactive WireGuard install" \
            "$WIREGUARD_INSTALL" install --interactive "${install_args[@]}"
    else
        run_wireguard_install "Installing WireGuard (headless)" \
            "$WIREGUARD_INSTALL" install "${install_args[@]}"
    fi
}

cmd_uninstall() {
    if [[ $FORCE -eq 1 ]]; then
        export REMOVE=y
    fi
    mapfile -t uninstall_args < <(build_uninstall_args)
    run_wireguard_install "Uninstalling WireGuard" \
        "$WIREGUARD_INSTALL" uninstall "${uninstall_args[@]}"
}

cmd_client_add() {
    local client_name="${CLIENT_NAME:-}"
    [[ -n $client_name ]] || log_fatal "Client name is required. Use --client <name> or WG_CLIENT_NAME."
    validate_client_name_arg "$client_name"

    mapfile -t add_args < <(build_client_add_args)
    run_wireguard_install "Adding WireGuard client '$client_name'" \
        "$WIREGUARD_INSTALL" client add "$client_name" "${add_args[@]}"
}

cmd_client_list() {
    mapfile -t list_args < <(build_client_list_args)
    run_wireguard_install "Listing WireGuard clients" \
        "$WIREGUARD_INSTALL" client list "${list_args[@]}"
}

cmd_client_revoke() {
    local client_name="${CLIENT_NAME:-}"
    [[ -n $client_name ]] || log_fatal "Client name is required. Use --client <name> or WG_CLIENT_NAME."
    validate_client_name_arg "$client_name"

    mapfile -t revoke_args < <(build_client_revoke_args)
    run_wireguard_install "Revoking WireGuard client '$client_name'" \
        "$WIREGUARD_INSTALL" client revoke "$client_name" "${revoke_args[@]}"
}

cmd_client() {
    case "$CLIENT_SUBCOMMAND" in
        add)    cmd_client_add ;;
        list)   cmd_client_list ;;
        revoke) cmd_client_revoke ;;
        ""|-h|--help)
            "${WIREGUARD_INSTALL}" client --help
            exit 0
            ;;
        *)
            log_fatal "Unknown client subcommand: $CLIENT_SUBCOMMAND. Use add, list, or revoke."
            ;;
    esac
}

cmd_server_status() {
    mapfile -t status_args < <(build_server_status_args)
    run_wireguard_install "Showing WireGuard peer status" \
        "$WIREGUARD_INSTALL" server status "${status_args[@]}"
}

cmd_server() {
    case "$CLIENT_SUBCOMMAND" in
        status) cmd_server_status ;;
        ""|-h|--help)
            "${WIREGUARD_INSTALL}" server --help
            exit 0
            ;;
        *)
            log_fatal "Unknown server subcommand: $CLIENT_SUBCOMMAND. Use status."
            ;;
    esac
}

cmd_interactive() {
    run_wireguard_install "Launching WireGuard interactive menu" \
        "$WIREGUARD_INSTALL" interactive
}

#===============================================================================
# Main
#===============================================================================

main() {
    # Resolve wireguard-install.sh path.
    if [[ ! -f $WIREGUARD_INSTALL ]]; then
        log_fatal "wireguard-install.sh not found at: $WIREGUARD_INSTALL
Set WIREGUARD_INSTALL to the correct path, or place wg-headless.sh alongside
wireguard-install.sh."
    fi

    parse_args "$@"

    # Load config file if specified.
    if [[ -n $CONFIG_FILE ]]; then
        load_config "$CONFIG_FILE"
    fi

    # Environment variables take precedence over config file.
    apply_env_overrides

    # Apply color / logging normalization after env overrides.
    if [[ $NO_COLOR -eq 1 ]]; then
        COLOR_RESET='' COLOR_RED='' COLOR_GREEN='' COLOR_YELLOW=''
        COLOR_BLUE='' COLOR_CYAN='' COLOR_DIM='' COLOR_BOLD=''
    fi

    case "$COMMAND" in
        install)    cmd_install ;;
        uninstall)  cmd_uninstall ;;
        client)     cmd_client ;;
        server)     cmd_server ;;
        interactive) cmd_interactive ;;
        "")
            show_help
            exit 0
            ;;
        *)
            log_fatal "Unknown command: $COMMAND. See '${SCRIPT_NAME} --help' for usage."
            ;;
    esac
}

main "$@"
