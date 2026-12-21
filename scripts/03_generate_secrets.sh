#!/bin/bash
# =============================================================================
# 03_generate_secrets.sh - Secret and configuration generator
# =============================================================================
# Generates secure passwords, JWT secrets, API keys, and encryption keys for
# all services. Creates the .env file from .env.example template.
#
# Features:
#   - Generates cryptographically secure random values (passwords, secrets, keys)
#   - Creates bcrypt hashes for Caddy basic auth using `caddy hash-password`
#     from the Caddy Docker image
#   - Preserves existing user-provided values in .env on re-run
#   - Adds variables that are new in .env.example without regenerating existing
#     ones; the --update flag apply_update.sh passes is accepted but never
#     parsed, so every run behaves the same way
#   - Prompts for domain name and Let's Encrypt email
#
# Secret types: password (alphanum), secret (base64), hex, api_key, jwt
#
# Usage: bash scripts/03_generate_secrets.sh
# =============================================================================

# shellcheck disable=SC2310,SC2311 # predicates, whiptail prompts and secret generators return their result as status or output and handle errors themselves (file-wide)

set -e

# Source the utilities file and initialize paths
source "$(dirname "$0")/utils.sh"
init_paths

# Source telemetry functions
source "${SCRIPT_DIR}/telemetry.sh"

# Setup cleanup for temporary files
TEMP_FILES=()
# shellcheck disable=SC2329 # invoked via trap
cleanup_temp_files() {
    for f in "${TEMP_FILES[@]}"; do
        rm -f "${f}" 2>/dev/null
    done
}
trap cleanup_temp_files EXIT

# Check for openssl
require_command "openssl" "Please ensure openssl is installed and available in your PATH."

# --- Configuration ---
TEMPLATE_FILE="${PROJECT_ROOT}/.env.example"
OUTPUT_FILE="${PROJECT_ROOT}/.env"

# Services behind Caddy basic auth: <NAME>_PASSWORD is hashed into <NAME>_PASSWORD_HASH
SERVICES_NEEDING_HASH=("PROMETHEUS" "SEARXNG" "COMFYUI" "PADDLEOCR" "RAGAPP" "LT" "DOCLING" "TEMPORAL_UI" "WELCOME" "INVOKEAI" "OPENCLAW")

# Variables that get assigned the user's email address
EMAIL_VARS=(
    "COMFYUI_USERNAME"
    "DASHBOARD_USERNAME"
    "DOCLING_USERNAME"
    "INVOKEAI_USERNAME"
    "LANGFUSE_INIT_USER_EMAIL"
    "LETSENCRYPT_EMAIL"
    "LIGHTRAG_USERNAME"
    "LT_USERNAME"
    "OPENCLAW_USERNAME"
    "PADDLEOCR_USERNAME"
    "PROMETHEUS_USERNAME"
    "RAGAPP_USERNAME"
    "SEARXNG_USERNAME"
    "TEMPORAL_UI_USERNAME"
    "WAHA_DASHBOARD_USERNAME"
    "WEAVIATE_USERNAME"
    "WELCOME_USERNAME"
    "WHATSAPP_SWAGGER_USERNAME"
)

# All user input variables (EMAIL_VARS plus non-email vars)
USER_INPUT_VARS=(
    "${EMAIL_VARS[@]}"
    "N8N_WORKER_COUNT"
    "NEO4J_AUTH_USERNAME"
    "OPENAI_API_KEY"
    "RUN_N8N_IMPORT"
)

