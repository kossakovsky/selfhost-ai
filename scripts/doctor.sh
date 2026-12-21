#!/bin/bash

# System diagnostics script for Selfhost AI
# Checks DNS, SSL, containers, disk space, memory, and configuration

# Source the utilities file and initialize paths
source "$(dirname "$0")/utils.sh"
init_paths

# Counters for summary
ERRORS=0
WARNINGS=0
OK=0

# Wrapper functions that also count results
count_ok() {
    print_ok "$1"
    OK=$((OK + 1))
}

count_warning() {
    print_warning "$1"
    WARNINGS=$((WARNINGS + 1))
}

count_error() {
    print_error "$1"
    ERRORS=$((ERRORS + 1))
}

# Header
log_box "Selfhost AI System Diagnostics"

# Check if .env file exists
log_subheader "Configuration"

if [[ -f "${ENV_FILE}" ]]; then
    count_ok ".env file exists"

    # Load environment variables
    load_env

    # Check required variables
    if [[ -n "${USER_DOMAIN_NAME}" ]]; then
        count_ok "USER_DOMAIN_NAME is set: ${USER_DOMAIN_NAME}"
    else
        count_error "USER_DOMAIN_NAME is not set"
    fi

    if [[ -n "${LETSENCRYPT_EMAIL}" ]]; then
        count_ok "LETSENCRYPT_EMAIL is set"
    else
        count_warning "LETSENCRYPT_EMAIL is not set (SSL certificates may not work)"
    fi

    if [[ -n "${COMPOSE_PROFILES}" ]]; then
        count_ok "Active profiles: ${COMPOSE_PROFILES}"
    else
        count_warning "No service profiles are active"
    fi

    # Renamed in 1.13: the bare 'comfyui' profile activates nothing, so the
    # old container keeps running untouched by restarts (or nothing runs at all).
    if is_profile_active "comfyui"; then
        count_error "The 'comfyui' profile was replaced by comfyui-nvidia / comfyui-amd / comfyui-cpu in 1.13 — ComfyUI is not managed by this stack until you run 'make update' and pick a hardware profile."
    fi

    # Ollama API exposure: when OLLAMA_HOSTNAME points at a real domain, the Caddy
    # bearer-token gate needs a non-empty OLLAMA_CADDY_API_TOKEN to be usable. With
    # an empty token the matcher becomes "Bearer " (trailing space); Go trims
    # trailing whitespace from header values, so no request can ever match and the
    # endpoint rejects everything with 401 (fail-closed, but non-functional).
    if [[ -n "${OLLAMA_HOSTNAME}" ]] && [[ "${OLLAMA_HOSTNAME}" != "yourdomain.com" ]] && [[ "${OLLAMA_HOSTNAME}" != *".yourdomain.com" ]]; then
        if [[ -n "${OLLAMA_CADDY_API_TOKEN}" ]]; then
            count_ok "OLLAMA_CADDY_API_TOKEN is set (Ollama API is token-protected)"
        else
            count_error "OLLAMA_HOSTNAME is set but OLLAMA_CADDY_API_TOKEN is empty — the Ollama endpoint will reject all requests (401). Run 'make update' to regenerate the token."
        fi
    fi

    # n8n-MCP refuses to start in http mode without AUTH_TOKEN or AUTH_TOKEN_FILE
    # (the entrypoint exits 1). This stack only ever sets AUTH_TOKEN, and Caddy
    # would otherwise gate on a bare "Bearer " and 401 everything.
    if is_profile_active "n8n-mcp" && [[ -z "${N8N_MCP_AUTH_TOKEN}" ]]; then
        count_error "n8n-mcp profile is active but N8N_MCP_AUTH_TOKEN is empty — the container exits on startup and the endpoint would reject all requests (401). Run 'make update' to generate the token."
    fi

    # Multi-instance Ollama: extra instances are pinned to explicit GPU IDs, but
    # instance 1 falls back to a count-based reservation, so Docker can hand it a
    # GPU already pinned to ollama2 and the two then fight over the same VRAM.
    # shellcheck disable=SC2292 # raw .env value: [ ] reads 08 as 8 like the generator, [[ ]] would fail on it as octal
    if [ "${OLLAMA_INSTANCE_COUNT:-1}" -gt 1 ] 2>/dev/null && is_profile_active "gpu-nvidia"; then
        if [[ -n "${OLLAMA_GPU_DEVICES}" ]]; then
            count_ok "OLLAMA_GPU_DEVICES is set (all ${OLLAMA_INSTANCE_COUNT} Ollama instances are GPU-pinned)"
        else
            count_warning "OLLAMA_INSTANCE_COUNT=${OLLAMA_INSTANCE_COUNT} but OLLAMA_GPU_DEVICES is empty — the first Ollama instance is not pinned and may share a GPU with ollama2. Set OLLAMA_GPU_DEVICES in .env (e.g. 0)."
        fi
    fi

    # Crawl4AI 0.9+ binds loopback only when CRAWL4AI_API_TOKEN is empty, so the
    # container looks "Up" while other containers get connection refused. A
    # healthcheck cannot catch this (localhost works either way), so check here.
    if is_profile_active "crawl4ai"; then
        if [[ -n "${CRAWL4AI_API_TOKEN}" ]]; then
            count_ok "CRAWL4AI_API_TOKEN is set (Crawl4AI listens on the Docker network)"
        else
            count_error "crawl4ai profile is active but CRAWL4AI_API_TOKEN is empty — Crawl4AI binds loopback only and other containers cannot reach it. Run 'make update' to generate the token."
        fi
    fi

    if ! AUTHELIA_PROBLEM="$(check_authelia_env)"; then
        count_error "${AUTHELIA_PROBLEM}"
    fi

