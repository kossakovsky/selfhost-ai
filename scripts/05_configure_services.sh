#!/bin/bash
# =============================================================================
# 05_configure_services.sh - Service-specific configuration
# =============================================================================
# Collects additional configuration needed by selected services via whiptail
# prompts and writes settings to .env file.
#
# Prompts for:
#   - OpenAI API Key (optional, used by Supabase AI and Crawl4AI)
#   - n8n workflow import option (~300 ready-made workflows)
#   - Number of n8n workers to run
#   - Privileged fallback for the n8n Assistant sandbox runner when Sysbox
#     cannot be installed (n8n-sandbox profile)
#   - OpenClaw Telegram bot token and OpenRouter API key (if openclaw profile is active)
#   - Services to put behind 2FA (if authelia profile is active)
#   - Cloudflare Tunnel token (if cloudflare-tunnel profile is active)
#
# Also handles:
#   - Generates n8n worker-runner pairs configuration
#   - Installs Sysbox (scripts/setup_sysbox.sh) and wires the n8n Assistant
#     sandbox and SearXNG web search into n8n
#   - Authorizes the OpenClaw SSH key for the real user (removed on the next
#     install / make update after the openclaw profile is turned off)
#   - Resolves service conflicts (e.g., removes Dify if Supabase is selected)
#
# Usage: bash scripts/05_configure_services.sh
# =============================================================================

# shellcheck disable=SC2310,SC2311 # predicates, .env readers and whiptail prompts return their result as status or output and handle errors themselves (file-wide)

set -e

# Source the utilities file and initialize paths
source "$(dirname "$0")/utils.sh"
init_paths

# Ensure .env exists
ensure_file_exists "${ENV_FILE}"

# Load COMPOSE_PROFILES early so is_profile_active works for all sections
COMPOSE_PROFILES_VALUE="$(read_env_var COMPOSE_PROFILES)"
COMPOSE_PROFILES="${COMPOSE_PROFILES_VALUE}"

# ----------------------------------------------------------------
# Prompt for OpenAI API key (optional) using .env value as source of truth
# ----------------------------------------------------------------
log_subheader "OpenAI API Key"
EXISTING_OPENAI_API_KEY="$(read_env_var OPENAI_API_KEY)"
OPENAI_API_KEY=""
if [[ -z "${EXISTING_OPENAI_API_KEY}" ]]; then
    require_whiptail
    OPENAI_API_KEY=$(wt_input "OpenAI API Key" "Optional: Used by Supabase AI (SQL assistance) and Crawl4AI. Leave empty to skip." "") || true
    if [[ -n "${OPENAI_API_KEY}" ]]; then
        write_env_var "OPENAI_API_KEY" "${OPENAI_API_KEY}"
    fi
else
    # Reuse existing value without prompting
    OPENAI_API_KEY="${EXISTING_OPENAI_API_KEY}"
fi


# ----------------------------------------------------------------
# Logic for n8n workflow import (RUN_N8N_IMPORT)
# ----------------------------------------------------------------
if is_profile_active "n8n"; then
    log_subheader "n8n Workflow Import"
    final_run_n8n_import_decision="false"
    require_whiptail
    if wt_yesno "Import n8n Workflows" "Import ~300 ready-made n8n workflows now? This can take ~30 minutes." "no"; then
        final_run_n8n_import_decision="true"
    else
        final_run_n8n_import_decision="false"
    fi

    # Persist RUN_N8N_IMPORT to .env
    write_env_var "RUN_N8N_IMPORT" "${final_run_n8n_import_decision}"
else
    write_env_var "RUN_N8N_IMPORT" "false"
fi


