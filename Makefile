.PHONY: help install update update-preview pull git-pull clean clean-all logs status monitor restart stop start show-restarts doctor switch-beta switch-stable import setup-tls openclaw lint test hooks

PROJECT_NAME := localai

help:
	@echo "Selfhost AI - Available commands:"
	@echo ""
	@echo "  make install           Full installation"
	@echo "  make update            Update system and services (resets to origin)"
	@echo "  make update-preview    Preview available updates (dry-run)"
	@echo "  make pull              Pull prebuilt images only (then: make restart)"
	@echo "  make git-pull          Update for forks (merges from upstream)"
	@echo "  make clean             Remove unused Docker resources (preserves data)"
	@echo "  make clean-all         Remove ALL Docker resources including data (DANGEROUS)"
	@echo ""
	@echo "  make logs              View logs (all services)"
	@echo "  make logs s=<service>  View logs for specific service"
	@echo "  make status            Show container status"
	@echo "  make monitor           Live CPU/memory monitoring"
	@echo "  make restart           Restart all services"
	@echo "  make stop              Stop all services"
	@echo "  make start             Start all services"
	@echo "  make show-restarts     Show restart count per container"
	@echo "  make doctor            Run system diagnostics"
	@echo "  make import            Import n8n workflows from backup"
	@echo "  make import n=10       Import first N workflows only"
	@echo "  make setup-tls         Configure custom TLS certificates"
	@echo "  make openclaw a=\"...\"  Run an OpenClaw CLI command (e.g. a=\"pairing list telegram\")"
	@echo ""
	@echo "  make switch-beta       Switch to beta (develop branch)"
	@echo "  make switch-stable     Switch to stable (main branch)"

install:
	sudo bash ./scripts/install.sh

update:
	sudo bash ./scripts/update.sh

update-preview:
	bash ./scripts/update_preview.sh

pull:
	bash ./scripts/pull_images.sh

git-pull:
	sudo GIT_MODE=merge bash ./scripts/update.sh

clean:
	sudo bash ./scripts/docker_cleanup.sh

clean-all:
	@echo "WARNING: This will delete ALL Docker resources including application data!"
	@echo "Press Ctrl+C to cancel, or wait 10 seconds to continue..."
	@sleep 10
	docker system prune -a --volumes -f

logs:
ifdef s
	docker compose -p $(PROJECT_NAME) logs -f --tail=200 $(s)
else
	docker compose -p $(PROJECT_NAME) logs -f --tail=100
endif

status:
	docker compose -p $(PROJECT_NAME) ps

monitor:
	docker stats

restart:
	bash ./scripts/restart.sh

stop:
	docker compose -p $(PROJECT_NAME) stop

start:
	docker compose -p $(PROJECT_NAME) start

show-restarts:
	@docker ps -q | while read id; do \
		name=$$(docker inspect --format '{{.Name}}' $$id | sed 's/^\/\(.*\)/\1/'); \
		restarts=$$(docker inspect --format '{{.RestartCount}}' $$id); \
		echo "$$name restarted $$restarts times"; \
	done

doctor:
	bash ./scripts/doctor.sh

switch-beta:
	git restore docker-compose.yml
	git checkout develop
	sudo bash ./scripts/update.sh

switch-stable:
	git restore docker-compose.yml
	git checkout main
	sudo bash ./scripts/update.sh

import:
ifdef n
	docker compose -p $(PROJECT_NAME) run --rm -e FORCE_IMPORT=true -e IMPORT_LIMIT=$(n) n8n-import
else
	docker compose -p $(PROJECT_NAME) run --rm -e FORCE_IMPORT=true n8n-import
endif

setup-tls:
	bash ./scripts/setup_custom_tls.sh

openclaw:
	docker exec -it openclaw node dist/index.js $(a)

lint:
	@st=0; for f in scripts/*.sh openclaw/init.sh; do \
		case "$$(head -n 1 "$$f")" in *bash*) bash -n "$$f" ;; *) sh -n "$$f" ;; esac || st=1; \
	done; \
	if command -v shellcheck >/dev/null 2>&1; then \
		list=$$(mktemp) || exit 1; \
		if ! git ls-files -z --cached --others --exclude-standard -- '*.sh' .githooks/pre-commit >"$$list"; then \
			echo "lint: git ls-files failed, ShellCheck did not run" >&2; st=1; \
		elif [ ! -s "$$list" ]; then \
			echo "lint: git ls-files listed no shell scripts, ShellCheck did not run" >&2; st=1; \
		else \
			xargs -0 -n 1 -P "$$(getconf _NPROCESSORS_ONLN)" \
				sh -c '[ ! -e "$$1" ] || shellcheck -f gcc "$$1"' sh <"$$list" || st=1; \
		fi; \
		rm -f "$$list"; \
	else \
		echo "shellcheck not found: brew install shellcheck (macOS) or sudo apt install shellcheck" >&2; st=1; \
	fi; exit $$st

test:
	docker compose -p $(PROJECT_NAME) config --quiet

hooks:
	git config core.hooksPath .githooks
