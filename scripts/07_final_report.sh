#!/bin/bash
# =============================================================================
# 07_final_report.sh - Post-installation summary and credentials display
# =============================================================================
# Generates and displays the final installation report after all services
# are running.
#
# Actions:
#   - Generates welcome page data (via generate_welcome_page.sh)
#   - Displays Welcome Page URL and credentials
#   - Shows next steps for configuring individual services
#   - Provides guidance for first-run setup of n8n, Portainer, Flowise, etc.
#
# The Welcome Page serves as a central dashboard with all service credentials
# and access URLs, protected by basic auth.
#
# Usage: bash scripts/07_final_report.sh
# =============================================================================

# shellcheck disable=SC2310 # predicates (is_profile_active, openclaw_init_failed) and load_env return their result as status and handle errors themselves (file-wide)

set -e

# Source the utilities file and initialize paths
source "$(dirname "$0")/utils.sh"
init_paths

# Load environment variables from .env file
load_env || exit 1

# Generate welcome page data
if [[ -f "${SCRIPT_DIR}/generate_welcome_page.sh" ]]; then
    log_info "Generating welcome page..."
    bash "${SCRIPT_DIR}/generate_welcome_page.sh" || log_warning "Failed to generate welcome page"
fi

# Helper function to print a divider line
print_line() {
    echo -e "${DIM}${GREEN}$(printf '%.0s-' {1..70})${NC}"
}

# Helper function to print a credential row
print_credential() {
    local label="$1"
    local value="$2"
    printf "  ${CYAN}%-12s${NC} ${WHITE}%s${NC}\n" "${label}:" "${value}"
}

# Helper function to print section header
print_section() {
    local title="$1"
    echo ""
    echo -e "${BOLD}${BRIGHT_GREEN}  ${title}${NC}"
    echo -e "  ${DIM}$(printf '%.0s-' {1..40})${NC}"
}

# Clear screen for clean presentation
clear

# Header
log_box "Installation/Update Complete"

# --- Welcome Page Section ---
print_section "Welcome Page"
echo ""
echo -e "  ${WHITE}All your service credentials are available here:${NC}"
echo ""
print_credential "URL" "https://${WELCOME_HOSTNAME:-welcome.${USER_DOMAIN_NAME}}"
print_credential "Username" "${WELCOME_USERNAME:-<not_set>}"
print_credential "Password" "${WELCOME_PASSWORD:-<not_set>}"
echo ""
echo -e "  ${DIM}The Welcome Page shows all installed services with their${NC}"
echo -e "  ${DIM}hostnames, credentials, and internal URLs.${NC}"

# --- Authelia Section ---
# The password is printed here and not on the Welcome page, which can itself be
# behind this login
if is_profile_active "authelia"; then
    print_section "Two-Factor Login (Authelia)"
    echo ""
    print_credential "Portal" "https://${AUTHELIA_HOSTNAME:-<not_set>}"
    print_credential "Username" "${AUTHELIA_USERNAME:-<not_set>}"
    print_credential "Password" "${AUTHELIA_PASSWORD:-<not_set>} (initial)"
    authelia_protected=""
    for entry in "${AUTHELIA_SERVICES[@]}"; do
        IFS='|' read -r name profile _ _ <<< "${entry}"
        toggle="${name}_2FA"
        hostvar="${name}_HOSTNAME"
        [[ "${!toggle:-}" == "true" ]] || continue
        [[ -z "${profile}" ]] || is_profile_active "${profile}" || continue
        authelia_protected+=" ${!hostvar:-}"
    done
    if [[ -n "${authelia_protected}" ]]; then
        print_credential "Protects" "${authelia_protected# }"
        if is_profile_active "cloudflare-tunnel"; then
            echo -e "  ${RED}Only through Caddy: a tunnel route straight to a container has NO 2FA.${NC}"
            echo -e "  ${WHITE}Check with 'make doctor', see docs/authelia.md.${NC}"
        fi
        echo ""
        echo -e "  ${WHITE}To register your authenticator app on the first login, the portal asks for an${NC}"
        echo -e "  ${WHITE}identity code, which is written to a file on this server:${NC}"
        echo -e "     ${CYAN}docker exec authelia cat /config/notification.txt${NC}"
    else
        echo ""
        echo -e "  ${RED}NO service is behind 2FA.${NC} Set <SERVICE>_2FA=true in .env and run 'make restart'."
    fi
fi