# ----------------------------------------------------------------
# Prompt for number of n8n workers
# ----------------------------------------------------------------
if is_profile_active "n8n"; then
    log_subheader "n8n Worker Configuration"
    EXISTING_N8N_WORKER_COUNT="$(read_env_var N8N_WORKER_COUNT)"
    require_whiptail
    if [[ -n "${EXISTING_N8N_WORKER_COUNT}" ]]; then
        N8N_WORKER_COUNT_CURRENT="${EXISTING_N8N_WORKER_COUNT}"
        N8N_WORKER_COUNT_INPUT_RAW=$(wt_input "n8n Workers (instances)" "Enter new number of n8n workers, or leave as current (${N8N_WORKER_COUNT_CURRENT})." "") || true
        if [[ -z "${N8N_WORKER_COUNT_INPUT_RAW}" ]]; then
            N8N_WORKER_COUNT="${N8N_WORKER_COUNT_CURRENT}"
        else
            if [[ "${N8N_WORKER_COUNT_INPUT_RAW}" =~ ^0*[1-9][0-9]*$ ]]; then
                N8N_WORKER_COUNT_TEMP="$((10#${N8N_WORKER_COUNT_INPUT_RAW}))"
                if [[ "${N8N_WORKER_COUNT_TEMP}" -ge 1 ]]; then
                    if wt_yesno "Confirm Workers" "Update n8n workers to ${N8N_WORKER_COUNT_TEMP}?" "yes"; then
                        N8N_WORKER_COUNT="${N8N_WORKER_COUNT_TEMP}"
                    else
                        N8N_WORKER_COUNT="${N8N_WORKER_COUNT_CURRENT}"
                        log_info "Change declined. Keeping N8N_WORKER_COUNT at ${N8N_WORKER_COUNT}."
                    fi
                else
                    log_warning "Invalid input '${N8N_WORKER_COUNT_INPUT_RAW}'. Number must be positive. Keeping ${N8N_WORKER_COUNT_CURRENT}."
                    N8N_WORKER_COUNT="${N8N_WORKER_COUNT_CURRENT}"
                fi
            else
                log_warning "Invalid input '${N8N_WORKER_COUNT_INPUT_RAW}'. Please enter a positive integer. Keeping ${N8N_WORKER_COUNT_CURRENT}."
                N8N_WORKER_COUNT="${N8N_WORKER_COUNT_CURRENT}"
            fi
        fi
    else
        while true; do
            N8N_WORKER_COUNT_INPUT_RAW=$(wt_input "n8n Workers" "Enter number of n8n workers to run (default 1)." "1") || true
            N8N_WORKER_COUNT_CANDIDATE="${N8N_WORKER_COUNT_INPUT_RAW:-1}"
            if [[ "${N8N_WORKER_COUNT_CANDIDATE}" =~ ^0*[1-9][0-9]*$ ]]; then
                N8N_WORKER_COUNT_VALIDATED="$((10#${N8N_WORKER_COUNT_CANDIDATE}))"
                if [[ "${N8N_WORKER_COUNT_VALIDATED}" -ge 1 ]]; then
                    if wt_yesno "Confirm Workers" "Run ${N8N_WORKER_COUNT_VALIDATED} n8n worker(s)?" "yes"; then
                        N8N_WORKER_COUNT="${N8N_WORKER_COUNT_VALIDATED}"
                        break
                    fi
                else
                    log_error "Number of workers must be a positive integer."
                fi
            else
                log_error "Invalid input '${N8N_WORKER_COUNT_CANDIDATE}'. Please enter a positive integer (e.g., 1, 2)."
            fi
        done
    fi
    # Ensure N8N_WORKER_COUNT is definitely set (should be by logic above)
    N8N_WORKER_COUNT="${N8N_WORKER_COUNT:-1}"

    # Persist N8N_WORKER_COUNT to .env
    write_env_var "N8N_WORKER_COUNT" "${N8N_WORKER_COUNT}"
fi

# Generate the n8n worker-runner pairs and the Prometheus targets. Runs even when
# n8n is not selected: the generator then removes the stale targets file
bash "${SCRIPT_DIR}/generate_n8n_workers.sh"