else
    count_error ".env file not found at ${ENV_FILE}"
    print_info "Run 'make install' to set up the environment."
    exit 1
fi

# Check Docker
log_subheader "Docker"

if command -v docker &> /dev/null; then
    count_ok "Docker is installed"

    if docker info &> /dev/null; then
        count_ok "Docker daemon is running"
    else
        count_error "Docker daemon is not running or not accessible"
    fi
else
    count_error "Docker is not installed"
fi

if command -v docker-compose &> /dev/null || docker compose version &> /dev/null; then
    count_ok "Docker Compose is available"
else
    count_warning "Docker Compose is not available"
fi

# n8n Assistant sandbox: the runner must run under the isolation .env promises
if is_profile_active "n8n-sandbox"; then
    SANDBOX_RUNTIME="${N8N_SANDBOX_RUNNER_RUNTIME:-runc}"
    SANDBOX_PRIVILEGED="${N8N_SANDBOX_RUNNER_PRIVILEGED:-false}"
    if [[ "${SANDBOX_RUNTIME}" == "sysbox-runc" ]] && [[ "${SANDBOX_PRIVILEGED}" == "true" ]]; then
        count_error "N8N_SANDBOX_RUNNER_RUNTIME=sysbox-runc together with N8N_SANDBOX_RUNNER_PRIVILEGED=true - Sysbox rejects privileged containers. Run 'make update' to let the installer rewrite both values."
    fi
    if ! docker info &> /dev/null; then
        count_warning "Docker is not accessible, so the n8n sandbox runner isolation could not be checked."
    else
        if [[ "${SANDBOX_RUNTIME}" == "sysbox-runc" ]]; then
            if ! { docker info --format '{{json .Runtimes}}' 2>/dev/null || true; } | grep -q '"sysbox-runc"'; then
                count_error "N8N_SANDBOX_RUNNER_RUNTIME=sysbox-runc but Docker has no sysbox-runc runtime - sandbox-runner-1 cannot start. Run 'sudo bash scripts/setup_sysbox.sh', then 'make restart'."
            elif command -v systemctl &> /dev/null && ! systemctl is-active --quiet sysbox 2>/dev/null; then
                count_error "The sysbox service is not running - sandbox-runner-1 cannot start (systemctl status sysbox)."
            fi
        fi
        if ! docker inspect sandbox-runner-1 &> /dev/null; then
            count_warning "The sandbox-runner-1 container does not exist, so its isolation could not be checked. Run 'make restart'."
        else
            RUNNER_STATE="$(docker inspect sandbox-runner-1 --format '{{.HostConfig.Runtime}} {{.HostConfig.Privileged}} {{.State.Status}}' 2>/dev/null)"
            case "${RUNNER_STATE}" in
                "sysbox-runc false running") count_ok "n8n sandbox runner is running, isolated with sysbox-runc" ;;
                *" true running") count_warning "n8n sandbox runner runs PRIVILEGED (root-equivalent on this host). Install Sysbox with 'sudo bash scripts/setup_sysbox.sh', then 'make update'." ;;
                *" running") count_error "n8n sandbox runner is neither sysbox-isolated nor privileged (${RUNNER_STATE}) - Docker-in-Docker cannot work. Run 'make update'." ;;
                *) count_error "n8n sandbox runner is not running (${RUNNER_STATE##* }) - see 'docker logs sandbox-runner-1'." ;;
            esac
        fi
    fi
fi

