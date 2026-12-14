# URL Shortener — развёртывание

Вся система сервиса сокращения ссылок одной командой: четыре сервиса из
опубликованных образов GHCR и инфраструктура для них. Сквозные тесты
проверяют, что зафиксированные версии сервисов работают вместе.

Сервисы собираются и выпускаются в своих репозиториях. Здесь они не
собираются, а только **запускаются по версиям**.

| Сервис | Репозиторий | Версия |
| --- | --- | --- |
| Frontend (Vue.js + nginx) | [url-shortener-frontend](https://github.com/url-shortener-team/url-shortener-frontend) | `0.4.0` |
| Auth Service (FastAPI) | [url-shortener-auth](https://github.com/url-shortener-team/url-shortener-auth) | `0.4.0` |
| Link Service (FastAPI) | [url-shortener-link](https://github.com/url-shortener-team/url-shortener-link) | `0.3.0` |
| Redirect Service (Go) | [url-shortener-redirect](https://github.com/url-shortener-team/url-shortener-redirect) | `0.1.0` |

Версии зафиксированы в [compose.yaml](compose.yaml).

## Схема

```
 браузер ──► :8080 frontend (nginx) ──┬─ /api/v1/auth, /api/v1/api-keys ─► auth ──► postgres (схема auth)
                                      └─ /api/v1/links ──────────────────► link ──► postgres (схема links)
                                                                            ▲   ◄── rabbitmq (очередь link-service.visits)
                                                       authorize (внутр.)   │             ▲
 браузер ──► :8081 edge (nginx) ── /{code}, /{code}/unlock ──► redirect ────┘ redis      │ событие link.visited
                                                                  └──────────────────────┘
```

| Адрес | Что там |
| --- | --- |
| http://localhost:8080 | Приложение: интерфейс и API (`/api/v1/…`) |
| http://localhost:8081/{short_code} | Короткие ссылки |
| http://localhost:15672 | Панель RabbitMQ, пользователь `admin`, пароль — `RABBITMQ_ADMIN_PASSWORD` из `.env` |

Наружу открыты только эти порты, и только на `127.0.0.1`:

- служебные пути Redirect `/_/…` закрыты на edge;
- внутренние API `/internal/…` Auth и Link не публикуются вовсе;
- PostgreSQL, Redis, Auth, Link и Redirect доступны только внутри сети compose.

## Запуск

Нужны Docker с Compose v2, `openssl`, для тестов — `curl` и `jq`.

1. **Доступ к образам.** Пакеты в GHCR приватные: нужен GitHub-токен с правом
   `read:packages` и доступ к пакетам организации.

   ```bash
   gh auth refresh -h github.com -s read:packages      # один раз
   gh auth token | docker login ghcr.io -u <github-login> --password-stdin
   ```

2. **Секреты.** Скрипт создаёт `.env` со случайными паролями, токенами между
   сервисами и парой ключей JWT. Файл в git не попадает.

   ```bash
   ./scripts/init-env.sh
   ```

3. **Старт.**

   ```bash
   docker compose up -d --wait
   ```

   Порядок старта задан зависимостями:
   1. PostgreSQL, Redis и RabbitMQ;
   2. роли БД и пользователи RabbitMQ;
   3. миграции Link (Auth применяет свои при старте);
   4. Auth, Link и Redirect;
   5. frontend и edge.

4. **Проверка.**

   ```bash
   ./tests/e2e.sh
   ```

Откройте http://localhost:8080, зарегистрируйтесь и создайте ссылку: её
`short_url` будет вида `http://localhost:8081/<code>`.

Остановка: `docker compose down`. Остановка с удалением данных (БД, очереди):
`docker compose down -v`.

Вход через GitHub работает, только если в `.env` заданы `GITHUB_CLIENT_ID`
и `GITHUB_CLIENT_SECRET` настоящего OAuth App. Его callback —
`http://localhost:8080/api/v1/auth/github/callback`.

## Секреты и доступы

| Переменная `.env` | Кому | Назначение |
| --- | --- | --- |
| `POSTGRES_PASSWORD` | postgres | Суперпользователь, только для инициализации |
| `AUTH_DB_PASSWORD`, `LINK_DB_PASSWORD` | auth, link | Отдельная роль БД на сервис; каждая создаёт только свою схему |
| `JWT_PRIVATE_KEY`, `JWT_PUBLIC_KEY` | auth; link | Auth подписывает токены, Link проверяет |
| `AUTH_LINK_TOKEN` | auth, link | `INTERNAL_SERVICE_TOKEN` обоих: проверка API-ключей Link → Auth |
| `REDIRECT_LINK_TOKEN` | link, redirect | `REDIRECT_SERVICE_TOKEN` Link = `INTERNAL_SERVICE_TOKEN` Redirect |
| `RABBITMQ_REDIRECT_PASSWORD`, `RABBITMQ_LINK_PASSWORD` | redirect, link | Отдельный пользователь RabbitMQ на сервис |
| `RABBITMQ_ADMIN_PASSWORD` | rabbitmq | Администратор и панель управления |
| `GITHUB_SESSION_SECRET_KEY` | auth | Подпись cookie входа через GitHub |

Права в RabbitMQ ([rabbitmq/setup.sh](rabbitmq/setup.sh)) минимальные:

| Пользователь | Права |
| --- | --- |
| `redirect` | Объявлять exchange `link.events` и публиковать в него. Читать ничего не может |
| `link` | Работать только с `link.events` и своими очередями `link-service.visits*`, включая DLQ |

**IP клиента.** Redirect ограничивает перебор паролей по IP. Сервис стоит за
edge, поэтому доверяет `X-Forwarded-For` только с адреса edge
(`TRUSTED_PROXIES` = `EDGE_IP`). Если подсеть `172.31.250.0/24` занята,
задайте в `.env` другие `STACK_SUBNET` и `EDGE_IP`.

## Сквозные тесты

[tests/e2e.sh](tests/e2e.sh) работает только через публичные адреса, как
браузер. Каждый запуск создаёт своего пользователя и свои ссылки, поэтому
тест можно повторять на том же стеке.

| Группа | Что проверяется |
| --- | --- |
| Входы | Приложение отвечает; `/_/…` Redirect и `/internal/…` Link снаружи недоступны |
| Auth | Регистрация и вход с CSRF-заголовками, выдача токена |
| Link + Redirect | `short_url` указывает на хост коротких ссылок; 302, HEAD → 405, неизвестный код → 404 |
| Пароль | Форма, неверный пароль → 401, верный → 302 |
| Отзыв и лимит | 410 сразу после отзыва; `max_uses=5` при 40 параллельных переходах — ровно 5 × 302 |
| Перебор | 5-й неверный пароль → 429, после этого блокируется даже верный |
| Статистика | Переходы доходят через RabbitMQ до Link: аналитика и `use_count` совпадают |

## CI

[ci.yaml](.github/workflows/ci.yaml) выполняется на каждом PR, на push в
`main`, раз в сутки и вручную:

- **Lint** — `docker compose config` и ShellCheck скриптов;
- **End-to-end** — вход в GHCR встроенным `GITHUB_TOKEN`, загрузка образов,
  запуск стека, `tests/e2e.sh`; при ошибке выводятся состояние и логи
  контейнеров.

Чтобы CI мог скачать образы, у каждого пакета в GHCR должен быть доступ для
этого репозитория: Package settings → Manage Actions access → добавить
`url-shortener-deploy` с ролью Read. Это делает владелец пакета.

## Обновление версий

Сервис выпустил новую версию → PR в этот репозиторий:

1. В `compose.yaml` поменять тег образа (и версию в таблице выше).
2. Если сервису нужны новые переменные окружения, добавить их в `compose.yaml`
   и, для секретов, в [scripts/init-env.sh](scripts/init-env.sh).
3. CI поднимет стек с новой версией и прогонит сквозные тесты. Зелёный CI
   означает, что версии совместимы.

Новый сценарий, затрагивающий несколько сервисов, добавляется в
`tests/e2e.sh` в том же PR.

## Правила репозитория

- Работа по issue, ветка `<type>/issue<N>-<kebab-case>`.
- Заголовки PR — Conventional Commits на английском (проверяет job `PR title`).
- Слияние только squash, ветки после слияния не удаляются.
- Секреты, `.env` и личные данные не коммитятся.
- Документация на русском.

## Ограничения

Конфигурация рассчитана на локальный запуск и CI:

- HTTP без TLS, `COOKIE_SECURE=false`, порты только на `127.0.0.1`.

Для публичного развёртывания нужны:

- прокси с HTTPS перед портами 8080 и 8081 (свои домены для приложения и
  коротких ссылок);
- `COOKIE_SECURE=true`, а в `APP_URL` и `SHORT_URL_BASE` — адреса `https://…`;
- постоянные секреты вместо сгенерированных.

## Лицензия

[MIT](LICENSE)