# ----------------------------------------------------------------
# n8n Assistant sandbox (n8n-sandbox profile)
# The Docker-in-Docker runner is isolated with sysbox-runc when Sysbox can be
# installed on this host; otherwise the user may accept a privileged runner
# (root-equivalent on the host) or the profile is dropped.
# ----------------------------------------------------------------
if is_profile_active "n8n-sandbox"; then
    log_subheader "n8n Assistant Sandbox"

    if [[ "${EUID}" -ne 0 ]]; then
        # Sysbox and the kernel module need root. Stop here rather than start a
        # runner that cannot work; install.sh and apply_update.sh abort on this.
        log_error "Not running as root: cannot install Sysbox or load br_netfilter for the n8n sandbox. Run 'make update' (it uses sudo) or 'sudo bash scripts/05_configure_services.sh'."
        exit 1
    else
        # The sandbox egress policy relies on bridge netfilter in both isolation modes
        if ! { lsmod || true; } | grep -q '^br_netfilter'; then
            modprobe br_netfilter || log_warning "Could not load the br_netfilter kernel module; the sandbox network policy will not apply."
        fi
        if [[ ! -f /etc/modules-load.d/n8n-sandbox.conf ]]; then
            { install -d /etc/modules-load.d && echo "br_netfilter" > /etc/modules-load.d/n8n-sandbox.conf; } \
                || log_warning "Could not persist br_netfilter in /etc/modules-load.d; it will not load on reboot."
        fi

        # setup_sysbox.sh re-tests an installed Sysbox and exits 0 quickly when it
        # works, so it runs every time. Its output is shown live and kept, because
        # whiptail clears the screen and the failure reason has to be in the dialog
        # itself. tee appends: on Linux /dev/stderr re-opens the target, and without
        # -a a stderr redirected to a log file would be truncated.
        # shellcheck disable=SC2312 # setup_sysbox.sh exit status is returned via PIPESTATUS[0]
        if SYSBOX_OUTPUT="$(bash "${SCRIPT_DIR}/setup_sysbox.sh" 2>&1 | tee -a /dev/stderr; exit "${PIPESTATUS[0]}")"; then
            write_env_var "N8N_SANDBOX_RUNNER_RUNTIME" "sysbox-runc"
            write_env_var "N8N_SANDBOX_RUNNER_PRIVILEGED" "false"
        else
            SYSBOX_REASON="$(printf '%s\n' "${SYSBOX_OUTPUT}" | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'Sysbox: .*' | tail -n1 || true)"
            SYSBOX_REASON="${SYSBOX_REASON:-Sysbox could not be installed.}"
            require_whiptail
            # wt_yesno is capped at 12 rows, so the reason is cut to fit the box.
            if wt_yesno "n8n Assistant Sandbox" \
                "${SYSBOX_REASON:0:200}\n\nRun the sandbox runner PRIVILEGED (root-equivalent on this host)? No = remove the n8n-sandbox profile." \
                "no"; then
                write_env_var "N8N_SANDBOX_RUNNER_RUNTIME" "runc"
                write_env_var "N8N_SANDBOX_RUNNER_PRIVILEGED" "true"
                log_warning "${SYSBOX_REASON}"
                log_warning "The n8n sandbox runner will run privileged. Re-run 'make update' after fixing the Sysbox prerequisites to switch to sysbox-runc."
            else
                COMPOSE_PROFILES_VALUE=$(remove_compose_profile "${COMPOSE_PROFILES_VALUE}" "n8n-sandbox")
                COMPOSE_PROFILES="${COMPOSE_PROFILES_VALUE}"
                update_compose_profiles "${COMPOSE_PROFILES_VALUE}"
                write_env_var "N8N_SANDBOX_RUNNER_RUNTIME" "runc"
                write_env_var "N8N_SANDBOX_RUNNER_PRIVILEGED" "false"
                log_warning "${SYSBOX_REASON}"
                log_warning "Removed 'n8n-sandbox' from COMPOSE_PROFILES: the sandbox runner would have to run privileged."
            fi
        fi
    fi
fi

if is_profile_active "n8n-sandbox"; then
    write_env_var "N8N_INSTANCE_AI_SANDBOX_ENABLED" "true"
else
    write_env_var "N8N_INSTANCE_AI_SANDBOX_ENABLED" "false"
fi

# Open Terminal: only the full image ("latest" or a release tag such as 0.12.5)
# honours OPEN_TERMINAL_MULTI_USER and the package lists; the slim / alpine /
# openshift variants ("slim", "latest-slim", "0.12.5-alpine", ...) ignore them.
# Refuse the combination instead of letting every user silently share one shell.
if is_profile_active "open-terminal"; then
    OT_VERSION="$(read_env_var OPEN_TERMINAL_VERSION)"
    case "${OT_VERSION}" in
        slim|alpine|openshift|*-slim|*-alpine|*-openshift)
            if [[ "$(read_env_var OPEN_TERMINAL_MULTI_USER || true)" == "true" ]]; then
                log_error "OPEN_TERMINAL_VERSION=${OT_VERSION} does not support OPEN_TERMINAL_MULTI_USER=true - all users would share one shell. Use the full image (latest or a release tag) or set OPEN_TERMINAL_MULTI_USER=false."
                exit 1
            fi
            for v in OPEN_TERMINAL_PACKAGES OPEN_TERMINAL_PIP_PACKAGES OPEN_TERMINAL_NPM_PACKAGES; do
                [[ -z "$(read_env_var "${v}" || true)" ]] || log_warning "${v} is ignored by the '${OT_VERSION}' image (no runtime installs)."
            done
            ;;
        *) ;;
    esac
