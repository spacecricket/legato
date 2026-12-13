# Legato

**Status:** in development

Legato is the Elixir/Phoenix backend for a Slack-style team chat product. It exposes a
JSON API, a Phoenix Channels realtime layer, and a PostgreSQL data model built around
workspaces, threads, messages, mentions, and read watermarks.

The companion Vue single-page app lives at
[`spacecricket/legato-app`](https://github.com/spacecricket/legato-app) and talks to this
service over HTTP plus WebSockets.

## At a glance

| Concern | Choice |
| --- | --- |
| Language | Elixir `~> 1.15` |
| Web framework | Phoenix `~> 1.8` (API-only, no HTML views) |
| HTTP server | Bandit |
| Database | PostgreSQL via Ecto |
| Realtime | Phoenix Channels over WebSockets |
| Auth | Passwordless email sign-in code + signed, encrypted session cookie |
| Email | Swoosh, delivered through Resend |
| Deployment | Docker release, deployed to Fly.io |

## Features

- **Passwordless sign-in** — a 6-digit code is emailed and verified against the browser's
  device fingerprint. Codes expire after 5 minutes.
- **Workspaces and users** — every user belongs to a workspace; all resources are scoped
  to the signed-in workspace.
- **Threads** — private or public conversations with monotonic `sequence_number`s and
  per-member read watermarks.
- **Messages** — markdown content, system messages (`thread_invite`), and an
  `idempotency_key` so clients can safely retry a send.
- **Mentions and invitations** — mentions are parsed server-side from
  `@[Display Name](user:<uuid>)` tokens; mentioning a non-member and passing their id in
  `inviteUserIds` adds them to the thread.
- **Realtime delivery** — new messages, thread updates, and invitations are broadcast to
  each affected user's `user:<id>` channel.
- **Cursor pagination** — thread summaries page by `last_message_at` + `id`, and thread
  messages page by `sequence_number`.
- **Dev tooling** — LiveDashboard and a Swoosh mailbox preview under `/dev`.

## Requirements

- Elixir 1.15 or newer and a compatible Erlang/OTP
- PostgreSQL (with credentials that can create databases, or a `DATABASE_URL`)
- A Resend API key (`RESEND_API_KEY`) — required at boot by `config/runtime.exs`

Check your toolchain:

```sh
elixir --version
psql --version
```

## Getting started

### 1. Provide environment variables

The app requires a Resend key to boot. Put it in `.env` (gitignored) and source it before
running Mix:

```sh
cp .env.example .env
# edit .env and set RESEND_API_KEY
set -a && source .env && set +a
```

This matters earlier than you might expect: `config/runtime.exs` runs for Mix tasks that
load the app, so `mix setup`, `mix ecto.*`, and `mix test` all fail without
`RESEND_API_KEY`. See [Configuration](#configuration) for the full list of variables.

### 2. Install dependencies and set up the database

```sh
mix setup
```

`mix setup` runs `deps.get`, then `ecto.create`, `ecto.migrate`, and `priv/repo/seeds.exs`.
The seed script refuses to run outside `MIX_ENV=dev`.

By default the dev database is expected at `localhost` with username/password
`postgres`/`postgres` and database `legato_dev`. Adjust `config/dev.exs` or point
`DATABASE_URL` at an existing Postgres instance.

### 3. Start the server

```sh
mix phx.server
# or with a shell:
iex -S mix phx.server
```

The API is served on <http://localhost:4000>. In development you can also open:

- <http://localhost:4000/dev/dashboard> — Phoenix LiveDashboard
- <http://localhost:4000/dev/mailbox> — Swoosh mailbox preview (only shows mail if the
  Mailer uses `Swoosh.Adapters.Local`; see [Email](#email))

## Configuration

Configuration lives in `config/`. Secrets and deployment-specific values are read from
environment variables in `config/runtime.exs`.

| Variable | Required | Description |
| --- | --- | --- |
| `RESEND_API_KEY` | Always | API key for the Resend email adapter. Any Mix task that loads runtime config, and the running app, fails without it. |
| `DATABASE_URL` | In prod | Ecto database URL. Also honoured outside prod to point at an external database. |
| `SECRET_KEY_BASE` | In prod | Signs/encrypts cookies. Generate with `mix phx.gen.secret`. |
| `PHX_HOST` | In prod | Public host, e.g. `legato.fly.dev`. Defaults to `example.com`. |
| `PORT` | No | HTTP port. Defaults to `4000`. |
| `POOL_SIZE` | No | Database pool size in prod. Defaults to `10`. |
| `ECTO_IPV6` | No | Set to `true`/`1` to connect to Postgres over IPv6. |
| `DNS_CLUSTER_QUERY` | No | Cluster query for `DNSCluster` (set automatically on Fly.io). |
| `PHX_SERVER` | Releases | Enables the HTTP server when running a release. |

CORS origins are compile-time configuration, not environment variables: development
allows `http://localhost:5173` and production allows `https://legato.chat`. Update
`config/dev.exs` / `config/prod.exs` when running the SPA from a different origin.

### Email

`config/runtime.exs` configures Swoosh to use the **Resend** adapter in every environment
and raises if `RESEND_API_KEY` is missing. Because `runtime.exs` is evaluated after
`config/dev.exs`, setting a different adapter in `dev.exs` alone has no effect.

To capture mail locally instead, guard the Resend block in `config/runtime.exs` with
`if config_env() == :prod do ... end`, then set the local adapter in `config/dev.exs`:

```elixir
config :legato, Legato.Mailer, adapter: Swoosh.Adapters.Local
```

Emails then appear at `/dev/mailbox` instead of being delivered. With that guard in place,
development and test no longer require `RESEND_API_KEY`.

## API

All endpoints live under `/api`. The API is JSON-only and uses a signed, encrypted
session cookie (`_legato_key`) for authentication.

### Conventions

- **Request keys** are normalised to `snake_case` by `ProperCase.Plug.SnakeCaseParams`, so
  `workspaceId` and `workspace_id` are both accepted.
- **Response keys** are camelCased by the `ProperCase.JSONEncoder.CamelCase` encoder, e.g.
  `sequenceNumber`, `threadSummaries`, `workspaceSlug`.
- **Timestamps** are ISO 8601 strings.
- **Errors** from controllers are `{"error": "message"}`. Errors raised by Phoenix itself
  use `{"errors": {"detail": "..."}}`.
- Session-authenticated endpoints require `signed_in` plus a matching `workspace_id` in
  the session. Path ids must match the session, otherwise the request is rejected with
  `400`, `401`, or `403`.

### Authentication flow

```text
POST /api/sign-in/start          → email a 6-digit code, start a session
POST /api/sign-in/verify         → verify the code, mark the session signed in
GET  /api/sign-in/token          → exchange the session for a socket token
```

#### `POST /api/sign-in/start`

```sh
curl -i -c cookies.txt \
  -H 'Content-Type: application/json' \
  -d '{"email":"jatins@hey.com"}' \
  http://localhost:4000/api/sign-in/start
```

Response:

```json
{ "status": "pending-verification" }
```

If the session is already signed in for that email, the response is
`{"status":"signed-in","workspaceSlug":"legato"}`.

The code is bound to a device fingerprint derived from the client IP,
`User-Agent`, and `Accept-Language`. Unknown emails receive the same
`pending-verification` response to prevent user enumeration.

#### `POST /api/sign-in/verify`

```sh
curl -i -b cookies.txt -c cookies.txt \
  -H 'Content-Type: application/json' \
  -d '{"email":"jatins@hey.com","code":"123456"}' \
  http://localhost:4000/api/sign-in/verify
```

Response:

```json
{ "status": "signed-in", "workspaceSlug": "legato" }
```

On success the session stores the user id, workspace id, workspace slug, and a signed
socket token. Sessions live for 7 days.

#### `GET /api/sign-in/token`

```sh
curl -b cookies.txt \
  'http://localhost:4000/api/sign-in/token?workspaceSlug=legato'
```

Response:

```json
{ "token": "...", "workspaceId": "...", "userId": "..." }
```

The token is signed with the `"workspace socket"` salt and is valid for 7 days. Use it to
connect to the WebSocket (see [Realtime](#realtime)).

### Workspace

| Method | Path | Description |
| --- | --- | --- |
| `GET` | `/api/workspaces/:workspace_id` | Fetch the current workspace. |
| `GET` | `/api/workspaces/:workspace_id/users` | List users in the workspace. |

### Thread summaries

| Method | Path | Description |
| --- | --- | --- |
| `GET` | `/api/workspaces/:workspace_id/users/:user_id/active-thread-summaries` | Threads that are unread or have unacknowledged zaps. |
| `GET` | `/api/workspaces/:workspace_id/users/:user_id/thread-summaries` | All of the user's threads, newest first, cursor-paginated. |

Both require the `:user_id` path parameter to match the session user.

`thread-summaries` accepts:

- `limit` — page size, default `50`, capped at `100`
- `cursor` — opaque cursor from the previous response

```json
{
  "threadSummaries": [
    {
      "thread": { "id": "...", "name": "...", "messageCount": 4, "lastMessageAt": "..." },
      "threadMembers": [ ... ],
      "watermark": { "threadId": "...", "sequenceNumber": 3, "updatedAt": "..." },
      "latestMessage": { "id": "...", "content": "...", "sequenceNumber": 4 }
    }
  ],
  "nextCursor": "MjAyNi0xMi0xMFQxODowMDowMFp8..."
}
```

`active-thread-summaries` additionally includes `inboundZaps` and returns
`{"threadSummaries": [...]}` with no cursor.

### Messages

| Method | Path | Description |
| --- | --- | --- |
| `GET` | `/api/workspaces/:workspace_id/threads/:thread_id/messages` | A page of messages, anchored on the reader's last-read message. |
| `POST` | `/api/workspaces/:workspace_id/threads/:thread_id/messages` | Post a message. |

Public threads are readable by anyone in the workspace; private threads are readable by
active members only.

#### Reading messages

`GET` returns messages in ascending sequence order. With no query parameters it returns up
to 100 messages starting 20 before the reader's read watermark. Readers without a
watermark (for example, a public thread they are not a member of) get the tail of the
thread instead.

| Query param | Notes |
| --- | --- |
| `limit` | Page size. Defaults to 100 and is capped at 100. |
| `before` | Sequence number. Returns the page of messages immediately older than it. |
| `after` | Sequence number. Returns the page of messages immediately newer than it. |

Only one of `before` or `after` may be supplied. The response carries the watermark and
the sequence bounds so the client can page in either direction:

```json
{
  "messages": [ ... ],
  "lastReadSequenceNumber": 42,
  "oldestSequenceNumber": 23,
  "newestSequenceNumber": 122,
  "hasMoreBefore": true,
  "hasMoreAfter": true
}
```

Deleted messages are included; clients render a placeholder instead of the original
content.

#### Posting a message

Replace `$WORKSPACE_ID`, `$THREAD_ID`, and the example user UUID with ids from the
workspace endpoints:

```sh
curl -i -b cookies.txt \
  -H 'Content-Type: application/json' \
  -d '{
        "content": "Hi @[Alice Allison](user:11111111-1111-4111-8111-111111111111)",
        "idempotencyKey": "8f14e45f-ea2b-4c1f-9c3a-0c1d2e3f4a5b",
        "inviteUserIds": ["11111111-1111-4111-8111-111111111111"]
      }' \
  http://localhost:4000/api/workspaces/$WORKSPACE_ID/threads/$THREAD_ID/messages
```

| Field | Required | Notes |
| --- | --- | --- |
| `content` | Yes | Markdown. Must not be blank. |
| `idempotencyKey` | No | Max 255 chars, unique per `(thread, author)`. A retry returns the original message instead of creating a duplicate. |
| `inviteUserIds` | No | Mentioned users to add to the thread. Every id must already be mentioned in `content`. |

Responses:

- `201 Created` — a new message was written
- `200 OK` — the `idempotencyKey` matched an existing message and the original is returned
- `422 Unprocessable Entity` — blank content, bad ids, unknown mentions, or invites for
  users who were not mentioned
- `403 Forbidden` — the author is not an active member of the thread
- `404 Not Found` — the thread or author does not exist in this workspace

The response body contains the posted message plus a `messages` array with every row
written by the send (invitations are written before the message), so a client that missed
the socket broadcast can still render the full result.

### Mentions

Mentions are stored inline in message content as:

```text
@[Display Name](user:<uuid>)
```

The display name is plain text, so the token degrades to readable text in previews. The
UUID is what makes it a real mention. `Legato.Chat.Mentions` parses these tokens on the
server; mentions that reference users outside the workspace are rejected. Mention rows
record whether the user was already a member (`member`), added by the message (`invited`),
or not added (`not_invited`).

## Realtime

Connect to `ws://localhost:4000/workspace-socket` with the token from
`/api/sign-in/token`:

```js
import { Socket } from "phoenix"

const socket = new Socket("ws://localhost:4000/workspace-socket", {
  params: { token },
})
socket.connect()

const channel = socket.channel(`user:${userId}`, {})
channel.join()
```

The `WorkspaceSocket` verifies the token, assigns `user_id` and `workspace_slug`, and only
allows joining the matching `user:<user_id>` topic. The server publishes these events to
each affected member's user channel:

| Event | Payload |
| --- | --- |
| `thread-message` | A single message (one per message written by a send). |
| `latest-thread-message` | The last message of the send. |
| `thread` | The updated thread counters (`messageCount`, `lastMessageAt`). |
| `thread-member` | A membership row, sent to invited users. |

Channel payloads bypass the endpoint's JSON encoder, so `LegatoWeb.ChatBroadcast`
camelizes them explicitly to match the REST payloads. Broadcasts happen after the write
transaction commits; a broadcast failure is logged and does not fail the HTTP request.

### Frontend integration

The SPA reads two Vite variables:

| Variable | Example |
| --- | --- |
| `VITE_API_BASE_URL` | `http://localhost:4000` |
| `VITE_PHOENIX_SOCKET_URL` | `ws://localhost:4000/workspace-socket` |

REST calls must include credentials so the session cookie is sent (`credentials: "include"`
with `fetch`). The login origin must also be listed in `:cors_origins`.

## Data model

```mermaid
erDiagram
    WORKSPACES ||--o{ USERS : contains
    WORKSPACES ||--o{ THREADS : contains
    WORKSPACES ||--o{ SIGN_IN_CODES : issues
    USERS ||--o{ THREAD_MEMBERS : joins
    THREADS ||--o{ THREAD_MEMBERS : has
    USERS ||--o{ THREAD_MESSAGES : authors
    THREADS ||--o{ THREAD_MESSAGES : contains
    THREAD_MESSAGES ||--o{ THREAD_MESSAGE_MENTIONS : mentions
    USERS ||--o{ THREAD_MESSAGE_MENTIONS : mentioned
    THREAD_MESSAGES ||--o{ ZAPS : receives
    USERS ||--o{ SIGN_IN_CODES : uses

    WORKSPACES {
        uuid id PK
        string slug
        string name
        string status
    }
    USERS {
        uuid id PK
        uuid workspace_id FK
        string email
        string handle
        boolean is_guest
        boolean is_deleted
    }
    THREADS {
        uuid id PK
        uuid workspace_id FK
        string name
        boolean is_private
        integer message_count
        datetime last_message_at
    }
    THREAD_MEMBERS {
        uuid id PK
        uuid thread_id FK
        uuid user_id FK
        integer watermark
        datetime watermark_updated_at
    }
    THREAD_MESSAGES {
        uuid id PK
        uuid thread_id FK
        uuid user_id FK
        integer sequence_number
        string content
        string kind
        string idempotency_key
        json metadata
    }
    THREAD_MESSAGE_MENTIONS {
        uuid id PK
        uuid thread_message_id FK
        uuid mentioned_user_id FK
        string status
    }
    SIGN_IN_CODES {
        uuid id PK
        string code_key
        integer code
        string device_fingerprint
        datetime expires_at
        datetime verified_at
    }
    ZAPS {
        uuid id PK
        uuid thread_message_id FK
        uuid from_user_id FK
        uuid to_user_id FK
        boolean is_acked
    }
```

Key ideas:

- All primary and foreign keys use UUIDs (`binary_id`); primary keys are autogenerated by
  Ecto.
- Most chat rows (`users`, `threads`, `thread_members`, `thread_messages`, `zaps`) are
  soft-deleted with `is_deleted` and carry `inserted_by` / `updated_by` audit columns.
- `thread_messages.sequence_number` is unique per thread and drives ordering and read
  watermarks. Reads are "everything after my watermark".
- `idempotency_key` is unique per `(thread_id, user_id)` and is what makes retries safe.
- `thread_messages` has a generated `content_search` `tsvector` column with a GIN index for
  full-text search.
- `zaps` are per-message notifications from one user to another; the active-thread query
  treats unacked zaps as activity.

## Seeds

`priv/repo/seeds.exs` creates a `legato` workspace with a handful of demo users
(`jatins@hey.com` and `*@legato.chat`), several conversation threads, and 100 read
(inactive) threads for pagination testing. It is guarded to run only in `dev`:

```sh
mix run priv/repo/seeds.exs
```

Because the seed users exist, you can sign in as `jatins@hey.com` (or any seeded
`@legato.chat` address) and retrieve the code from email (or `/dev/mailbox` after
switching to the local mail adapter).

## Testing and code quality

```sh
mix test                       # create/migrate the test DB, then run tests
mix test test/legato/chat_test.exs
mix test --failed
```

Export `RESEND_API_KEY` first; `mix test` also evaluates `config/runtime.exs`. The test
database defaults to `legato_test` on `localhost` with `postgres`/`postgres`.
Tests use `Ecto.Adapters.SQL.Sandbox` in `:manual` mode; async tests are supported.
Factories live in `test/support/fixtures.ex`.

Before committing, run the project alias:

```sh
mix precommit
```

which runs `compile --warnings-as-errors`, `deps.unlock --unused`, `format`, and `test`.

## Project structure

```text
lib/
  legato/
    accounts.ex            # sign-in code persistence and verification
    emails.ex              # sign-in email templates
    application.ex         # OTP supervision tree
    repo.ex, schema.ex     # Ecto repo and UUID schema macro
    chat/
      chat.ex              # posting messages, invites, watermarks, transactions
      mentions.ex          # mention token parsing/building
      schemas/             # Ecto schemas for the chat domain
  legato_web/
    endpoint.ex            # plugs, sessions, CORS, sockets
    router.ex              # /api routes and /dev tooling
    controllers/           # REST endpoints and JSON views
    channels/              # channel modules and realtime broadcast
    sockets/               # socket authentication
config/
  config.exs, dev.exs, test.exs, prod.exs, runtime.exs
priv/repo/
  migrations/              # Ecto migrations
  seeds.exs                # dev-only demo data
rel/overlays/bin/          # server and migrate release scripts
test/                      # ExUnit tests and fixtures
```

## Deployment

The app ships as a self-contained OTP release. `Dockerfile` builds it in a Debian-based
multi-stage image and `rel/overlays/bin/server` starts it with `PHX_SERVER=true`.

On the target platform, set at minimum:

```sh
DATABASE_URL=ecto://USER:PASS@HOST/DATABASE
SECRET_KEY_BASE=$(mix phx.gen.secret)
PHX_HOST=legato.example.com
RESEND_API_KEY=...
```

Run migrations before starting new instances. The `rel/overlays/bin/migrate` script calls
`Legato.Release.migrate/0`; Fly.io is configured to run it via `release_command` in
`fly.toml`. Pushing to `main` triggers the GitHub Actions workflow in
`.github/workflows/fly-deploy.yml`.

## Troubleshooting

**`environment variable RESEND_API_KEY is missing`** — `config/runtime.exs` requires it in
every environment. Source your `.env` (`set -a && source .env && set +a`) or export the
variable before running any Mix task that boots the app.

**`connection refused` to Postgres** — start Postgres and confirm the credentials in
`config/dev.exs`, or set `DATABASE_URL`. For a hosted database that requires TLS, use a
URL containing `ssl=true` or `sslmode=require`; `runtime.exs` maps both to `ssl: true`.

**CORS errors from the SPA** — the allowed origin is compile-time config. Add your dev
origin to `config :legato, :cors_origins` in `config/dev.exs` and restart the server.

**Sign-in code rejected** — codes expire after 5 minutes and are bound to the IP,
`User-Agent`, and `Accept-Language` of the request that started sign-in. Restart the flow
from the same client.

**No mail at `/dev/mailbox`** — the Resend adapter is configured in `runtime.exs`, which
overrides `dev.exs`. Follow [Email](#email) to guard that block and switch to
`Swoosh.Adapters.Local` for local capture.

## License

See [LICENSE](LICENSE). The project is source-available under a non-compete restriction;
review the terms before offering it as a hosted service.