# --- Next Steps Section ---
print_section "Next Steps"
echo ""
echo -e "  ${WHITE}1.${NC} Visit your Welcome Page to view all credentials"
echo -e "     ${CYAN}https://${WELCOME_HOSTNAME:-welcome.${USER_DOMAIN_NAME}}${NC}"
echo ""
echo -e "  ${WHITE}2.${NC} Store the Welcome Page credentials securely"
echo ""
echo -e "  ${WHITE}3.${NC} Configure services as needed:"
if is_profile_active "appsmith"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Appsmith${NC}: Create admin account on first login (may take a few minutes to start)"
fi
if is_profile_active "n8n"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}n8n${NC}: Complete first-run setup with your email"
fi
if is_profile_active "n8n-mcp"; then
    if [[ -z "${N8N_API_KEY:-}" ]]; then
        echo -e "     ${GREEN}*${NC} ${WHITE}n8n-MCP${NC}: running in documentation-only mode"
        echo -e "       To enable workflow management: in n8n open Settings > n8n API,"
        echo -e "       create an API key, set N8N_API_KEY in .env, then run 'make restart'"
    else
        echo -e "     ${GREEN}*${NC} ${WHITE}n8n-MCP${NC}: workflow-management tools enabled (N8N_API_KEY is set)"
    fi
    if [[ -z "${N8N_MCP_ACCESS_TOKEN:-}" ]]; then
        echo -e "       Optional: set N8N_MCP_ACCESS_TOKEN in .env (n8n Settings > Instance-level MCP > Connect > API key)"
        echo -e "       to unlock agents, version history and dynamic node resources, then run 'make restart'"
    fi
    echo -e "       Connect your IDE (token is on the Welcome Page):"
    echo -e "       ${CYAN}npx -y mcp-remote https://${N8N_MCP_HOSTNAME:-<N8N_MCP_HOSTNAME>}/mcp --header \"Authorization: Bearer <N8N_MCP_AUTH_TOKEN>\"${NC}"
fi
if is_profile_active "n8n-sandbox"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}n8n Assistant${NC}: the code sandbox is configured. In n8n open Settings > Instance AI"
    echo -e "       and add a model API key to switch the assistant on"
    if [[ "${N8N_SANDBOX_RUNNER_RUNTIME:-runc}" == "sysbox-runc" ]] && [[ "${N8N_SANDBOX_RUNNER_PRIVILEGED:-false}" == "true" ]]; then
        echo -e "       ${RED}Sandbox runner is misconfigured (sysbox-runc together with privileged) and cannot start - run 'make update'${NC}"
    elif [[ "${N8N_SANDBOX_RUNNER_RUNTIME:-runc}" == "sysbox-runc" ]]; then
        echo -e "       Sandbox runner isolated with sysbox-runc"
    elif [[ "${N8N_SANDBOX_RUNNER_PRIVILEGED:-false}" == "true" ]]; then
        echo -e "       ${YELLOW}Sandbox runner runs PRIVILEGED (Sysbox could not be installed) - root-equivalent on this host${NC}"
    else
        echo -e "       ${RED}Sandbox runner is neither sysbox-isolated nor privileged and cannot start - run 'make update'${NC}"
    fi
fi
if is_profile_active "portainer"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Portainer${NC}: Create admin account on first login"
fi
if is_profile_active "databasus"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Databasus${NC}: Create account and configure backup schedules"
fi
if is_profile_active "flowise"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Flowise${NC}: Register and create your account"
fi
if is_profile_active "keelflow"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Keelflow${NC}: Register and create your account"
fi
if is_profile_active "open-webui"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Open WebUI${NC}: Register your account"
    if [[ "${OPEN_WEBUI_DATABASE:-sqlite}" != "postgres" ]]; then
        echo -e "       ${WHITE}Storage${NC}: SQLite. PostgreSQL avoids 'database is locked' errors with"
        echo -e "       several tabs/devices - see docs/open-webui-postgres.md"
        echo -e "       (switching requires manual data migration)."
    else
        echo -e "       ${WHITE}Storage${NC}: PostgreSQL (database 'openwebui')"
        # Verify that claim against the running stack, not against .env. Two
        # separate things can be wrong, and each looks fine from the other side:
        # the compose override can be missing (container silently on SQLite, so
        # the app just looks empty), or the database can be absent (Open WebUI
        # answers /health anyway and 500s on every request).
        if ! docker inspect open-webui >/dev/null 2>&1; then
            echo -e "       ${RED}WARNING${NC}: the open-webui container does not exist, so the storage"
            echo -e "       backend could not be verified. Run 'make doctor' once it is up."
        elif ! { docker inspect open-webui --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null || true; } \
            | grep -q '^DATABASE_URL=postgresql://'; then
            echo -e "       ${RED}WARNING${NC}: the running open-webui container has no PostgreSQL"
            echo -e "       DATABASE_URL - it is on SQLite and will look EMPTY. Run 'make doctor'."
        elif ! docker exec postgres pg_isready -U postgres >/dev/null 2>&1; then
            echo -e "       ${RED}WARNING${NC}: PostgreSQL is not reachable, so the 'openwebui' database"
            echo -e "       could not be verified. Run 'make doctor'."
        elif ! { docker exec postgres psql -U postgres -tAc \
            "SELECT 1 FROM pg_database WHERE datname='openwebui'" 2>/dev/null || true; } | grep -q 1; then
            echo -e "       ${RED}WARNING${NC}: the 'openwebui' database does not exist. Open WebUI will"
            echo -e "       start but fail on every request. Re-run 'make update', then 'make doctor'."
        fi
    fi