# OpenClaw: openclaw-init reports failures only in its log (see utils.sh)
if is_profile_active "openclaw" && docker inspect openclaw-init &> /dev/null; then
    if openclaw_init_failed; then
        count_error "openclaw-init failed - OpenClaw login through Caddy alone is not active (password login or unconfigured). See 'make logs s=openclaw-init'."
    else
        count_ok "openclaw-init applied the OpenClaw gateway settings"
    fi
fi

# Check disk space
log_subheader "Disk Space"

DISK_USAGE=$(df -h / | awk 'NR==2 {print $5}' | tr -d '%' || true)
DISK_AVAIL=$(df -h / | awk 'NR==2 {print $4}' || true)

# shellcheck disable=SC2292 # [ ] fails on an empty value and falls through to the error; [[ ]] would read it as 0 (OK)
if [ "${DISK_USAGE}" -lt 80 ]; then
    count_ok "Disk usage: ${DISK_USAGE}% (${DISK_AVAIL} available)"
elif [ "${DISK_USAGE}" -lt 90 ]; then
    count_warning "Disk usage: ${DISK_USAGE}% (${DISK_AVAIL} available) - Consider freeing space"
else
    count_error "Disk usage: ${DISK_USAGE}% (${DISK_AVAIL} available) - Critical!"
fi

# Check Docker disk usage
DOCKER_DISK=$(docker system df --format '{{.Size}}' 2>/dev/null | head -1 || true)
if [[ -n "${DOCKER_DISK}" ]]; then
    print_info "Docker using: ${DOCKER_DISK}"
fi

# Check memory
log_subheader "Memory"

if command -v free &> /dev/null; then
    MEM_TOTAL=$(free -h | awk '/^Mem:/ {print $2}' || true)
    MEM_USED=$(free -h | awk '/^Mem:/ {print $3}' || true)
    MEM_AVAIL=$(free -h | awk '/^Mem:/ {print $7}' || true)
    MEM_PERCENT=$(free | awk '/^Mem:/ {printf("%.0f", $3/$2 * 100)}' || true)

    # shellcheck disable=SC2292 # [ ] fails on an empty value and falls through to the error; [[ ]] would read it as 0 (OK)
    if [ "${MEM_PERCENT}" -lt 80 ]; then
        count_ok "Memory usage: ${MEM_PERCENT}% (${MEM_AVAIL} available of ${MEM_TOTAL})"
    elif [ "${MEM_PERCENT}" -lt 90 ]; then
        count_warning "Memory usage: ${MEM_PERCENT}% (${MEM_AVAIL} available)"
    else
        count_error "Memory usage: ${MEM_PERCENT}% - High memory pressure!"
    fi
else
    print_info "Memory info not available (free command not found)"
fi

# Check containers
log_subheader "Containers"

RUNNING=$(docker ps -q 2>/dev/null | wc -l || true)
TOTAL=$(docker ps -aq 2>/dev/null | wc -l || true)

print_info "${RUNNING} of ${TOTAL} containers running"

# Check for containers with high restart counts
HIGH_RESTARTS=0
while read -r line; do
    if [[ -n "${line}" ]]; then
        name=$(echo "${line}" | cut -d'|' -f1)
        restarts=$(echo "${line}" | cut -d'|' -f2)
        if [[ "${restarts}" -gt 3 ]]; then
            count_warning "${name} has restarted ${restarts} times"
            HIGH_RESTARTS=$((HIGH_RESTARTS + 1))
        fi
    fi
done < <(docker ps --format '{{.Names}}|{{.Status}}' 2>/dev/null | while read -r container; do
    name=$(echo "${container}" | cut -d'|' -f1)
    restarts=$(docker inspect --format '{{.RestartCount}}' "${name}" 2>/dev/null || echo "0")
    echo "${name}|${restarts}"
done || true)

if [[ "${HIGH_RESTARTS}" -eq 0 ]]; then
    count_ok "No containers with excessive restarts"
fi

# Check unhealthy containers
UNHEALTHY=$(docker ps --filter "health=unhealthy" --format '{{.Names}}' 2>/dev/null)
if [[ -n "${UNHEALTHY}" ]]; then
    for container in ${UNHEALTHY}; do
        count_error "Container ${container} is unhealthy"
    done
else
    count_ok "No unhealthy containers"
fi

