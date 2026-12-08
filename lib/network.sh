#!/usr/bin/env bash
# network.sh — Network isolation via iptables inside the VM

# shellcheck source=config.sh
source "${LIB_DIR}/config.sh"
# shellcheck source=mcp.sh
source "${LIB_DIR}/mcp.sh"

# Default allowed hosts (when allow_defaults: true)
DEFAULT_ALLOWED_HOSTS=(
    "registry.npmjs.org:443"
    "pypi.org:443"
    "files.pythonhosted.org:443"
    "github.com:443"
    "github.com:22"
    "api.github.com:443"
    "cli.github.com:443"
    "raw.githubusercontent.com:443"
    "objects.githubusercontent.com:443"
    "api.anthropic.com:443"
    "deb.nodesource.com:443"
    "go.dev:443"
    "sh.rustup.rs:443"
    "static.rust-lang.org:443"
)

# Resolve hostname to IPs on the host side (macOS or Linux)
_resolve_host() {
    local host="$1"
    if command -v host &>/dev/null; then
        host "${host}" 2>/dev/null | awk '/has address/{print $NF}' | sort -u
    elif command -v getent &>/dev/null; then
        getent ahosts "${host}" 2>/dev/null | awk '{print $1}' | sort -u
    fi
}

# Rules for network.allow_web: open outbound HTTP/HTTPS to any destination.
# Other ports stay blocked by the default deny. $2 is iptables (default) or ip6tables.
web_allow_rules() {
    local config_file="$1"
    local cmd="${2:-iptables}"
    local allow_web
    allow_web=$(parse_config "${config_file}" "network.allow_web" "false")
    [[ "${allow_web}" == "true" ]] || return 0
    echo "sudo ${cmd} -A OUTPUT -p tcp --dport 80 -j ACCEPT"
    echo "sudo ${cmd} -A OUTPUT -p tcp --dport 443 -j ACCEPT"
}

