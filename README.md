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
| Link Service (FastAPI) | [url-shortener-link](https://github.com/url-shortener-team/url-shortener-link) | `0.4.0` |
| Redirect Service (Go) | [url-shortener-redirect](https://github.com/url-shortener-team/url-shortener-redirect) | `0.1.1` |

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

Link и Redirect используют общий Redis. Compose передаёт обоим сервисам
`REDIS_HOST=redis`. Менять `.env` не нужно. Link кэширует UUID ссылки по ключу
`link:code:<short_code>` на 5 минут. При каждом переходе Link проверяет
ограничения в PostgreSQL и продолжает работать при недоступности Redis.

## Запуск

Нужны Docker с Compose v2, `make`, `openssl`, GitHub CLI (`gh`), для тестов —
`curl` и `jq`.

Коротко, с нуля:

```bash
gh auth refresh -h github.com -s read:packages   # один раз: доступ к пакетам GHCR
make env login up test
```

По шагам:

1. **Секреты.** `make env` создаёт `.env` со случайными паролями, токенами
   между сервисами и парой ключей JWT. Файл в git не попадает; существующий
   `.env` не перезаписывается.

2. **Доступ к образам.** Пакеты в GHCR приватные. `make login` входит в
   `ghcr.io` токеном GitHub CLI; у токена должно быть право `read:packages`
   (команда выше), а у вас — доступ к пакетам организации.

3. **Старт.** `make up` поднимает стек, ждёт, пока все сервисы станут
   healthy, и печатает адреса.

   Порядок старта задан зависимостями:
   1. PostgreSQL, Redis и RabbitMQ;
   2. роли БД и пользователи RabbitMQ;
   3. миграции Link (Auth применяет свои при старте);
   4. Auth, Link и Redirect;
   5. frontend и edge.

4. **Проверка.** `make test` прогоняет сквозные тесты.

Откройте http://localhost:8080, зарегистрируйтесь и создайте ссылку: её
`short_url` будет вида `http://localhost:8081/<code>`.

## Команды

`make` без аргументов показывает список. Основные:

| Команда | Что делает |
| --- | --- |
| `make env` | Создать `.env` с секретами (один раз) |
| `make login` | Войти в GHCR токеном GitHub CLI |
| `make pull` | Скачать образы зафиксированных версий |
| `make up` | Запустить стек и дождаться готовности всех сервисов |
| `make down` | Остановить, данные сохранить |
| `make ps` | Состояние сервисов |
| `make logs` / `make logs s=redirect` | Логи всех сервисов или одного |
| `make restart s=link` | Перезапустить сервис (без `s` — весь стек) |
| `make shell s=postgres` | Shell внутри контейнера |
| `make urls` | Адреса запущенного стека |
| `make versions` | Зафиксированные версии сервисов |
| `make test` | Сквозные тесты |
| `make test-browser` | Браузерные тесты в Chromium, WebKit и Firefox (в Docker) |
| `make test-load` | Нагрузочный тест редиректов (k6 в Docker): p95 < 300 мс при 50 RPS |
| `make lint` | Проверка `compose.yaml` и ShellCheck скриптов |
| `make clean` | Остановить и **удалить данные** (БД, очереди) |
| `make reset` | `clean` + `up`: стек с нуля с пустыми данными |

Сервисы для `s=`: `frontend`, `auth`, `link`, `link-migrate`, `redirect`,
`edge`, `postgres`, `redis`, `rabbitmq`, `rabbitmq-setup`.

Типичные сценарии:

| Задача | Команды |
| --- | --- |
| Первый запуск | `make env login up test` |
| Обычная работа | `make up` … `make down` |
| Разобраться с проблемой | `make ps` → `make logs s=<сервис>` → `make restart s=<сервис>` |
| Начать с чистыми данными | `make reset` |

CI использует те же команды, поэтому Makefile проверяется на каждом PR.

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

[tests/e2e.sh](tests/e2e.sh) работает через публичные адреса, как браузер.
Исключение — одна проверка кэша Link: она пишет в Redis через
`docker compose exec`, поэтому скрипт запускается из этого репозитория.
Каждый запуск создаёт своего пользователя и свои ссылки, поэтому тест можно
повторять на том же стеке.

| Группа | Что проверяется |
| --- | --- |
| Входы | Приложение отвечает; `/_/…` Redirect и `/internal/…` Link снаружи недоступны |
| Auth | Регистрация и вход с CSRF-заголовками, выдача токена |
| Link + Redirect | `short_url` указывает на хост коротких ссылок; 302, HEAD → 405, неизвестный код → 404 |
| Пароль | Форма, неверный пароль → 401, верный → 302 |
| Отзыв и лимит | 410 сразу после отзыва; `max_uses=5` при 40 параллельных переходах — ровно 5 × 302 |
| Срок (TTL) | `ttl_seconds=3`: до истечения 302, после — 410 |
| Кэш Link | Кэш (`link:code:<short_code>` в Redis) прогрет переходом, затем: снижение `max_uses` → сразу 410; удаление → сразу 404; ссылка с тем же кодом ведёт на новый URL, даже если в Redis осталась запись удалённой ссылки |
| Параллельный unlock | Ссылка с паролем и `max_uses=3`, 20 параллельных верных паролей — ровно 3 × 302, остальные 410 |
| Перебор | 5-й неверный пароль → 429, после этого блокируется даже верный |
| Статистика | Переходы доходят через RabbitMQ до Link: аналитика и `use_count` совпадают |

### Нагрузочный тест

`make test-load` запускает [tests/load/redirect.js](tests/load/redirect.js) в
образе k6 (`--network host`). Тест создаёт ссылку без пароля и делает
`GET /{short_code}` через edge с постоянной частотой: 10 с прогрева (кэш Link
и соединения), затем замер. Измеряется сам ответ 302, переход на исходный URL
не выполняется.

Тест падает, если в фазе замера p95 ≥ 300 мс, хотя бы один ответ не 302 на
исходный URL или k6 не успел запустить запрос вовремя (`dropped_iterations`).

| Параметр | По умолчанию | Пример |
| --- | --- | --- |
| `RATE` | `50` | `make test-load RATE=150` — запросов в секунду |
| `DURATION` | `60s` | `make test-load DURATION=30s` — длительность замера |

В CI тест выполняется 30 с при 50 RPS как защита от регрессий. Результаты
замеров и конфигурация стенда — в
[docs/performance.md](https://github.com/url-shortener-team/url-shortener-redirect/blob/main/docs/performance.md)
Redirect Service.

### Браузерные тесты

curl не применяет `Content-Security-Policy` и другие правила браузера, поэтому
часть ошибок видна только в настоящем браузере. `make test-browser` запускает
[tests/browser](tests/browser) в образе Playwright: Chromium, WebKit и Firefox
уже внутри, на машине нужен только Docker. Контейнер работает в сети хоста
(`--network host`) и ходит на те же `APP_URL` и `SHORT_URL_BASE`.

| Проверка | Что проверяется |
| --- | --- |
| Ссылка с паролем | Открыть короткую ссылку, ввести пароль в форму, оказаться на исходном URL |

Исходный URL браузер отвечает сам, интернет не нужен. Версия Playwright
задана в двух местах и должна совпадать: `PLAYWRIGHT_IMAGE` в Makefile и
`tests/browser/package.json`.

## CI

[ci.yaml](.github/workflows/ci.yaml) выполняется на каждом PR, на push в
`main`, раз в сутки и вручную:

- **Lint** — `make lint`: `docker compose config` и ShellCheck скриптов;
- **End-to-end** — вход в GHCR встроенным `GITHUB_TOKEN`, загрузка каждого
  образа отдельно (в логе видно, к какому пакету нет доступа), `make up`,
  `make test`, `make test-browser`, `make test-load DURATION=30s`; при ошибке
  выводятся состояние и логи контейнеров.

Чтобы CI мог скачать образы, у каждого пакета в GHCR должен быть доступ для
этого репозитория: Package settings → Manage Actions access → добавить
`url-shortener-deploy` с ролью Read. Это делает владелец пакета.

## Обновление версий

Обычно новые версии подтягивает [Renovate](#renovate). Вручную обновлять
нужно, если Renovate версию не предлагает (мажорные postgres, redis, rabbitmq)
или вместе с образом меняется конфигурация.

Сервис выпустил новую версию → PR в этот репозиторий:

1. В `compose.yaml` поменять тег образа (и версию в таблице выше);
   `make versions` покажет, что получилось.
2. Если сервису нужны новые переменные окружения, добавить их в `compose.yaml`
   и, для секретов, в [scripts/init-env.sh](scripts/init-env.sh).
3. Локально: `make pull reset test`. CI сделает то же самое на PR. Зелёный CI
   означает, что версии совместимы.

Новый сценарий, затрагивающий несколько сервисов, добавляется в
`tests/e2e.sh` (или в `tests/browser`, если важно поведение браузера) в том же PR.

## Renovate

[renovate.yaml](.github/workflows/renovate.yaml) каждый час запускает
self-hosted Renovate с настройками из [renovate.json](renovate.json). Его также
можно запустить вручную: Actions → Renovate → Run workflow.

| Что | Как обновляется |
| --- | --- |
| Образы сервисов `ghcr.io/url-shortener-team/*` | PR на каждый новый тег |
| nginx, curl | PR на каждую новую версию |
| postgres, redis, rabbitmq | Только в пределах мажорной версии (теги вида `16-alpine` и так получают исправления при `make pull`). Мажорная версия меняет формат данных и обновляется вручную |
| Playwright | Один PR на `tests/browser/package.json` и `PLAYWRIGHT_IMAGE` в Makefile, не раньше чем через 3 дня после релиза: образ публикуется позже npm-пакета |

- **Слияние.** Патч-версии (`X.Y.Z` → `X.Y.Z+1`) Renovate сливает сам (squash),
  как только CI зелёный, — при следующем запуске, то есть в пределах часа.
  Минорные и мажорные PR сливает человек.
- **Dependency Dashboard.** Issue со списком всех найденных и ожидающих
  обновлений; там же можно попросить Renovate пересоздать PR.
- **Ветки** `renovate/*` — исключение из правила именования, Renovate удаляет
  их сам после слияния.

**Доступы.** Теги приватных образов в GHCR Renovate читает встроенным
`GITHUB_TOKEN` (`packages: read`) — тот же доступ Read к пакетам, что и у CI.
PR открываются секретом репозитория `RENOVATE_TOKEN`: PR, созданные
`GITHUB_TOKEN`, не запускают CI. Это fine-grained токен с доступом только к
`url-shortener-deploy`:

| Права | Уровень |
| --- | --- |
| Contents (Repository permissions) | Read and write |
| Pull requests | Read and write |
| Issues | Read and write |
| Commit statuses | Read and write |
| Dependabot alerts | Read-only |
| Metadata | Read-only (добавляется автоматически) |
| Members (Organization permissions) | Read-only |

Права Workflows не нужны: workflow-файлы Renovate не обновляет. У токена есть
срок действия; когда он истечёт, запуски Renovate начнут падать, и токен
нужно перевыпустить и обновить секрет.

## Правила репозитория

- Работа по issue, ветка `<type>/issue<N>-<kebab-case>` (кроме PR Renovate).
- Заголовки PR — Conventional Commits на английском (проверяет job `PR title`).
- Слияние только squash, ветки после слияния не удаляются (ветки `renovate/*`
  Renovate удаляет сам).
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