# Open WebUI storage backend (issue #105)
# Two things can silently put a Postgres-configured instance back on SQLite,
# which looks like total data loss to the user: a missing 'openwebui' database,
# or a compose invocation that forgot docker-compose.open-webui-postgres.yml.
# The second check inspects the running container, not just .env.
if is_profile_active "open-webui" && [[ "${OPEN_WEBUI_DATABASE:-sqlite}" == "postgres" ]]; then
    # Probe reachability first, otherwise a stopped postgres, an unreachable
    # daemon or a permissions problem all get reported as "database missing",
    # sending the user to 'make update', which cannot fix any of them.
    if ! docker exec postgres pg_isready -U postgres >/dev/null 2>&1; then
        count_error "Cannot reach the postgres container to verify the 'openwebui' database. Check: docker compose -p localai logs postgres"
    elif { docker exec postgres psql -U postgres -tAc \
        "SELECT 1 FROM pg_database WHERE datname='openwebui'" 2>/dev/null || true; } | grep -q 1; then
        count_ok "Open WebUI database 'openwebui' exists"
    else
        count_error "OPEN_WEBUI_DATABASE=postgres but the 'openwebui' database is missing - run 'make update' to create it"
    fi

    # Same care as above: a container that was never created makes 'docker
    # inspect' fail, which must not be reported as "it is on SQLite".
    if ! docker inspect open-webui >/dev/null 2>&1; then
        count_warning "The open-webui container does not exist, so its storage backend could not be checked. Start the stack with 'make start'."
    elif { docker inspect open-webui --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null || true; } \
        | grep -q '^DATABASE_URL=postgresql://'; then
        count_ok "Open WebUI is running against PostgreSQL"
    else
        count_error "OPEN_WEBUI_DATABASE=postgres but the running open-webui container has no PostgreSQL DATABASE_URL - it is on SQLite and will look empty. Run 'make restart'."
    fi
fi

# Check DNS resolution
log_subheader "DNS Resolution"

check_dns() {
    local hostname="$1"
    local varname="$2"

    if [[ -z "${hostname}" ]]; then
        count_warning "${varname} is not set"
        return
    fi
    if [[ "${hostname}" == "yourdomain.com" ]] || [[ "${hostname}" == *".yourdomain.com" ]]; then
        count_warning "${varname} still uses the yourdomain.com placeholder (${hostname})"
        return
    fi

    if host "${hostname}" &> /dev/null; then
        count_ok "${varname} (${hostname}) resolves"
    else
        count_error "${varname} (${hostname}) does not resolve"
    fi
}

# "profile HOSTNAME_VAR" for every profile-gated Caddy site block (Welcome is
# checked unconditionally below). Add new services here too.
DNS_PROFILE_HOSTNAMES=(
    "appsmith APPSMITH_HOSTNAME"
    "authelia AUTHELIA_HOSTNAME"
    "comfyui-amd COMFYUI_HOSTNAME"
    "comfyui-cpu COMFYUI_HOSTNAME"
    "comfyui-nvidia COMFYUI_HOSTNAME"
    "cpu OLLAMA_HOSTNAME"
    "databasus DATABASUS_HOSTNAME"
    "dify DIFY_HOSTNAME"
    "docling DOCLING_HOSTNAME"
    "flowise FLOWISE_HOSTNAME"
    "gpu-amd OLLAMA_HOSTNAME"
    "gpu-nvidia OLLAMA_HOSTNAME"
    "invokeai-amd INVOKEAI_HOSTNAME"
    "invokeai-cpu INVOKEAI_HOSTNAME"
    "invokeai-nvidia INVOKEAI_HOSTNAME"
    "keelflow KEELFLOW_HOSTNAME"
    "langfuse LANGFUSE_HOSTNAME"
    "letta LETTA_HOSTNAME"
    "libretranslate LT_HOSTNAME"
    "lightrag LIGHTRAG_HOSTNAME"
    "monitoring GRAFANA_HOSTNAME"
    "monitoring PROMETHEUS_HOSTNAME"
    "n8n N8N_HOSTNAME"
    "n8n-mcp N8N_MCP_HOSTNAME"
    "neo4j NEO4J_HOSTNAME"
    "nocodb NOCODB_HOSTNAME"
    "open-webui WEBUI_HOSTNAME"
    "openclaw OPENCLAW_HOSTNAME"
    "paddleocr PADDLEOCR_HOSTNAME"
    "portainer PORTAINER_HOSTNAME"
    "postiz POSTIZ_HOSTNAME"
    "postiz TEMPORAL_UI_HOSTNAME"
    "qdrant QDRANT_HOSTNAME"
    "ragapp RAGAPP_HOSTNAME"
    "ragflow RAGFLOW_HOSTNAME"
    "searxng SEARXNG_HOSTNAME"
    "supabase SUPABASE_HOSTNAME"
    "uptime-kuma UPTIME_KUMA_HOSTNAME"
    "waha WAHA_HOSTNAME"
    "weaviate WEAVIATE_HOSTNAME"
)

# Only check if we have a real domain
if ! command -v host &> /dev/null; then
    count_warning "'host' command not found (apt install bind9-host) - DNS checks skipped"