fi

# Web search for the n8n Assistant: point n8n at the bundled SearXNG while that
# profile is active, and clear the value again when it is not. A custom URL is
# left alone in both directions.
SEARXNG_INTERNAL_URL="http://searxng:8080"
CURRENT_SEARXNG_URL="$(read_env_var N8N_INSTANCE_AI_SEARXNG_URL)"
if is_profile_active "searxng"; then
    if [[ -z "${CURRENT_SEARXNG_URL}" ]]; then
        write_env_var "N8N_INSTANCE_AI_SEARXNG_URL" "${SEARXNG_INTERNAL_URL}"
    fi
elif [[ "${CURRENT_SEARXNG_URL}" == "${SEARXNG_INTERNAL_URL}" ]]; then
    write_env_var "N8N_INSTANCE_AI_SEARXNG_URL" ""
fi

# ----------------------------------------------------------------
# Prompt for number of Ollama instances (multi-GPU hosts)
# ----------------------------------------------------------------
if is_profile_active "gpu-nvidia" || is_profile_active "gpu-amd"; then
    log_subheader "Ollama Instances"
    EXISTING_OLLAMA_INSTANCE_COUNT="$(read_env_var OLLAMA_INSTANCE_COUNT)"
    OLLAMA_INSTANCE_COUNT_CURRENT="${EXISTING_OLLAMA_INSTANCE_COUNT:-1}"
    # Validate the value already in .env, not just new input. A hand-edited
    # "two" or a stray trailing space would otherwise be written straight back
    # and then abort the whole update in generate_ollama_instances.sh.
    if ! [[ "${OLLAMA_INSTANCE_COUNT_CURRENT}" =~ ^0*[1-9][0-9]*$ ]] \
       || [[ "$((10#${OLLAMA_INSTANCE_COUNT_CURRENT}))" -gt "${OLLAMA_MAX_INSTANCES}" ]]; then
        log_warning "OLLAMA_INSTANCE_COUNT in .env is '${OLLAMA_INSTANCE_COUNT_CURRENT}', which is not an integer between 1 and ${OLLAMA_MAX_INSTANCES}. Falling back to 1."
        OLLAMA_INSTANCE_COUNT_CURRENT=1
    fi
    require_whiptail
    OLLAMA_INSTANCE_COUNT_INPUT_RAW=$(wt_input "Ollama Instances" \
      "Number of Ollama containers (1-${OLLAMA_MAX_INSTANCES}). Use 2 or more only on a multi-GPU host, to dedicate a GPU per model and avoid model swapping. Extra instances are internal only (http://ollama2:11434) and share one model store. Leave empty to keep the current value (${OLLAMA_INSTANCE_COUNT_CURRENT})." \
      "") || true
    if [[ -z "${OLLAMA_INSTANCE_COUNT_INPUT_RAW}" ]]; then
        OLLAMA_INSTANCE_COUNT="${OLLAMA_INSTANCE_COUNT_CURRENT}"
    elif [[ "${OLLAMA_INSTANCE_COUNT_INPUT_RAW}" =~ ^0*[1-9][0-9]*$ ]] \
         && [[ "$((10#${OLLAMA_INSTANCE_COUNT_INPUT_RAW}))" -le "${OLLAMA_MAX_INSTANCES}" ]]; then
        OLLAMA_INSTANCE_COUNT="$((10#${OLLAMA_INSTANCE_COUNT_INPUT_RAW}))"
    else
        log_warning "Invalid input '${OLLAMA_INSTANCE_COUNT_INPUT_RAW}'. Enter an integer between 1 and ${OLLAMA_MAX_INSTANCES}. Keeping ${OLLAMA_INSTANCE_COUNT_CURRENT}."
        OLLAMA_INSTANCE_COUNT="${OLLAMA_INSTANCE_COUNT_CURRENT}"
    fi
    write_env_var "OLLAMA_INSTANCE_COUNT" "${OLLAMA_INSTANCE_COUNT}"

    if [[ "$((10#${OLLAMA_INSTANCE_COUNT}))" -gt 1 ]] && is_profile_active "gpu-nvidia" \
       && [[ -z "$(read_env_var OLLAMA_GPU_DEVICES || true)" ]]; then
        log_warning "Running ${OLLAMA_INSTANCE_COUNT} Ollama instances but OLLAMA_GPU_DEVICES is empty: the first instance is not GPU-pinned and may land on a GPU already assigned to ollama2. Set OLLAMA_GPU_DEVICES in .env (e.g. 0)."
    fi