fi
if is_profile_active "nocodb"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}NocoDB${NC}: Create your account on first login"
fi
if is_profile_active "postiz"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Postiz${NC}: Create your account on first login"
fi
if is_profile_active "uptime-kuma"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Uptime Kuma${NC}: Create your account on first login"
fi
if is_profile_active "gost"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Gost Proxy${NC}: Routing AI traffic through external proxy"
fi
if is_profile_active "cpu" || is_profile_active "gpu-nvidia" || is_profile_active "gpu-amd"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Ollama API${NC}: To expose externally, point DNS at ${OLLAMA_HOSTNAME:-<OLLAMA_HOSTNAME>} and send 'Authorization: Bearer <token>' (see Welcome Page)"
    # shellcheck disable=SC2311 # normalized_ollama_instance_count only echoes a value and always returns 0
    OLLAMA_REPORT_COUNT="$(normalized_ollama_instance_count)"
    if [[ "${OLLAMA_REPORT_COUNT}" -gt 1 ]]; then
        echo -e "     ${GREEN}*${NC} ${WHITE}Ollama instances${NC}: ${OLLAMA_REPORT_COUNT} configured (ollama, ollama2, ...), internal only at"
        echo -e "       http://ollama<N>:11434, sharing one model store. Tune each with OLLAMA<N>_* in .env"
    fi
fi
if is_profile_active "open-terminal"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Open Terminal${NC}: In Open WebUI open Admin Settings > Integrations > Open Terminal and add"
    echo -e "       http://open-terminal:8000 with the API key from the Welcome Page. Admin-only until you grant access;"
    echo -e "       everyone you grant gets a shell in a container on the internal Docker network (treat it like SSH access)"
fi
if is_profile_active "openclaw"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}OpenClaw${NC}: log in with the credentials from the Welcome Page, then pick a model"
    echo -e "       in Settings > Models > Defaults for all agents. Telegram senders get a pairing code:"
    echo -e "       ${CYAN}make openclaw a=\"pairing approve telegram <CODE>\"${NC}"
    if [[ -z "${OPENCLAW_TELEGRAM_BOT_TOKEN:-}" ]]; then
        echo -e "       No Telegram token in .env: set OPENCLAW_TELEGRAM_BOT_TOKEN and run 'make restart' (or configure Telegram in the dashboard)"
    fi
    if [[ -z "${OPENCLAW_OPENROUTER_API_KEY:-}" ]]; then
        echo -e "       Optional: to use OpenRouter, set OPENCLAW_OPENROUTER_API_KEY in .env and run 'make restart' (or connect a provider in Settings > Models)"
    fi
    # shellcheck disable=SC2311 # get_real_user handles its own errors and always echoes a user name
    echo -e "       ${YELLOW}Warning:${NC} the agent has full server access ('ssh host' as $(get_real_user || true), Docker socket)"
    if openclaw_init_failed; then
        echo -e "       ${RED}openclaw-init failed${NC}: the dashboard has likely fallen back to OPENCLAW_GATEWAY_PASSWORD"
        echo -e "       from .env plus browser approval. See 'make logs s=openclaw-init' and run 'make doctor'"
    fi
fi
if is_profile_active "crawl4ai"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}Crawl4AI${NC}: Internal API at http://crawl4ai:11235 - requests must send 'Authorization: Bearer <token>' (token on Welcome Page)"
fi
if is_profile_active "comfyui-nvidia" || is_profile_active "comfyui-amd" || is_profile_active "comfyui-cpu"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}ComfyUI${NC}: Models and custom nodes persist in the comfyui_data volume; update ComfyUI itself through ComfyUI-Manager, not by pulling the image"
fi
if is_profile_active "invokeai-nvidia" || is_profile_active "invokeai-amd" || is_profile_active "invokeai-cpu"; then
    echo -e "     ${GREEN}*${NC} ${WHITE}InvokeAI${NC}: Open the Model Manager on first visit and download a starter model before generating images"
fi
echo ""
echo -e "  ${WHITE}4.${NC} Run ${CYAN}make doctor${NC} if you experience any issues"

# --- Footer ---
echo ""
print_line
echo ""
echo -e "  ${BRIGHT_GREEN}Thank you for using Selfhost AI!${NC}"
echo ""
print_line
echo ""