elif [[ -n "${USER_DOMAIN_NAME}" ]] && [[ "${USER_DOMAIN_NAME}" != "yourdomain.com" ]]; then
    # shellcheck disable=SC2154 # WELCOME_HOSTNAME comes from .env (load_env)
    check_dns "${WELCOME_HOSTNAME}" "WELCOME_HOSTNAME"
    for entry in "${DNS_PROFILE_HOSTNAMES[@]}"; do
        read -r profile varname <<< "${entry}"
        is_profile_active "${profile}" && check_dns "${!varname}" "${varname}"
    done
else
    print_info "Skipping DNS checks (no domain configured)"
fi

# Check SSL (Caddy)
log_subheader "SSL/Caddy"

if { docker ps --format '{{.Names}}' 2>/dev/null || true; } | grep -q "caddy"; then
    count_ok "Caddy container is running"

    # Check if Caddy can reach the config
    if docker exec caddy caddy validate --config /etc/caddy/Caddyfile &> /dev/null; then
        count_ok "Caddyfile is valid"
    else
        count_warning "Caddyfile validation failed (may be fine if using default)"
    fi

    # n8n's /metrics leaks workflow names/IDs and must stay internal (issue #132).
    # --resolve asks the local Caddy, bypassing DNS: 200 means exposed, the
    # Caddyfile block answers 404, anything else is inconclusive.
    if is_profile_active "n8n" && [[ -n "${N8N_HOSTNAME}" ]] && [[ "${N8N_HOSTNAME}" != *"yourdomain.com" ]]; then
        METRICS_CODE=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 \
            --resolve "${N8N_HOSTNAME}:443:127.0.0.1" "https://${N8N_HOSTNAME}/metrics")
        case "${METRICS_CODE}" in
            200) count_error "n8n /metrics is served by Caddy on ${N8N_HOSTNAME} (leaks workflow names/IDs). Update the Caddyfile and run 'make restart'." ;;
            404) count_ok "n8n /metrics is blocked by Caddy on ${N8N_HOSTNAME}" ;;
            000)
                # A tunnel route straight to n8n:5678 means Caddy never gets a
                # certificate for this host; the tunnel check below covers it.
                if is_profile_active "cloudflare-tunnel"; then
                    print_info "Caddy has no TLS for ${N8N_HOSTNAME} (expected if the tunnel routes n8n directly) - checking via the tunnel"
                else
                    count_warning "No TLS response from Caddy for ${N8N_HOSTNAME} (certificate not issued yet?) - n8n /metrics exposure not checked"
                fi ;;
            *)   count_warning "n8n /metrics returned HTTP ${METRICS_CODE:-none} via Caddy (expected 404) - is n8n up and the Caddyfile current?" ;;
        esac
        # The documented tunnel route (http://n8n:5678) skips Caddy, so ask
        # through the public hostname too. A Cloudflare challenge is not a block:
        # a browser that passes it still gets the metrics.
        if is_profile_active "cloudflare-tunnel"; then
            METRICS_RESP=$(curl -s -o /dev/null -D - --max-time 10 \
                -w '\n%{http_code} %{redirect_url}' "https://${N8N_HOSTNAME}/metrics")
            read -r METRICS_CODE METRICS_REDIRECT <<< "${METRICS_RESP##*$'\n'}"
            if grep -qi '^cf-mitigated: *challenge' <<< "${METRICS_RESP}"; then
                count_warning "Cloudflare challenged the request to ${N8N_HOSTNAME}/metrics - a browser that passes it may still see the metrics. Add the WAF Block rule from cloudflare-instructions.md."
            else
                case "${METRICS_CODE}" in
                    200) count_error "n8n /metrics is public via Cloudflare Tunnel on ${N8N_HOSTNAME}. Add the WAF rule from cloudflare-instructions.md." ;;
                    401|403|404) count_ok "n8n /metrics is not public on ${N8N_HOSTNAME} (HTTP ${METRICS_CODE})" ;;
                    3??) if [[ "${METRICS_REDIRECT}" == https://*.cloudflareaccess.com/* ]]; then
                             count_ok "n8n /metrics on ${N8N_HOSTNAME} is behind Cloudflare Access"
                         else
                             count_warning "https://${N8N_HOSTNAME}/metrics redirects to ${METRICS_REDIRECT:-nowhere} - exposure via Cloudflare Tunnel not confirmed"
                         fi ;;
                    *)   count_warning "https://${N8N_HOSTNAME}/metrics returned HTTP ${METRICS_CODE:-none} (expected 403/404) - exposure via Cloudflare Tunnel not confirmed" ;;
                esac
            fi
        fi
    fi

    # Ask for every protected host without a session: only a redirect to the
    # Authelia portal proves that 2FA is in front of it. Basic auth answers
    # first, so its credentials are sent too (on stdin, not in the process list).
    if is_profile_active "authelia" && [[ -n "${AUTHELIA_HOSTNAME}" ]] && [[ "${AUTHELIA_HOSTNAME}" != *"yourdomain.com" ]]; then
        # check_2fa HOST NAME "route" [curl options]
        check_2fa() {
            local host="$1" toggle="$2_2FA" user="$2_USERNAME" password="$2_PASSWORD" via="$3" code redirect
            shift 3
            read -r code redirect <<< "$(printf 'user = "%s:%s"\n' "${!user}" "${!password}" \
                | curl -s -K - -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 10 "$@" "https://${host}/" || true)"
            case "${code} ${redirect}" in
                30?" https://${AUTHELIA_HOSTNAME,,}/"*) count_ok "${host} asks for 2FA (${via})" ;;
                30?" https://"*".cloudflareaccess.com/"*) count_ok "${host} is behind Cloudflare Access (${via})" ;;
                "000 "*) count_warning "No answer from ${host} (${via}) - 2FA not checked" ;;
                5??" "*) count_error "${host} answers HTTP ${code} (${via}) - is Authelia running? See 'make logs s=authelia'" ;;
                *)
                    if [[ "${code}" == "401" && -n "${!user}" ]]; then
                        count_warning "${host} rejected the basic auth credentials from .env (${via}) - 2FA not checked"
                    elif [[ "${code}" == "403" && "${via}" == "public address" ]]; then
                        count_warning "${host} answers HTTP 403 (${via}), possibly a Cloudflare rule - 2FA not checked"
                    else
                        count_error "${host} is NOT behind 2FA although ${toggle}=true (HTTP ${code:-none}, ${via})"
                    fi
                    ;;
            esac
        }
        AUTHELIA_PROTECTED=0
        for entry in "${AUTHELIA_SERVICES[@]}"; do
            IFS='|' read -r name profile _ _ <<< "${entry}"
            toggle="${name}_2FA"
            hostvar="${name}_HOSTNAME"
            [[ "${!toggle}" == "true" ]] || continue
            [[ -z "${profile}" ]] || is_profile_active "${profile}" || continue
            AUTHELIA_PROTECTED=$((AUTHELIA_PROTECTED + 1))
            check_2fa "${!hostvar}" "${name}" "via Caddy" -k --resolve "${!hostvar}:443:127.0.0.1"
            # A tunnel route straight to the container skips Caddy and the gate. No -k
            # here: the request carries the basic auth credentials over the internet.
            is_profile_active "cloudflare-tunnel" && check_2fa "${!hostvar}" "${name}" "public address"
        done
        if [[ "${AUTHELIA_PROTECTED}" -eq 0 ]]; then
            count_warning "Authelia is enabled but protects no service. Set <SERVICE>_2FA=true in .env and run 'make restart'."
        fi
    fi