fi

# Always run, even when Ollama is not selected: this also removes a stale
# generated file after a hardware-profile switch or after Ollama is deselected.
bash "${SCRIPT_DIR}/generate_ollama_instances.sh"


# ----------------------------------------------------------------
# OpenClaw (openclaw profile): Telegram bot token, host SSH key, Docker GID.
# The container gets an SSH key authorized for the real user ('ssh host') and
# the Docker socket. openclaw-init copies the key into a volume owned by the
# container user, so on the host it stays with root / the installing user
# (08_fix_permissions.sh). The authorized_keys line carries a marker: it is
# re-added on every run, moved when the detected user changes (tracked in
# OPENCLAW_SSH_USER) and removed on the next install / 'make update' with the
# profile off.
# ----------------------------------------------------------------
OPENCLAW_SSH_DIR="${PROJECT_ROOT}/openclaw/ssh"
OPENCLAW_KEY_MARKER="openclaw@selfhost-ai"
openclaw_user="$(get_real_user)"
openclaw_prev_user="$(read_env_var OPENCLAW_SSH_USER)"

# Remove the OpenClaw key line from a user's authorized_keys (no-op if absent)
openclaw_unauthorize() {
    local auth_keys
    auth_keys="$(eval echo "~$1")/.ssh/authorized_keys"
    if grep -qs " ${OPENCLAW_KEY_MARKER}\$" "${auth_keys}"; then
        sed -i "/ ${OPENCLAW_KEY_MARKER}\$/d" "${auth_keys}"
        log_info "Removed the OpenClaw SSH key from ${auth_keys}."
    fi
}

if is_profile_active "openclaw"; then
    log_subheader "OpenClaw"

    if [[ "${EUID}" -ne 0 ]]; then
        # Writing another user's ~/.ssh/authorized_keys and reading sshd -T need root
        log_error "Not running as root: cannot set up OpenClaw host access. Run 'make update' (it uses sudo) or 'sudo bash scripts/05_configure_services.sh'."
        exit 1
    fi

    if ! docker_gid="$(stat -c %g /var/run/docker.sock 2>/dev/null)"; then
        log_error "Docker socket /var/run/docker.sock not found: OpenClaw needs it. Is Docker running?"
        exit 1
    fi
    write_env_var "OPENCLAW_DOCKER_GID" "${docker_gid}"

    existing_tg_token="$(read_env_var OPENCLAW_TELEGRAM_BOT_TOKEN)"
    if [[ -n "${existing_tg_token}" ]]; then
        log_info "OpenClaw Telegram bot token found in .env; reusing it."
    else
        require_whiptail
        input_tg_token=$(wt_input "OpenClaw Telegram Bot" "Enter the Telegram bot token from @BotFather (leave empty to skip).\n\nNew senders get a pairing code; approve it with:\nmake openclaw a=\"pairing approve telegram <CODE>\"" "") || true
        write_env_var "OPENCLAW_TELEGRAM_BOT_TOKEN" "${input_tg_token}"
        if [[ -z "${input_tg_token}" ]]; then
            log_warning "No Telegram bot token in .env. Set OPENCLAW_TELEGRAM_BOT_TOKEN and run 'make restart', or configure Telegram in the dashboard."
        fi
    fi

    # OpenRouter's OAuth in the dashboard cannot work behind the domain (its
    # callback is fixed to localhost:3000), so the API key comes from .env
    openrouter_key="$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$(read_env_var OPENCLAW_OPENROUTER_API_KEY || true)")"
    if [[ -n "${openrouter_key}" ]]; then
        log_info "OpenClaw OpenRouter API key found in .env; reusing it."
    else
        require_whiptail
        openrouter_key=$(wt_input "OpenClaw OpenRouter" "Enter your OpenRouter API key from https://openrouter.ai/keys (leave empty to skip).\n\nThen pick an openrouter/... model in the dashboard: Settings > Models > Defaults for all agents." "") || true
        openrouter_key="$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "${openrouter_key}")"
    fi
    # A pasted quote would make .env unreadable for docker compose (whole stack);
    # inner whitespace is rejected rather than removed, which would change the key
    if [[ -n "${openrouter_key}" && ! "${openrouter_key}" =~ ^[A-Za-z0-9_-]+$ ]]; then
        log_error "The OpenRouter API key contains characters a key cannot have (quotes or spaces?); it was not saved. Set OPENCLAW_OPENROUTER_API_KEY in .env and run 'make restart'."
        openrouter_key=""
    fi
    write_env_var "OPENCLAW_OPENROUTER_API_KEY" "${openrouter_key}"
    if [[ -z "${openrouter_key}" ]]; then
        log_info "No OpenRouter API key set (optional). To use OpenRouter, set OPENCLAW_OPENROUTER_API_KEY in .env and run 'make restart'."
    elif [[ "${openrouter_key}" != sk-or-* ]]; then
        log_warning "OPENCLAW_OPENROUTER_API_KEY does not start with 'sk-or-'; check it in .env if OpenRouter requests fail."
    fi

    # The agent's ssh must use the port the host sshd really listens on
    sshd_settings="$(sshd -T 2>/dev/null)" || true
    sshd_port="$(awk '$1 == "port" {print $2; exit}' <<< "${sshd_settings}")"
    if [[ -z "${sshd_port}" ]]; then
        log_warning "Could not read the sshd configuration (is openssh-server installed?); 'ssh host' assumes port 22."
        sshd_port=22
    fi

    mkdir -p "${OPENCLAW_SSH_DIR}"
    chmod 700 "${OPENCLAW_SSH_DIR}"
    if [[ ! -f "${OPENCLAW_SSH_DIR}/id_ed25519" ]]; then
        ssh-keygen -q -t ed25519 -N "" -C "${OPENCLAW_KEY_MARKER}" -f "${OPENCLAW_SSH_DIR}/id_ed25519"
    fi
    cat > "${OPENCLAW_SSH_DIR}/config" <<EOF