apply_network_rules() {
    local vm_name="$1"
    local runtime="$2"
    local config_file="$3"

    local allow_defaults
    allow_defaults=$(parse_config "${config_file}" "network.allow_defaults" "true")

    # Build a flat list of iptables commands — no subshells, no dynamic resolution inside VM
    local rules=()

    # DNS only to the resolvers the VM is configured with (not port 53 on any host, which
    # is an open TCP/UDP channel). If none can be read, fall back to any resolver.
    local resolvers r dns4=() dns6=()
    resolvers=$(vm_exec "${vm_name}" "${runtime}" bash -c \
        "cat /etc/resolv.conf /run/systemd/resolve/resolv.conf 2>/dev/null | awk '\$1 == \"nameserver\" {print \$2}' | sort -u" 2>/dev/null || true)
    while IFS= read -r r; do
        r="${r%%\%*}"   # drop an IPv6 zone id
        if [[ "${r}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then dns4+=("${r}")
        elif [[ "${r}" =~ ^[0-9a-fA-F:]+$ && "${r}" == *:* ]]; then dns6+=("${r}")
        fi
    done <<< "${resolvers}"
    local dns_any=0
    [[ $(( ${#dns4[@]} + ${#dns6[@]} )) -eq 0 ]] && dns_any=1

    # Base rules. The chain policy is DROP, set before the flush, so there is no moment
    # with an open network while rules are rebuilt (sessions may be running), and
    # protocols other than TCP/UDP (ICMP tunnels) are denied too.
    rules+=("sudo iptables -P OUTPUT DROP")
    rules+=("sudo iptables -F OUTPUT 2>/dev/null || true")
    rules+=("sudo iptables -A OUTPUT -o lo -j ACCEPT")
    rules+=("sudo iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT")
    if [[ "${dns_any}" == 1 ]]; then
        rules+=("sudo iptables -A OUTPUT -p udp --dport 53 -j ACCEPT")
        rules+=("sudo iptables -A OUTPUT -p tcp --dport 53 -j ACCEPT")
    fi
    for r in ${dns4[@]+"${dns4[@]}"}; do
        rules+=("sudo iptables -A OUTPUT -p udp -d ${r} --dport 53 -j ACCEPT")
        rules+=("sudo iptables -A OUTPUT -p tcp -d ${r} --dport 53 -j ACCEPT")
    done

    # IPv6 gets the same default-deny. Allowlisted hosts are resolved to IPv4 only, so
    # IPv6 is limited to loopback, DNS, ICMPv6 (neighbor discovery needs it) and host
    # services. Rules are inserted in order: these base rules, accepts, then REJECT last.
    local rules6=()
    rules6+=("sudo ip6tables -P OUTPUT DROP")
    rules6+=("sudo ip6tables -F OUTPUT")
    rules6+=("sudo ip6tables -A OUTPUT -o lo -j ACCEPT")
    rules6+=("sudo ip6tables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT")
    rules6+=("sudo ip6tables -A OUTPUT -p ipv6-icmp -j ACCEPT")
    if [[ "${dns_any}" == 1 ]]; then
        rules6+=("sudo ip6tables -A OUTPUT -p udp --dport 53 -j ACCEPT")
        rules6+=("sudo ip6tables -A OUTPUT -p tcp --dport 53 -j ACCEPT")
    fi
    for r in ${dns6[@]+"${dns6[@]}"}; do
        rules6+=("sudo ip6tables -A OUTPUT -p udp -d ${r} --dport 53 -j ACCEPT")
        rules6+=("sudo ip6tables -A OUTPUT -p tcp -d ${r} --dport 53 -j ACCEPT")
    done

    # Open web access (any host on 80/443), if enabled
    local web_rule
    while IFS= read -r web_rule; do
        [[ -n "${web_rule}" ]] && rules+=("${web_rule}")
    done <<< "$(web_allow_rules "${config_file}")"
    while IFS= read -r web_rule; do
        [[ -n "${web_rule}" ]] && rules6+=("${web_rule}")
    done <<< "$(web_allow_rules "${config_file}" ip6tables)"

    # Resolve and add default allowed hosts
    if [[ "${allow_defaults}" == "true" ]]; then
        for entry in "${DEFAULT_ALLOWED_HOSTS[@]}"; do
            local host="${entry%%:*}"
            local port="${entry##*:}"
            local ips
            ips=$(_resolve_host "${host}")
            while IFS= read -r ip; do
                [[ -z "${ip}" ]] && continue
                rules+=("sudo iptables -A OUTPUT -p tcp -d ${ip} --dport ${port} -j ACCEPT")
            done <<< "${ips}"
        done
    fi

    # Custom allowed hosts from config (+ remote MCP servers, if enabled)
    local custom_rules
    custom_rules=$(parse_network_rules "${config_file}")
    if mcp_allow_enabled "${config_file}"; then
        local project_path
        project_path=$(resolve_project_path "${config_file}")
        custom_rules+=$'\n'"$(mcp_allowed_hosts "${vm_name}" "${project_path}")"
    fi
    while IFS= read -r rule; do
        [[ -z "${rule}" ]] && continue
        local host="${rule%%:*}"
        local port="${rule##*:}"
        if [[ ! "${host}" =~ ^[A-Za-z0-9._-]+$ || "${host}" == -* || ! "${port}" =~ ^[0-9]+$ ]]; then
            log_warn "Ignoring network rule with an invalid host or port: ${rule//[^A-Za-z0-9._:-]/?}"
            continue
        fi
        local ips
        ips=$(_resolve_host "${host}")
        while IFS= read -r ip; do
            [[ "${ip}" =~ ^[0-9.]+$ ]] || continue
            rules+=("sudo iptables -A OUTPUT -p tcp -d ${ip} --dport ${port} -j ACCEPT")
        done <<< "${ips}"
    done <<< "${custom_rules}"

    # Host service forwarding: OrbStack's host.internal (IPv4 + IPv6) and the default
    # gateway as a fallback. host.internal is resolved by the VM's resolver, so that lookup
    # runs inside the rule script, after the DNS rules above are in place: when the VM has
    # just booted, the boot lockdown blocks DNS until then.
    local host_services
    host_services=$(parse_host_services "${config_file}")
    local hs_lookup_done=0 gateway=""
    while IFS= read -r port; do
        [[ -z "${port}" ]] && continue
        if [[ ! "${port}" =~ ^[0-9]+$ ]]; then
            log_warn "Ignoring host_services entry with an invalid port"
            continue
        fi
        if [[ "${hs_lookup_done}" == 0 ]]; then
            hs_lookup_done=1
            # shellcheck disable=SC2016  # expanded in the VM
            rules+=('H4=$(getent ahostsv4 host.internal 2>/dev/null | awk "NR==1 {print \$1}")')
            # shellcheck disable=SC2016
            rules+=('H6=$(getent ahostsv6 host.internal 2>/dev/null | awk "\$1 ~ /^fd/ {print \$1; exit}")')
            gateway=$(vm_exec "${vm_name}" "${runtime}" bash -c "ip route | grep default | head -1" 2>/dev/null | awk '{print $3}' || true)
            [[ "${gateway}" =~ ^[0-9.]+$ ]] || gateway=""
        fi
        rules+=("[ -z \"\$H4\" ] || sudo iptables -A OUTPUT -p tcp -d \$H4 --dport ${port} -j ACCEPT")
        rules6+=("{ [ -z \"\$H6\" ] || sudo ip6tables -A OUTPUT -p tcp -d \$H6 --dport ${port} -j ACCEPT; }")
        if [[ -n "${gateway}" ]]; then
            rules+=("sudo iptables -A OUTPUT -p tcp -d ${gateway} --dport ${port} -j ACCEPT")
        fi
    done <<< "${host_services}"

    # Default deny
    rules+=("sudo iptables -A OUTPUT -p tcp -j DROP")
    rules+=("sudo iptables -A OUTPUT -p udp -j DROP")
    # REJECT (not DROP) for IPv6, so clients that try IPv6 first fail fast and fall back
    # to IPv4 instead of hanging until a timeout
    rules6+=("sudo ip6tables -A OUTPUT -p tcp -j REJECT")
    rules6+=("sudo ip6tables -A OUTPUT -p udp -j REJECT")

    # Only skip IPv6 if the VM has no IPv6 stack at all. If it has one, ip6tables
    # failures stay visible and check_network_rules fails.
    local joined6
    joined6=$(printf '%s && ' "${rules6[@]}")
    rules+=("if [ -e /proc/net/if_inet6 ]; then ${joined6% && }; fi")

    # Join all rules with semicolons and execute as one command
    local joined
    joined=$(printf '%s; ' "${rules[@]}")
    joined+="echo 'Network rules applied.'"

    vm_exec "${vm_name}" "${runtime}" bash -c "${joined}" 2>/dev/null || {
        log_warn "Could not apply network rules (iptables may not be available)"
    }
}