else
    count_warning "Caddy container is not running"
fi

# Check exposed host ports
# Docker publishes ports in the nat table, BEFORE ufw's INPUT chain, so a
# 0.0.0.0 bind is reachable from the internet even with 'ufw default deny
# incoming'. Everything in this stack is meant to be reached through Caddy.
log_subheader "Exposed Ports"

if is_profile_active "supabase"; then
    GW_NAME=$(docker ps --filter 'name=^supabase-envoy$' --filter 'name=^supabase-kong$' \
                        --format '{{.Names}}' 2>/dev/null)
    GW_PORTS=$(docker ps --filter 'name=^supabase-envoy$' --filter 'name=^supabase-kong$' \
                         --format '{{.Ports}}' 2>/dev/null)
    if [[ -z "${GW_NAME}" ]]; then
        count_warning "Supabase API gateway container not found (expected supabase-envoy)"
    elif [[ -z "${GW_PORTS}" ]]; then
        # Running with no published ports at all is the most locked-down setup,
        # not a problem - do not report it as one.
        count_ok "Supabase API gateway publishes no host ports"
    elif echo "${GW_PORTS}" | grep -Eq '(^|, )(0\.0\.0\.0|:::|\[::\]):'; then
        count_warning "Supabase API gateway publishes on all interfaces (${GW_PORTS}). Set API_GW_HTTP_PORT=127.0.0.1:8000 in .env and run 'make restart'."
    else
        count_ok "Supabase API gateway is not exposed on all interfaces"
    fi
fi