Host host
    HostName host.docker.internal
    Port ${sshd_port}
    User ${openclaw_user}
    IdentityFile /home/node/.ssh/id_ed25519
    StrictHostKeyChecking accept-new
    UserKnownHostsFile /home/node/.openclaw/known_hosts
EOF
    chmod 600 "${OPENCLAW_SSH_DIR}/id_ed25519" "${OPENCLAW_SSH_DIR}/config"
    if ! openclaw_pubkey="$({ ssh-keygen -y -f "${OPENCLAW_SSH_DIR}/id_ed25519" || true; } | cut -d' ' -f1,2)" || [[ -z "${openclaw_pubkey}" ]]; then
        log_error "Cannot derive the OpenClaw public key from openclaw/ssh/id_ed25519. Delete openclaw/ssh/ and run 'make update' again."
        exit 1
    fi

    if [[ -n "${openclaw_prev_user}" ]] && [[ "${openclaw_prev_user}" != "${openclaw_user}" ]]; then
        openclaw_unauthorize "${openclaw_prev_user}"
    fi
    openclaw_ssh_home="$(get_real_user_home)/.ssh"
    openclaw_auth_keys="${openclaw_ssh_home}/authorized_keys"
    openclaw_group="$(id -gn "${openclaw_user}")"
    if [[ ! -d "${openclaw_ssh_home}" ]]; then
        install -d -m 700 -o "${openclaw_user}" -g "${openclaw_group}" "${openclaw_ssh_home}"
    fi
    if [[ ! -f "${openclaw_auth_keys}" ]]; then
        install -m 600 -o "${openclaw_user}" -g "${openclaw_group}" /dev/null "${openclaw_auth_keys}"
    fi
    sed -i "/ ${OPENCLAW_KEY_MARKER}\$/d" "${openclaw_auth_keys}"
    # A last line without a newline would glue our key onto the user's own key
    # line, and the marker delete above would later remove both
    if [[ -s "${openclaw_auth_keys}" ]] && [[ -n "$(tail -c1 "${openclaw_auth_keys}" || true)" ]]; then
        echo >> "${openclaw_auth_keys}"
    fi
    echo "${openclaw_pubkey} ${OPENCLAW_KEY_MARKER}" >> "${openclaw_auth_keys}"
    write_env_var "OPENCLAW_SSH_USER" "${openclaw_user}"

    if [[ "${openclaw_user}" == "root" ]]; then
        log_warning "OpenClaw can reach this server as ROOT via 'ssh host' (the installer could not detect a non-root user)."
        if grep -qx "permitrootlogin no" <<< "${sshd_settings}"; then
            log_warning "sshd has 'PermitRootLogin no', so 'ssh host' will be refused. Run 'make update' via sudo from a regular user instead."
        fi
    else
        log_info "OpenClaw can reach this server as '${openclaw_user}' via 'ssh host' (port ${sshd_port})."
    fi