# Variables to generate: varName="type:length"
# Types: password (alphanum), secret (base64), hex, base64, alphanum
declare -A VARS_TO_GENERATE=(
    ["APPSMITH_ENCRYPTION_PASSWORD"]="password:32"
    ["APPSMITH_ENCRYPTION_SALT"]="password:32"
    ["AUTHELIA_PASSWORD"]="password:32" # First login of the Authelia portal
    ["AUTHELIA_SESSION_SECRET"]="hex:64"
    ["AUTHELIA_STORAGE_ENCRYPTION_KEY"]="hex:64" # Encrypts the TOTP secrets in Authelia's database
    ["CLICKHOUSE_PASSWORD"]="password:32"
    ["COMFYUI_PASSWORD"]="password:32" # Added ComfyUI basic auth password
    ["CRAWL4AI_API_TOKEN"]="secret:48" # Bearer token; Crawl4AI 0.9+ binds loopback only without it
    ["DASHBOARD_PASSWORD"]="password:32" # Supabase Dashboard
    ["DIFY_SECRET_KEY"]="secret:64" # Dify application secret key (maps to SECRET_KEY in Dify)
    ["DOCLING_PASSWORD"]="password:32"
    ["ENCRYPTION_KEY"]="hex:64" # Langfuse Encryption Key (32 bytes -> 64 hex chars)
    ["GOST_PASSWORD"]="password:32"
    ["GOST_USERNAME"]="fixed:gost"
    ["GRAFANA_ADMIN_PASSWORD"]="password:32"
    ["INVOKEAI_PASSWORD"]="password:32" # InvokeAI Caddy basic auth password
    ["JWT_SECRET"]="base64:64" # 48 bytes -> 64 chars
    ["LANGFUSE_INIT_PROJECT_PUBLIC_KEY"]="langfuse_pk:32"
    ["LANGFUSE_INIT_PROJECT_SECRET_KEY"]="langfuse_sk:32"
    ["LANGFUSE_INIT_USER_PASSWORD"]="password:32"
    ["LANGFUSE_SALT"]="secret:64" # base64 encoded, 48 bytes -> 64 chars
    ["LETTA_SERVER_PASSWORD"]="password:32" # Added Letta server password
    ["LIGHTRAG_API_KEY"]="secret:48"
    ["LIGHTRAG_PASSWORD"]="password:32"
    ["LIGHTRAG_TOKEN_SECRET"]="secret:64" # JWT signing secret (required when AUTH_ACCOUNTS is set)
    ["LOGFLARE_PRIVATE_ACCESS_TOKEN"]="fixed:not-in-use" # For supabase-vector, can't be empty
    ["LOGFLARE_PUBLIC_ACCESS_TOKEN"]="fixed:not-in-use" # For supabase-vector, can't be empty
    ["LT_PASSWORD"]="password:32" # Added LibreTranslate basic auth password
    ["MINIO_ROOT_PASSWORD"]="password:32"
    ["N8N_ENCRYPTION_KEY"]="secret:64" # base64 encoded, 48 bytes -> 64 chars
    ["N8N_MCP_AUTH_TOKEN"]="secret:48" # Bearer token for n8n-MCP (Caddy gate + service auth)
    ["N8N_RUNNERS_AUTH_TOKEN"]="secret:64" # Task runner auth token for n8n v2.0
    ["N8N_SANDBOX_API_KEY"]="hex:48" # n8n -> sandbox-api key (SANDBOX_API_KEYS / N8N_SANDBOX_SERVICE_API_KEY)
    ["N8N_SANDBOX_RUNNER_API_KEY"]="hex:48" # sandbox-api -> runner key (SANDBOX_API_RUNNER_API_KEY / SANDBOX_RUNNER_API_KEYS)
    ["N8N_SANDBOX_RUNNER_REGISTRATION_TOKEN"]="hex:48" # runner -> sandbox-api registration token, shared by both sides
    ["N8N_USER_MANAGEMENT_JWT_SECRET"]="secret:64" # base64 encoded, 48 bytes -> 64 chars
    ["NEO4J_AUTH_PASSWORD"]="password:32" # Added Neo4j password
    ["NEO4J_AUTH_USERNAME"]="fixed:neo4j" # Added Neo4j username
    ["NEXTAUTH_SECRET"]="secret:64" # base64 encoded, 48 bytes -> 64 chars
    ["NOCODB_JWT_SECRET"]="secret:64" # NocoDB authentication JWT secret
    ["OLLAMA_CADDY_API_TOKEN"]="secret:48" # Bearer token for exposing Ollama API via Caddy
    ["OPENCLAW_GATEWAY_PASSWORD"]="password:32" # OpenClaw gateway password for the local CLI and the password-login fallback ('openclaw security audit' warns under 24 chars)
    ["OPENCLAW_PASSWORD"]="password:32" # OpenClaw Caddy basic auth password
    ["OPEN_TERMINAL_API_KEY"]="hex:48" # Open WebUI -> open-terminal bearer key (entered in Admin Settings)
    ["PADDLEOCR_PASSWORD"]="password:32" # Added PaddleOCR basic auth password
    ["PG_META_CRYPTO_KEY"]="alphanum:32"
    ["POSTGRES_NON_ROOT_PASSWORD"]="password:32"
    ["POSTGRES_PASSWORD"]="password:32"
    ["PROMETHEUS_PASSWORD"]="password:32" # Added Prometheus password
    ["QDRANT_API_KEY"]="secret:48" # API Key for Qdrant service
    ["RAGAPP_PASSWORD"]="password:32" # Added RAGApp basic auth password
    ["RAGFLOW_ELASTICSEARCH_PASSWORD"]="password:32"
    ["RAGFLOW_MINIO_ROOT_PASSWORD"]="password:32"
    ["RAGFLOW_MYSQL_ROOT_PASSWORD"]="password:32"
    ["RAGFLOW_REDIS_PASSWORD"]="password:32"
    ["S3_PROTOCOL_ACCESS_KEY_ID"]="hex:32"
    ["S3_PROTOCOL_ACCESS_KEY_SECRET"]="hex:64"
    ["SEARXNG_PASSWORD"]="password:32" # Added SearXNG admin password
    ["SECRET_KEY_BASE"]="base64:64" # 48 bytes -> 64 chars
    ["TEMPORAL_UI_PASSWORD"]="password:32" # Temporal UI basic auth password
    ["VAULT_ENC_KEY"]="alphanum:32"
    ["WAHA_DASHBOARD_PASSWORD"]="password:32"
    ["WEBUI_SECRET_KEY"]="hex:64" # Open WebUI JWT signing key, also derives its MFA encryption key
    ["WEAVIATE_API_KEY"]="secret:48" # API Key for Weaviate service (36 bytes -> 48 chars base64)
    ["WELCOME_PASSWORD"]="password:32" # Welcome page basic auth password
    ["WHATSAPP_SWAGGER_PASSWORD"]="password:32"
)