# Every other running container, e.g. the Supabase pooler or Dify's nginx. Caddy's 80/443 (and
# 7687 with neo4j) are intended; with supabase active the gateway has its own check.
CADDY_PORTS=" 80 443 "
is_profile_active "neo4j" && CADDY_PORTS+="7687 "
SKIP_CONTAINERS=" "
is_profile_active "supabase" && SKIP_CONTAINERS+="supabase-envoy supabase-kong "
ALL_INTERFACES_RE='^(0\.0\.0\.0|::|\[::\]):([0-9-]+)->'
EXPOSED_FOUND=0
if ! CONTAINER_PORTS=$(docker ps --format '{{.Names}}'$'\t''{{.Ports}}' 2>/dev/null); then
    count_warning "Could not list containers - exposed ports not checked"
    EXPOSED_FOUND=1  # suppresses the OK line below
fi
while IFS=$'\t' read -r name ports; do
    if [[ -z "${name}" || "${SKIP_CONTAINERS}" == *" ${name} "* ]]; then
        continue
    fi
    exposed=()
    IFS=', ' read -ra mappings <<< "${ports}"
    for mapping in "${mappings[@]}"; do
        [[ "${mapping}" =~ ${ALL_INTERFACES_RE} ]] || continue
        host_port="${BASH_REMATCH[2]}"
        if [[ "${name}" == "caddy" && "${CADDY_PORTS}" == *" ${host_port} "* ]]; then
            continue
        fi
        exposed+=("${host_port}")
    done
    if [[ ${#exposed[@]} -gt 0 ]]; then
        EXPOSED_FOUND=1
        # IPv4 and IPv6 list the same port twice
        exposed_list=$(printf '%s\n' "${exposed[@]}" | sort -u | paste -sd, - || true)
        count_warning "${name} publishes port(s) ${exposed_list} on all interfaces - reachable from the internet despite ufw. See docs/security.md"
    fi
done <<< "${CONTAINER_PORTS}"
if [[ "${EXPOSED_FOUND}" -eq 0 ]]; then
    count_ok "No container publishes ports on all interfaces besides Caddy"
fi

# Check key services
log_subheader "Key Services"

check_service() {
    local container="$1"
    local port="$2"
    # Profile that enables the container, when it differs from the container name
    local profile="${3:-${container}}"

    if { docker ps --format '{{.Names}}' 2>/dev/null || true; } | grep -q "^${container}$"; then
        count_ok "${container} is running"
    else
        if is_profile_active "${profile}" || [[ "${container}" == "postgres" ]] || [[ "${container}" == "redis" ]] || [[ "${container}" == "caddy" ]]; then
            count_error "${container} is not running (but expected)"
        fi
    fi
}

check_service "postgres" "5432"
check_service "redis" "6379"
check_service "caddy" "80"
check_service "authelia" "9091"

if is_profile_active "n8n"; then
    check_service "n8n" "5678"
    # A running worker above N8N_WORKER_COUNT still takes queue jobs. Either the
    # compose file is stale ('make restart' does not regenerate it after a .env
    # change) or the worker is an orphan the generator's cleanup could not remove.
    if [[ "${N8N_WORKER_COUNT:-1}" =~ ^[1-9][0-9]*$ ]]; then
        for name in $(docker ps --filter "label=com.docker.compose.project=localai" --format '{{.Names}}' 2>/dev/null | grep -E '^n8n-worker-[0-9]+$' || true); do
            # shellcheck disable=SC2292 # [ ] reads a suffix like 08 as 8; [[ ]] would fail on it as octal
            if [ "${name##*-}" -gt "${N8N_WORKER_COUNT:-1}" ]; then
                count_warning "${name} is running but N8N_WORKER_COUNT=${N8N_WORKER_COUNT:-1} - it still processes queue jobs. Run 'bash scripts/generate_n8n_workers.sh'."
            fi
        done
    fi
fi

# Extra Ollama instances. Not via check_service: that helper assumes the
# container name matches the profile name, which is false for Ollama.
# Scans up to the supported maximum, not just the configured count, so that
# surplus instances are reported too: 'make restart' does not regenerate the
# compose file, so lowering OLLAMA_INSTANCE_COUNT by hand and restarting leaves
# the extra containers running and holding GPUs.
# Clamped so the count quoted in the messages below is the number of instances
# that actually exist. The generator caps at OLLAMA_MAX_INSTANCES in memory and
# never writes the capped value back, so .env can still say 99.
OLLAMA_DOCTOR_COUNT="$(normalized_ollama_instance_count)"
# Gated on an Ollama profile: a leftover OLLAMA_INSTANCE_COUNT after deselecting
# Ollama must not produce hard errors for containers that should not exist.
if is_profile_active "gpu-nvidia" || is_profile_active "gpu-amd" || is_profile_active "cpu"; then
for (( i = 2; i <= OLLAMA_MAX_INSTANCES; i++ )); do
    if { docker ps --format '{{.Names}}' 2>/dev/null || true; } | grep -q "^ollama${i}$"; then
        if [[ "${i}" -le "${OLLAMA_DOCTOR_COUNT}" ]]; then
            count_ok "ollama${i} is running"
        else
            count_warning "ollama${i} is running but OLLAMA_INSTANCE_COUNT=${OLLAMA_DOCTOR_COUNT} - it is holding a GPU it should not. Run 'bash scripts/generate_ollama_instances.sh' then 'make restart'."
        fi
    elif [[ "${i}" -le "${OLLAMA_DOCTOR_COUNT}" ]]; then
        count_error "ollama${i} is not running (OLLAMA_INSTANCE_COUNT=${OLLAMA_DOCTOR_COUNT})"
    fi
done
fi

if is_profile_active "monitoring"; then
    check_service "grafana" "3000" "monitoring"
    check_service "prometheus" "9090" "monitoring"
fi

# n8n metrics reach Prometheus only through the generated targets file. A missing
# or outdated file is otherwise invisible: the job simply has no targets.
if is_profile_active "monitoring" && is_profile_active "n8n"; then
    N8N_TARGETS_FILE="${PROJECT_ROOT}/prometheus/targets/n8n.json"
    WORKER_COUNT="${N8N_WORKER_COUNT:-1}"
    if ! [[ "${WORKER_COUNT}" =~ ^[1-9][0-9]*$ ]]; then
        count_error "N8N_WORKER_COUNT='${WORKER_COUNT}' in .env is not a positive integer - worker generation fails with this value."
    elif [[ ! -f "${N8N_TARGETS_FILE}" ]]; then
        count_error "Prometheus n8n targets file is missing - n8n metrics are not collected. Run 'bash scripts/generate_n8n_workers.sh'."
    else
        TARGET_COUNT="$(grep -o 'n8n-worker-[0-9]*:5678' "${N8N_TARGETS_FILE}" | wc -l | tr -d ' ' || true)"
        if [[ "${TARGET_COUNT}" -ne "${WORKER_COUNT}" ]]; then
            count_warning "Prometheus n8n targets file lists ${TARGET_COUNT} worker(s) but N8N_WORKER_COUNT=${WORKER_COUNT}. Run 'bash scripts/generate_n8n_workers.sh'."
        else
            count_ok "Prometheus n8n targets match N8N_WORKER_COUNT=${WORKER_COUNT}"
        fi
    fi
fi

# A recording rule that fails to load stops Prometheus (visible); one that evaluates
# with errors only shows in its /rules page while the dependent alerts stay silent.
if is_profile_active "monitoring" && { docker ps --format '{{.Names}}' 2>/dev/null || true; } | grep -q "^prometheus$"; then
    RULES_JSON="$(docker exec prometheus wget -qO- http://localhost:9090/api/v1/rules 2>/dev/null || true)"
    if ! echo "${RULES_JSON}" | grep -q '"name":"n8n-workflows"'; then
        count_error "Prometheus did not load the n8n-workflows rule group from prometheus/rules/. Check 'make logs s=prometheus'."
    elif echo "${RULES_JSON}" | grep -q '"health":"err"'; then
        count_error "A Prometheus recording rule is failing - the n8n stalled alerts cannot work. See Status > Rules in Prometheus."
    else
        count_ok "Prometheus n8n-workflows recording rules are healthy"
    fi
fi

# Summary
log_box "Summary"
echo ""
echo -e "  ${GREEN}OK:${NC}       ${BOLD}${OK}${NC}"
echo -e "  ${YELLOW}Warnings:${NC} ${BOLD}${WARNINGS}${NC}"
echo -e "  ${RED}Errors:${NC}   ${BOLD}${ERRORS}${NC}"
echo ""

if [[ "${ERRORS}" -gt 0 ]]; then
    echo -e "  ${BG_RED}${WHITE} ISSUES FOUND ${NC}"
    echo -e "  ${RED}Please review the errors above and take action.${NC}"
    exit 1
elif [[ "${WARNINGS}" -gt 0 ]]; then
    echo -e "  ${BG_YELLOW}${WHITE} MOSTLY HEALTHY ${NC}"
    echo -e "  ${YELLOW}System is functional with some warnings.${NC}"
    exit 0
else
    echo -e "  ${BG_GREEN}${WHITE} HEALTHY ${NC}"
    echo -e "  ${GREEN}All checks passed successfully!${NC}"
    exit 0
fi