else
    openclaw_unauthorize "${openclaw_user}"
    if [[ -n "${openclaw_prev_user}" ]] && [[ "${openclaw_prev_user}" != "${openclaw_user}" ]]; then
        openclaw_unauthorize "${openclaw_prev_user}"
    fi
fi


# ----------------------------------------------------------------
# Authelia (authelia profile): first user and the services behind 2FA
# ----------------------------------------------------------------
if is_profile_active "authelia"; then
    log_subheader "Authelia 2FA"
    AUTHELIA_DOMAIN="$(read_env_var USER_DOMAIN_NAME)"
    AUTHELIA_PORTAL="$(read_env_var AUTHELIA_HOSTNAME)"

    # One session cookie serves the whole domain; a host outside it cannot log in
    in_authelia_domain() {
        [[ "${1,,}" == "${AUTHELIA_DOMAIN,,}" || "${1,,}" == *".${AUTHELIA_DOMAIN,,}" ]]
    }
    if ! in_authelia_domain "${AUTHELIA_PORTAL}"; then
        log_error "AUTHELIA_HOSTNAME=${AUTHELIA_PORTAL} must be a subdomain of ${AUTHELIA_DOMAIN} (USER_DOMAIN_NAME). Fix it in .env and re-run."
        exit 1
    fi

    # Created once: later runs must not drop users added by hand
    AUTHELIA_USERS_FILE="${PROJECT_ROOT}/authelia/users_database.yml"
    if [[ ! -s "${AUTHELIA_USERS_FILE}" ]]; then
        authelia_user="$(read_env_var AUTHELIA_USERNAME)"
        authelia_user="${authelia_user:-$(read_env_var LETSENCRYPT_EMAIL)}"
        authelia_hash="$(generate_bcrypt_hash "$(read_env_var AUTHELIA_PASSWORD || true)")" || authelia_hash=""
        if [[ -z "${authelia_user}" || -z "${authelia_hash}" ]]; then
            log_error "Could not create the Authelia user: AUTHELIA_PASSWORD is empty in .env, or hashing it in Docker failed (see above)."
            exit 1
        fi
        authelia_email="$(read_env_var LETSENCRYPT_EMAIL)"
        (umask 077 && cat > "${AUTHELIA_USERS_FILE}" <<EOF
# Authelia users. Add your own here, see docs/authelia.md; updates keep this file.
---
users:
  '${authelia_user//\'/\'\'}':
    displayname: 'Admin'
    password: '${authelia_hash}'
    email: '${authelia_email//\'/\'\'}'
EOF
        )
        write_env_var "AUTHELIA_USERNAME" "${authelia_user}"
        log_success "Created the Authelia user ${authelia_user}."
    fi

    authelia_items=()
    for entry in "${AUTHELIA_SERVICES[@]}"; do
        IFS='|' read -r name profile default label <<< "${entry}"
        current="$(read_env_var "${name}_2FA")"
        host="$(read_env_var "${name}_HOSTNAME")"
        # Stop rather than drop a protection the user asked for
        if [[ ! "${current:-false}" =~ ^(true|false)$ ]]; then
            log_error "${name}_2FA='${current}' in .env must be true or false. Fix it and re-run."
            exit 1
        fi
        if [[ "${current}" == "true" ]] && ! in_authelia_domain "${host}"; then
            log_error "${name}_2FA=true, but ${name}_HOSTNAME=${host} is not under ${AUTHELIA_DOMAIN} (USER_DOMAIN_NAME), so Authelia cannot protect it. Fix the hostname in .env or set ${name}_2FA=false."
            exit 1
        fi
        [[ -z "${profile}" ]] || is_profile_active "${profile}" || continue
        if ! in_authelia_domain "${host}"; then
            log_warning "${host} is not under ${AUTHELIA_DOMAIN}, so it cannot be put behind 2FA."
            continue
        fi
        case "${current}" in
            true) state="ON" ;;
            false) state="OFF" ;;
            *) state="${default}" ;;
        esac
        authelia_items+=("${name}" "${label}" "${state}")
    done

    if [[ ${#authelia_items[@]} -gt 0 ]]; then
        require_whiptail
        if authelia_choices=$(wt_checklist "Services behind 2FA" \
            "Selected services ask for an Authelia login with a one-time code first. Access inside Docker (e.g. from n8n) does not change." \
            "${authelia_items[@]}"); then
            for ((i = 0; i < ${#authelia_items[@]}; i += 3)); do
                name="${authelia_items[i]}"
                if [[ " ${authelia_choices//\"/} " == *" ${name} "* ]]; then
                    write_env_var "${name}_2FA" "true"
                else
                    write_env_var "${name}_2FA" "false"
                fi
            done
        else
            log_warning "Selection cancelled: the <SERVICE>_2FA settings in .env were not changed. Services without <SERVICE>_2FA=true are NOT behind 2FA."
        fi
    fi
    write_env_var "AUTHELIA_ENABLED" "true"

    if is_profile_active "cloudflare-tunnel"; then
        log_warning "Cloudflare Tunnel routes that point straight at a container (e.g. http://portainer:9000) skip Caddy and this 2FA. Protect those with Cloudflare Access, see docs/authelia.md."
    fi
else
    # A switch left on would send its service to a portal that does not run
    write_env_var "AUTHELIA_ENABLED" "false"
    for name in "${AUTHELIA_SERVICES[@]%%|*}"; do
        current="$(read_env_var "${name}_2FA")"
        if [[ "${current:-false}" != "false" ]]; then
            # Empty, not false: the checklist offers its defaults when Authelia is back
            write_env_var "${name}_2FA" ""
            log_warning "Authelia is not selected: ${name} is no longer behind 2FA."
        fi
    done
fi


# ----------------------------------------------------------------
# Cloudflare Tunnel Token (if cloudflare-tunnel profile is active)
# ----------------------------------------------------------------
if is_profile_active "cloudflare-tunnel"; then
    log_subheader "Cloudflare Tunnel"
    existing_cf_token="$(read_env_var CLOUDFLARE_TUNNEL_TOKEN)"

    if [[ -n "${existing_cf_token}" ]]; then
        log_info "Cloudflare Tunnel token found in .env; reusing it."
        # Do not prompt; keep existing token as-is
    else
        require_whiptail
        input_cf_token=$(wt_input "Cloudflare Tunnel Token" "Enter your Cloudflare Tunnel token (leave empty to skip)." "") || true

        # Update the .env with the token (may be empty if user skipped)
        write_env_var "CLOUDFLARE_TUNNEL_TOKEN" "${input_cf_token}"

        if [[ -n "${input_cf_token}" ]]; then
            log_success "Cloudflare Tunnel token saved to .env."
            log_info "After confirming the tunnel works, consider closing ports 80, 443, and 7687 in your firewall."
        else
            log_warning "Cloudflare Tunnel token was left empty. You can set it later in .env."
        fi
    fi
fi


# ----------------------------------------------------------------
# Safety: If Supabase is present, remove Dify from COMPOSE_PROFILES (no prompts)
# ----------------------------------------------------------------
if is_profile_active "supabase"; then
  COMPOSE_PROFILES_VALUE_UPDATED=$(remove_compose_profile "${COMPOSE_PROFILES_VALUE}" "dify")
  if [[ "${COMPOSE_PROFILES_VALUE_UPDATED}" != "${COMPOSE_PROFILES_VALUE// /}" ]]; then
    write_env_var "COMPOSE_PROFILES" "${COMPOSE_PROFILES_VALUE_UPDATED}"
    log_info "Supabase present: removed 'dify' from COMPOSE_PROFILES due to conflict with Supabase."
    COMPOSE_PROFILES_VALUE="${COMPOSE_PROFILES_VALUE_UPDATED}"
  fi
fi

# ----------------------------------------------------------------
# Ensure Supabase Analytics targets the correct Postgres service name used by Supabase docker compose
# ----------------------------------------------------------------
write_env_var "POSTGRES_HOST" "db"
# ----------------------------------------------------------------

log_success "Service configuration complete. .env updated at ${ENV_FILE}"

# Cleanup any .bak files
cleanup_bak_files "${PROJECT_ROOT}"

exit 0