# Initialize existing_env_vars and attempt to read .env if it exists
log_info "Initializing environment configuration..."
declare -A existing_env_vars
declare -A generated_values

if [[ -f "${OUTPUT_FILE}" ]]; then
    log_info "Found existing ${OUTPUT_FILE}. Reading its values to use as defaults and preserve current settings."
    while IFS= read -r line || [[ -n "${line}" ]]; do
        if [[ -n "${line}" && ! "${line}" =~ ^[[:space:]]*# && "${line}" == *"="* ]]; then
            # load_env sources .env, so "export FOO=bar" lines are valid - keep them
            line="${line#export }"
            varName=$(echo "${line}" | { cut -d'=' -f1 || true; } | xargs)
            varValue=$(echo "${line}" | cut -d'=' -f2-)
            # Repeatedly unquote "value" or 'value' to get the bare value
            _tempVal="${varValue}"
            while true; do
                if [[ "${_tempVal}" =~ ^\"(.*)\"$ ]]; then # Check double quotes
                    _tempVal="${BASH_REMATCH[1]}"
                    continue
                fi
                if [[ "${_tempVal}" =~ ^\'(.*)\'$ ]]; then # Check single quotes
                    _tempVal="${BASH_REMATCH[1]}"
                    continue
                fi
                break # No more surrounding quotes of these types
            done
            varValue="${_tempVal}"
            existing_env_vars["${varName}"]="${varValue}"
        fi
    done < "${OUTPUT_FILE}"
fi

remove_legacy_caddy_apt_source
# Removed-but-not-purged packages stay known to dpkg; only a real install matters
if [[ "$(dpkg-query -W -f='${Status}' caddy 2>/dev/null || true)" == "install ok installed" ]]; then
    log_warning "A 'caddy' package is installed on the host; its caddy.service can hold port 80 and stop the stack's Caddy container. If an older installer left it behind, remove it with: apt purge caddy"
fi

# Hashing runs in Docker: fail on a missing Docker or image before any prompt
for service in "${SERVICES_NEEDING_HASH[@]}"; do
    if [[ -z "${existing_env_vars[${service}_PASSWORD_HASH]}" ]]; then
        if ! docker image inspect "${CADDY_HASH_IMAGE}" >/dev/null 2>&1 && ! docker pull "${CADDY_HASH_IMAGE}"; then
            log_error "Cannot get ${CADDY_HASH_IMAGE}, which hashes the basic-auth passwords. Check that Docker runs (docker info) and Docker Hub is reachable, then re-run."
            exit 1
        fi
        break
    fi
done

require_whiptail

# Prompt for the domain name
log_subheader "Domain Configuration"
DOMAIN="" # Initialize DOMAIN variable

# Try to get domain from existing .env file first
# Check if USER_DOMAIN_NAME is set in existing_env_vars and is not empty
if [[ -n ${existing_env_vars[USER_DOMAIN_NAME]+_} && -n "${existing_env_vars[USER_DOMAIN_NAME]}" ]]; then
    DOMAIN="${existing_env_vars[USER_DOMAIN_NAME]}"
    # Ensure this value is carried over to generated_values for writing and template processing
    # If it came from existing_env_vars, it might already be there, but this ensures it.
    generated_values["USER_DOMAIN_NAME"]="${DOMAIN}"
else
    while true; do
        DOMAIN_INPUT=$(wt_input "Primary Domain" "Enter the primary domain name for your services (e.g., example.com)." "") || true

        DOMAIN_TO_USE="${DOMAIN_INPUT}" # Direct assignment, no default fallback

        # Validate domain input
        if [[ -z "${DOMAIN_TO_USE}" ]]; then
            wt_msg "Validation" "Domain name cannot be empty."
            continue
        fi

        # Basic check for likely invalid domain characters (very permissive)
        if [[ "${DOMAIN_TO_USE}" =~ [^a-zA-Z0-9.-] ]]; then
            wt_msg "Validation" "Warning: Domain contains potentially invalid characters: '${DOMAIN_TO_USE}'"
        fi
        if wt_yesno "Confirm Domain" "Use '${DOMAIN_TO_USE}' as the primary domain?" "yes"; then
            DOMAIN="${DOMAIN_TO_USE}" # Set the final DOMAIN variable
            generated_values["USER_DOMAIN_NAME"]="${DOMAIN}" # Using USER_DOMAIN_NAME
            log_info "Domain set to '${DOMAIN}'. It will be saved in .env."
            break # Confirmed, exit loop
        fi
    done
fi

# Prompt for user email
log_subheader "Email Configuration"
if [[ -z "${existing_env_vars[LETSENCRYPT_EMAIL]}" ]]; then
    wt_msg "Email Required" "Please enter your email address. It will be used for logins and Let's Encrypt SSL."
fi

if [[ -n "${existing_env_vars[LETSENCRYPT_EMAIL]}" ]]; then
    USER_EMAIL="${existing_env_vars[LETSENCRYPT_EMAIL]}"
else
    while true; do
        USER_EMAIL=$(wt_input "Email" "Enter your email address." "") || true

        # Validate email input
        if [[ -z "${USER_EMAIL}" ]]; then
            wt_msg "Validation" "Email cannot be empty."
            continue
        fi

        # Basic email format validation
        if [[ ! "${USER_EMAIL}" =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]]; then
            wt_msg "Validation" "Warning: Email format appears to be invalid: '${USER_EMAIL}'"
        fi
        if wt_yesno "Confirm Email" "Use '${USER_EMAIL}' as your email?" "yes"; then
            break # Confirmed, exit loop
        fi
    done
fi



log_subheader "Secret Generation"
log_info "Generating secrets and creating .env file..."

# --- Helper Functions ---
# Note: gen_random, gen_password, gen_hex, gen_base64 are now in utils.sh

# Function to update or add a variable to the .env file
# Usage: _update_or_add_env_var "VAR_NAME" "var_value"
# An empty var_value removes the line from .env entirely (the preserve block
# above relies on running before calls that do this).
_update_or_add_env_var() {
    local var_name="$1"
    local var_value="$2"
    local tmp_env_file

    tmp_env_file=$(mktemp)
    # Ensure temp file is cleaned up if this function exits unexpectedly (though trap in main script should also cover)
    # trap 'rm -f "$tmp_env_file"' EXIT

    if [[ -f "${OUTPUT_FILE}" ]]; then
        grep -v -E "^${var_name}=" "${OUTPUT_FILE}" > "${tmp_env_file}" || true # Allow grep to not find anything
    else
        touch "${tmp_env_file}" # Create empty temp if output file doesn't exist yet
    fi

    if [[ -n "${var_value}" ]]; then
        # Use single quotes for values containing $ (like bcrypt hashes) to prevent variable expansion
        # Use double quotes for everything else
        if [[ "${var_value}" == *'$'* ]]; then
            echo "${var_name}='${var_value}'" >> "${tmp_env_file}"
        else
            echo "${var_name}=\"${var_value}\"" >> "${tmp_env_file}"
        fi
    fi
    mv "${tmp_env_file}" "${OUTPUT_FILE}"
    # trap - EXIT # Remove specific trap for this temp file if desired, or let main script's trap handle it.
}

# Note: generate_bcrypt_hash() is now in utils.sh

# --- Main Logic ---

if [[ ! -f "${TEMPLATE_FILE}" ]]; then
    log_error "Template file not found at ${TEMPLATE_FILE}"
    exit 1
fi

# Pre-populate generated_values with non-empty values from existing_env_vars
for key_from_existing in "${!existing_env_vars[@]}"; do
    if [[ -n "${existing_env_vars[${key_from_existing}]}" ]]; then
        generated_values["${key_from_existing}"]="${existing_env_vars[${key_from_existing}]}"
    fi
done

# Store user input values (potentially overwriting if user was re-prompted and gave new input)
# Assign user email to all EMAIL_VARS
for var in "${EMAIL_VARS[@]}"; do
    generated_values["${var}"]="${USER_EMAIL}"
done

# Database names for backward compatibility
# New installations: use service-specific databases (postiz, waha, lightrag)
# Upgrades: use 'postgres' to preserve existing data
DB_MIGRATION_VARS=("POSTIZ_DB_NAME" "WAHA_DB_NAME" "LIGHTRAG_DB_NAME")

for var in "${DB_MIGRATION_VARS[@]}"; do
    if [[ -z "${existing_env_vars[${var}]}" ]]; then
        # Variable not in existing .env
        if [[ ${#existing_env_vars[@]} -gt 0 ]]; then
            # This is an upgrade - .env exists but var is missing
            # Use 'postgres' for backward compatibility
            generated_values["${var}"]="postgres"
        else
            # New installation - use service name
            case "${var}" in
                "POSTIZ_DB_NAME")  generated_values["${var}"]="postiz" ;;
                "WAHA_DB_NAME")    generated_values["${var}"]="waha" ;;
                "LIGHTRAG_DB_NAME") generated_values["${var}"]="lightrag" ;;
                *) ;;
            esac
        fi
    fi
done

# Open WebUI storage backend - new installations only (issue #105)
# New installations: the stack's shared PostgreSQL, which handles concurrent
#   writes and removes the "database is locked" failures SQLite produces.
# Upgrades: keep SQLite. Open WebUI does not migrate data between backends, so
#   flipping this on an existing install would present an empty UI while the
#   old chats stayed in webui.db inside the open-webui volume. Opting in is a
#   documented manual step - see docs/open-webui-postgres.md.
if [[ -z "${existing_env_vars[OPEN_WEBUI_DATABASE]}" ]]; then
    if [[ ${#existing_env_vars[@]} -gt 0 ]]; then
        generated_values["OPEN_WEBUI_DATABASE"]="sqlite"
    else
        generated_values["OPEN_WEBUI_DATABASE"]="postgres"
    fi
fi

# On upgrade, copy the key the existing Open WebUI container uses into .env before 'down' removes it
# (it lived in the container layer). An unreadable key or Docker stops here; no container means a new key.
if [[ -z "${existing_env_vars[WEBUI_SECRET_KEY]}" && ${#existing_env_vars[@]} -gt 0 ]]; then
    WEBUI_KEY_LOST_HINT="Set WEBUI_SECRET_KEY in .env by hand and re-run; the current key is in /app/backend/.webui_secret_key inside the open-webui container. If it is lost, any new random value works: users sign in again, and with MFA enrolled the stored MFA secrets must be cleared (see the 1.18.0 entry in CHANGELOG.md)."
    # A failed inspect cannot tell a missing container from an unreachable daemon
    if ! docker info >/dev/null 2>&1; then
        log_error "Docker is not reachable, so the Open WebUI secret key cannot be read from the open-webui container. Start Docker and re-run."
        exit 1
    fi
    if docker container inspect open-webui >/dev/null 2>&1; then
        webui_key=$(docker container inspect open-webui --format '{{range .Config.Env}}{{println .}}{{end}}' | sed -n 's/^WEBUI_SECRET_KEY=//p' || true)
        if [[ -z "${webui_key}" ]]; then
            webui_key_file=$(mktemp)
            TEMP_FILES+=("${webui_key_file}")
            if ! docker cp open-webui:/app/backend/.webui_secret_key "${webui_key_file}" >/dev/null; then
                log_error "Could not read the Open WebUI secret key from the open-webui container. ${WEBUI_KEY_LOST_HINT}"
                exit 1
            fi
            webui_key=$(< "${webui_key_file}")
            rm -f "${webui_key_file}"
        fi
        if ! [[ "${webui_key}" =~ ^[A-Za-z0-9+/=_-]+$ ]]; then
            log_error "The open-webui container's secret key has an unexpected format and cannot be written to .env as is. ${WEBUI_KEY_LOST_HINT}"
            exit 1
        fi
        generated_values["WEBUI_SECRET_KEY"]="${webui_key}"
        log_info "Copied the Open WebUI secret key from the open-webui container into .env (WEBUI_SECRET_KEY)."
    elif [[ ",${existing_env_vars[COMPOSE_PROFILES]// /}," == *",open-webui,"* ]]; then
        log_warning "open-webui is enabled but its container no longer exists, so its secret key is gone. A new WEBUI_SECRET_KEY is generated: users sign in again, and with MFA enrolled the stored MFA secrets must be cleared (see the 1.18.0 entry in CHANGELOG.md)."
    fi
fi

# IMGPROXY_ENABLE_WEBP_DETECTION was renamed upstream to IMGPROXY_AUTO_WEBP
if [[ -z "${existing_env_vars[IMGPROXY_AUTO_WEBP]}" && -n "${existing_env_vars[IMGPROXY_ENABLE_WEBP_DETECTION]}" ]]; then
    generated_values["IMGPROXY_AUTO_WEBP"]="${existing_env_vars[IMGPROXY_ENABLE_WEBP_DETECTION]}"
fi
# The old name is no longer read by anything; keep it out of the preserved section
unset 'existing_env_vars[IMGPROXY_ENABLE_WEBP_DETECTION]'

# Create a temporary file for processing
TMP_ENV_FILE=$(mktemp)
TEMP_FILES+=("${TMP_ENV_FILE}")

# Track whether our custom variables were found in the template
declare -A found_vars
for var in "${USER_INPUT_VARS[@]}"; do
    found_vars["${var}"]=0
done

# Read template, substitute domain, generate initial values
while IFS= read -r line || [[ -n "${line}" ]]; do
    # Substitute domain placeholder
    processed_line=${line//"${DOMAIN_PLACEHOLDER}"/"${DOMAIN}"}

    # Check if it's a variable assignment line (non-empty, not comment, contains '=')
    if [[ -n "${processed_line}" && ! "${processed_line}" =~ ^[[:space:]]*# && "${processed_line}" == *"="* ]]; then
        varName=$(echo "${processed_line}" | { cut -d'=' -f1 || true; } | xargs) # Trim whitespace
        currentValue=$(echo "${processed_line}" | cut -d'=' -f2-)

        # If already have a non-empty value from existing .env or prior generation/user input, use it
        if [[ -n "${generated_values[${varName}]}" ]]; then
            processed_line="${varName}=\"${generated_values[${varName}]}\""
        # Check if this is one of our user-input derived variables that might not have a value yet
        # (e.g. OPENAI_API_KEY if user left it blank). These are handled by `found_vars` later if needed.
        # Or, if variable needs generation AND is not already populated (or is empty) in generated_values
        elif [[ -n ${VARS_TO_GENERATE[${varName}]+_} && -z "${generated_values[${varName}]}" ]]; then
            IFS=':' read -r type length <<< "${VARS_TO_GENERATE[${varName}]}"
            newValue=""
            case "${type}" in
                password|alphanum) newValue=$(gen_password "${length}") ;;
                secret|base64) newValue=$(gen_base64 "${length}") ;;
                hex) newValue=$(gen_hex "${length}") ;;
                langfuse_pk) newValue="pk-lf-$(gen_hex "${length}")" ;;
                langfuse_sk) newValue="sk-lf-$(gen_hex "${length}")" ;;
                fixed) newValue="${length}" ;; # Handle fixed type
                *) log_warning "Unknown generation type '${type}' for ${varName}" ;;
            esac

            if [[ -n "${newValue}" ]]; then
                processed_line="${varName}=\"${newValue}\"" # Quote generated values
                generated_values["${varName}"]="${newValue}"    # Store newly generated
            else
                # Keep original line structure but ensure value is empty if generation failed
                # but it was in VARS_TO_GENERATE
                processed_line="${varName}=\""
                generated_values["${varName}"]="" # Explicitly mark as empty in generated_values
            fi
        # For variables from the template that are not in VARS_TO_GENERATE and not already in generated_values
        # store their template value if it's a direct assignment (not a ${...} substitution)
        # This allows them to be used in later ${VAR} substitutions if they are referenced.
        else
            # This 'else' block is for lines from template not covered by existing values or VARS_TO_GENERATE.
            # Check if it is one of the user input vars - these are handled by found_vars later if not in template.
            is_user_input_var=0 # Reset for each line
            for uivar in "${USER_INPUT_VARS[@]}"; do
                if [[ "${varName}" == "${uivar}" ]]; then
                    is_user_input_var=1
                    # Mark as found if it's in template, value taken from generated_values if already set or blank
                    found_vars["${varName}"]=1 
                    if [[ -n ${generated_values[${varName}]+_} ]]; then # if it was set (even to empty by user)
                        processed_line="${varName}=\"${generated_values[${varName}]}\""
                    else # Not set in generated_values, keep template's default if any, or make it empty
                        if [[ "${currentValue}" == "\${"* || -z "${currentValue}" ]]; then
                            processed_line="${varName}=\"\""
                        else # template has a default simple value
                            processed_line="${varName}=\"${currentValue}\"" # Use template's default, and quote it
                        fi
                    fi
                    break
                fi
            done

            if [[ ${is_user_input_var} -eq 0 ]]; then # Not a user input var, not in VARS_TO_GENERATE, not in existing
                trimmed_value=$(echo "${currentValue}" | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")
                if [[ -n "${varName}" && -n "${trimmed_value}" && "${trimmed_value}" != "\${"* ]]; then
                    # Only store if not already in generated_values and not a placeholder reference
                    if [[ -z "${generated_values[${varName}]}" ]]; then
                        generated_values["${varName}"]="${trimmed_value}"
                    fi
                fi
                # processed_line remains as is (from template, after domain sub) for these cases
            fi
        fi
    fi
    echo "${processed_line}" >> "${TMP_ENV_FILE}"
done < "${TEMPLATE_FILE}"

# Generate placeholder Supabase keys (always generate these)

# Function to create a JWT token
create_jwt() {
    local role=$1
    local jwt_secret=$2
    local now
    now=$(date +%s)
    local exp=$((now + 315360000)) # 10 years from now (seconds)
    
    # Create header (alg=HS256, typ=JWT)
    local header='{"alg":"HS256","typ":"JWT"}'
    # Create payload with role, issued at time, and expiry
    local payload="{\"role\":\"${role}\",\"iss\":\"supabase\",\"iat\":${now},\"exp\":${exp}}"
    
    # Base64url encode header and payload
    local b64_header
    b64_header=$(echo -n "${header}" | base64 -w 0 | tr '/+' '_-' | tr -d '=' || true)
    local b64_payload
    b64_payload=$(echo -n "${payload}" | base64 -w 0 | tr '/+' '_-' | tr -d '=' || true)
    
    # Create signature
    local signature_input="${b64_header}.${b64_payload}"
    local signature
    signature=$(echo -n "${signature_input}" | openssl dgst -sha256 -hmac "${jwt_secret}" -binary | base64 -w 0 | tr '/+' '_-' | tr -d '=' || true)
    
    # Combine to form JWT
    echo -n "${b64_header}.${b64_payload}.${signature}" # Use echo -n to avoid trailing newline
}

# Get JWT secret from previously generated values
JWT_SECRET_TO_USE="${generated_values["JWT_SECRET"]}"

if [[ -z "${JWT_SECRET_TO_USE}" ]]; then
    # This should ideally have been generated by VARS_TO_GENERATE if it was missing
    # and JWT_SECRET is in VARS_TO_GENERATE. For safety, generate if truly empty.
    log_warning "JWT_SECRET was empty, attempting to generate it now."
    # Assuming JWT_SECRET definition is 'base64:64'
    JWT_SECRET_TO_USE=$(gen_base64 64)
    generated_values["JWT_SECRET"]="${JWT_SECRET_TO_USE}"
fi

# Generate the actual JWT tokens using the JWT_SECRET_TO_USE, if not already set
if [[ -z "${generated_values[ANON_KEY]}" ]]; then
    generated_values["ANON_KEY"]=$(create_jwt "anon" "${JWT_SECRET_TO_USE}")
fi

if [[ -z "${generated_values[SERVICE_ROLE_KEY]}" ]]; then
    generated_values["SERVICE_ROLE_KEY"]=$(create_jwt "service_role" "${JWT_SECRET_TO_USE}")
fi

# Add any custom variables that weren't found in the template
for var in "${USER_INPUT_VARS[@]}"; do
    if [[ ${found_vars["${var}"]} -eq 0 && -n ${generated_values[${var}]+_} ]]; then
        # Before appending, check if it's already in TMP_ENV_FILE to avoid duplicates
        if ! grep -q -E "^${var}=" "${TMP_ENV_FILE}"; then
            echo "${var}=\"${generated_values[${var}]}\"" >> "${TMP_ENV_FILE}" # Ensure quoting
        fi
    fi
done

# --- WAHA API KEY (sha512) --- (moved after .env write to avoid overwrite)

# Hash basic-auth passwords before .env is rewritten, so a failure leaves it untouched
for service in "${SERVICES_NEEDING_HASH[@]}"; do
    hash_var="${service}_PASSWORD_HASH"
    plain_pass="${generated_values[${service}_PASSWORD]}"
    if [[ -z "${generated_values[${hash_var}]}" && -n "${plain_pass}" ]]; then
        new_hash=$(generate_bcrypt_hash "${plain_pass}") || new_hash=""
        if [[ -z "${new_hash}" ]]; then
            # An empty hash would either break Caddy config parsing (username
            # without hash) or silently lock the service behind a deny-all
            log_error "Failed to generate bcrypt hash for ${service} with ${CADDY_HASH_IMAGE} (see the error above). .env was not changed; fix the cause and re-run."
            exit 1
        fi
        generated_values["${hash_var}"]="${new_hash}"
    fi
done

# Second pass: Substitute generated values referenced like ${VAR}
# We'll process the substitutions line by line to avoid escaping issues

# Copy the temporary file to the output
cp "${TMP_ENV_FILE}" "${OUTPUT_FILE}"

log_info "Applying variable substitutions..."

# Process each generated value
for key in "${!generated_values[@]}"; do
    value="${generated_values[${key}]}"
    
    # Create a temporary file for this value to avoid escaping issues
    value_file=$(mktemp)
    echo -n "${value}" > "${value_file}"
    
    # Create a new temporary file for the output
    new_output=$(mktemp)
    
    # Process each line in the file
    while IFS= read -r line; do
        # Replace ${KEY} format
        if [[ "${line}" == *"\${${key}}"* ]]; then
            placeholder="\${${key}}"
            replacement=$(cat "${value_file}")
            line="${line//${placeholder}/${replacement}}"
        fi
        
        # Replace $KEY format
        if [[ "${line}" == *"$"${key}* ]]; then
            placeholder="$"${key}
            replacement=$(cat "${value_file}")
            line="${line//${placeholder}/${replacement}}"
        fi
        
        # Handle specific cases
        if [[ "${key}" == "ANON_KEY" && "${line}" == "ANON_KEY="* ]]; then
            line="ANON_KEY=\"$(cat "${value_file}")\""
        fi
        
        if [[ "${key}" == "SERVICE_ROLE_KEY" && "${line}" == "SERVICE_ROLE_KEY="* ]]; then
            line="SERVICE_ROLE_KEY=\"$(cat "${value_file}")\""
        fi
        
        if [[ "${key}" == "ANON_KEY" && "${line}" == "SUPABASE_ANON_KEY="* ]]; then
            line="SUPABASE_ANON_KEY=\"$(cat "${value_file}")\""
        fi
        
        if [[ "${key}" == "SERVICE_ROLE_KEY" && "${line}" == "SUPABASE_SERVICE_ROLE_KEY="* ]]; then
            line="SUPABASE_SERVICE_ROLE_KEY=\"$(cat "${value_file}")\""
        fi
        
        if [[ "${key}" == "JWT_SECRET" && "${line}" == "SUPABASE_JWT_SECRET="* ]]; then
            line="SUPABASE_JWT_SECRET=\"$(cat "${value_file}")\""
        fi
        
        if [[ "${key}" == "POSTGRES_PASSWORD" && "${line}" == "SUPABASE_POSTGRES_PASSWORD="* ]]; then
            line="SUPABASE_POSTGRES_PASSWORD=\"$(cat "${value_file}")\""
        fi
        
        # Write the processed line to the new file
        echo "${line}" >> "${new_output}"
    done < "${OUTPUT_FILE}"
    
    # Replace the output file with the new version
    mv "${new_output}" "${OUTPUT_FILE}"
    
    # Clean up
    rm -f "${value_file}"
done

# --- Preserve variables not present in the template ---
# Variables that exist in the current .env but were not written by the template
# pass above (custom user variables, uncommented opt-ins like SCARF_ANALYTICS,
# INSTALLATION_ID from telemetry.sh) would otherwise be silently dropped.
# Variables of services removed from the stack (e.g. HERMES_*) also land here
# and stay until the user deletes them.
# Append them under a marked section. The whole .env was regenerated from the
# template above, so the previous run's section is already gone and repeated
# updates never duplicate entries. This block must run before the WAHA/GOST/hash
# blocks below: they intentionally remove some variables (e.g. GOST_PROXY_URL
# when the gost profile is disabled), and running after them would re-append
# the removed values.
preserved_header_written=0
while IFS= read -r varName; do
    # Only preserve valid variable names, and say so - silently dropping a
    # variable is the exact bug this block exists to fix
    if ! [[ "${varName}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        log_warning "Not preserving .env line with unsupported variable name: '${varName}' (re-add it manually if needed)"
        continue
    fi
    if ! grep -q "^${varName}=" "${OUTPUT_FILE}"; then
        if [[ ${preserved_header_written} -eq 0 ]]; then
            {
                echo ""
                echo "# --- Preserved user variables (not in template) ---"
                echo "# Note: the installer also re-appends its own managed variables below this line"
            } >> "${OUTPUT_FILE}"
            preserved_header_written=1
        fi
        varValue="${existing_env_vars[${varName}]}"
        # Use single quotes for values containing $ (like bcrypt hashes) to
        # prevent variable expansion, same as _update_or_add_env_var
        if [[ "${varValue}" == *'$'* ]]; then
            echo "${varName}='${varValue//\'/\'\\\'\'}'" >> "${OUTPUT_FILE}"
        else
            echo "${varName}=\"${varValue//\"/\\\"}\"" >> "${OUTPUT_FILE}"
        fi
        log_info "Preserved variable not present in template: ${varName}"
    fi
done < <(printf '%s\n' "${!existing_env_vars[@]}" | sort || true)

# --- WAHA API KEY (sha512) --- ensure after .env write/substitutions ---
# Generate plaintext API key if missing, then compute sha512:HEX and store in WAHA_API_KEY
if [[ -z "${generated_values[WAHA_API_KEY_PLAIN]}" ]]; then
    generated_values[WAHA_API_KEY_PLAIN]="$(gen_base64 48 | tr -d '\n' | tr '/+' 'AZ' || true)"
fi

PLAINTEXT_KEY="${generated_values[WAHA_API_KEY_PLAIN]}"
if [[ -n "${PLAINTEXT_KEY}" ]]; then
    SHA_HEX="$(printf "%s" "${PLAINTEXT_KEY}" | openssl dgst -sha512 | awk '{print $2}' || true)"
    if [[ -n "${SHA_HEX}" ]]; then
        generated_values[WAHA_API_KEY]="sha512:${SHA_HEX}"
    fi
fi

_update_or_add_env_var "WAHA_API_KEY_PLAIN" "${generated_values[WAHA_API_KEY_PLAIN]}"
_update_or_add_env_var "WAHA_API_KEY" "${generated_values[WAHA_API_KEY]}"

# Generate GOST_PROXY_URL if gost profile is active
if is_profile_active "gost"; then
    if [[ -n "${generated_values[GOST_PASSWORD]}" && -n "${generated_values[GOST_USERNAME]}" ]]; then
        generated_values["GOST_PROXY_URL"]="http://${generated_values[GOST_USERNAME]}:${generated_values[GOST_PASSWORD]}@gost:8080"
        _update_or_add_env_var "GOST_PROXY_URL" "${generated_values[GOST_PROXY_URL]}"
    fi
else
    # Clear proxy URL if gost is not active
    _update_or_add_env_var "GOST_PROXY_URL" ""
fi

# Update GOST_NO_PROXY from template to ensure all internal services are included
# This overwrites user's value to guarantee new services added in updates are included
template_no_proxy=$(grep -E "^GOST_NO_PROXY=" "${TEMPLATE_FILE}" 2>/dev/null | cut -d'=' -f2- | tr -d '"' || echo "")
if [[ -n "${template_no_proxy}" ]]; then
    _update_or_add_env_var "GOST_NO_PROXY" "${template_no_proxy}"
fi

for service in "${SERVICES_NEEDING_HASH[@]}"; do
    _update_or_add_env_var "${service}_PASSWORD_HASH" "${generated_values[${service}_PASSWORD_HASH]}"
done

log_success ".env file generated successfully in the project root (${OUTPUT_FILE})."

# Save installation ID for telemetry correlation
save_installation_id "${OUTPUT_FILE}"

# Cleanup any .bak files
cleanup_bak_files "${PROJECT_ROOT}"

exit 0
