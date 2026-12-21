# Common commands for the URL Shortener stack. Run `make` to list them.
#
# First start:   make env login up test
# Daily:         make up / make logs s=link / make down

SHELL := bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

COMPOSE ?= docker compose
# Service for logs/restart/shell, e.g. `make logs s=redirect`.
s ?=

APP_URL ?= http://localhost:8080
SHORT_URL_BASE ?= http://localhost:8081
# Browsers for `make test-browser`; the tag must match tests/browser/package.json.
PLAYWRIGHT_IMAGE ?= mcr.microsoft.com/playwright:v1.66.1-noble
# Load test for `make test-load`: requests per second and measured duration
# (after a 10 s warm-up).
K6_IMAGE ?= grafana/k6:2.4.0
RATE ?= 50
DURATION ?= 60s

.PHONY: help
help: ## Show this list
	@echo "Usage: make <command> [s=<service>]"
	@echo
	@awk 'BEGIN {FS = ":.*## "} /^[a-z][a-z-]*:.*## / {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@echo
	@echo "Services: frontend auth link link-migrate redirect edge postgres redis rabbitmq rabbitmq-setup"

## ---- Setup

.PHONY: env
env: ## Generate .env with fresh secrets (once; refuses to overwrite)
	./scripts/init-env.sh

.PHONY: login
login: ## Log Docker in to GHCR with the GitHub CLI token (needs read:packages)
	@command -v gh > /dev/null || { echo "GitHub CLI (gh) is required: https://cli.github.com" >&2; exit 1; }
	@gh auth status 2>&1 | grep -q "read:packages" || { echo "Token lacks read:packages. Run: gh auth refresh -h github.com -s read:packages" >&2; exit 1; }
	gh auth token | docker login ghcr.io -u "$$(gh api user --jq .login)" --password-stdin

## ---- Stack

.PHONY: pull
pull: ## Download the pinned images
	$(COMPOSE) pull --quiet

.PHONY: up
up: .env ## Start the stack and wait until every service is healthy
	$(COMPOSE) up --detach --wait --wait-timeout 300
	@$(MAKE) --no-print-directory urls

.PHONY: down
down: ## Stop the stack, keep data
	$(COMPOSE) down

.PHONY: restart
restart: ## Restart the stack, or one service: make restart s=link
	$(COMPOSE) restart $(s)

.PHONY: ps
ps: ## Show services and their health
	@$(COMPOSE) ps --all --format 'table {{.Service}}\t{{.Status}}\t{{.Ports}}'

.PHONY: logs
logs: ## Follow logs of all services, or one: make logs s=redirect
	$(COMPOSE) logs --follow --tail 100 $(s)

.PHONY: shell
shell: ## Open a shell in a service: make shell s=postgres
	@test -n "$(s)" || { echo "Specify a service: make shell s=<service>" >&2; exit 1; }
	$(COMPOSE) exec $(s) sh

.PHONY: urls
urls: ## Print the addresses of the running stack
	@echo
	@echo "  App:          $(APP_URL)"
	@echo "  Short links:  $(SHORT_URL_BASE)/<short_code>"
	@echo "  RabbitMQ UI:  http://localhost:15672  (admin / RABBITMQ_ADMIN_PASSWORD from .env)"

.PHONY: versions
versions: ## Show the pinned service versions
	@$(COMPOSE) config --images | grep url-shortener- | sed 's|ghcr.io/url-shortener-team/||' | sort -u

## ---- Checks

.PHONY: test
test: ## Run end-to-end tests against the running stack
	APP_URL=$(APP_URL) SHORT_URL_BASE=$(SHORT_URL_BASE) ./tests/e2e.sh

.PHONY: test-browser
test-browser: ## Run browser tests (Chromium, WebKit, Firefox) in Docker
	docker run --rm --init --ipc=host --network host \
		-e APP_URL=$(APP_URL) -e SHORT_URL_BASE=$(SHORT_URL_BASE) -e NPM_CONFIG_UPDATE_NOTIFIER=false \
		-v "$(CURDIR)/tests/browser:/src:ro" $(PLAYWRIGHT_IMAGE) \
		sh -c 'cp -r /src /tmp/tests && cd /tmp/tests && npm ci --no-audit --no-fund --loglevel=error && node password-link.mjs'

.PHONY: test-load
test-load: ## Load test of redirects (k6 in Docker): p95 < 300 ms at RATE=50 per second
	docker run --rm --network host \
		-e APP_URL=$(APP_URL) -e SHORT_URL_BASE=$(SHORT_URL_BASE) -e RATE=$(RATE) -e DURATION=$(DURATION) \
		-v "$(CURDIR)/tests/load:/scripts:ro" $(K6_IMAGE) run --quiet /scripts/redirect.js

.PHONY: lint
lint: .env ## Validate compose.yaml and run ShellCheck on scripts
	$(COMPOSE) config --quiet
	shellcheck scripts/*.sh tests/*.sh rabbitmq/*.sh postgres/init/*.sh

## ---- Cleanup

.PHONY: clean
clean: ## Stop the stack and DELETE its data (database, queues)
	$(COMPOSE) down --volumes --remove-orphans

.PHONY: reset
reset: clean up ## Recreate the stack from scratch with empty data

.env:
	@echo ".env is missing: run 'make env' first." >&2
	@exit 1
