# EYG Cloud

A place to run EYG code away from your local machine

The service is split into bounded contexts, each with a module that is its public face.

- **Compute**, `cloud/compute.gleam`, durable execution of EYG programs against versioned file systems:
  boxes, terminals that run code in them, schedules and the secrets of an organisation.
- **Identity**, `cloud/identity.gleam`, users with an email and password, and the tokens of their sessions.
- **Access**, `cloud/access.gleam`, the members of an organisation and their roles.
- **Assistance**, `cloud/assistance.gleam`, chats with an llm about a box, the llm's tool calls run in terminals.

The other contexts act in the organisation they are given, the API gives them the organisation in the path once its user is a member.
Everything they store is an event of the organisation in one Postgres table, `organisation_events`, see `cloud/storage/data.gleam`.

## Local development

Run PostgreSQL and S3-compatible storage locally with Docker Compose, while
running Gleam on the host. See [CONTRIBUTING.md](./CONTRIBUTING.md) for setup,
storage checks, and resetting local data.

## API

The API comes first, a client does everything through it.
It is served by one howdy app, routed by matching on the path and method in `cloud/apex/router.gleam`.
Every request except signing up and in needs a token, as `Authorization: Bearer <token>`.
A user signs up with an organisation of their own, its id is the user's id.
Requests to an organisation start with `/organisations/:id`, the user of the token must be a member of it, the paths below are within it.
An organisation the user is not a member of is not found.

| Request | |
| --- | --- |
| `POST /access/sign_up` | Make a user and their organisation from `{"email", "password"}`, the response has the `token`, `user` and `organisation`. |
| `POST /access/sign_in` | Sign in with `{"email", "password"}`, the response has the `token`, `user` and `organisation`. |
| `POST /access/sign_out` | End the token's session. |
| `GET /access/me` | The `user` of the token. |
| `GET /boxes` | The named `boxes` of the organisation, and the `version` of their names. |
| `POST /boxes` | Create a box from `{"name": "home", "version": n}`, the version of the names it was listed with, it is 409 if a name was added since. Add `"from": id`, or `{"id", "sequence"}` for a revision, to clone a box. |
| `GET /boxes/:id` | The name, latest sequence and root of the box. |
| `GET /boxes/:id/files/*path` | The entries of a directory, or the contents of a file. `?sequence=n` reads a revision. |
| `PUT /boxes/:id/files/*path` | Write the request body to a file, missing directories are created. `?sequence=n` makes the change to that revision. |
| `DELETE /boxes/:id/files/*path` | Delete a file or directory. |
| `GET /secrets` | The names of the organisation's secrets. |
| `PUT /secrets/:name` | Set a secret to the request body. |
| `DELETE /secrets/:name` | Remove a secret. |
| `POST /terminals` | Start a terminal in a new unnamed box. |
| `GET /terminals` | The most recent terminals, `?unnamed=true` includes those in unnamed boxes. |
| `POST /boxes/:id/terminals` | Start a terminal in the box. |
| `GET /boxes/:id/terminals` | The terminals of the box. |
| `GET /terminals/:id` | The terminal and each submission with what it came to. |
| `POST /terminals/:id/submissions` | Run `{"code": "1"}`, or a program as DAG-JSON with `{"program": program}`, and respond with what it came to. |
| `POST /terminals/:id/halt` | Stop the work the terminal is doing, it is not restarted. |
| `POST /terminals/:id/clear` | Forget the variables of earlier submissions. |
| `POST /terminals/:id/fork` | Start a terminal with the same history, each continues from it on its own. |
| `GET /terminals/:id/events` | Every entry of the terminal's journal as JSON lines. |
| `GET /terminals/:id/stream` | Every entry of the journal as a server-sent event, then each new entry as it is recorded. |
| `GET /terminals/:id/trace` | OpenTelemetry spans for the terminal, each submission and request, as OTLP JSON. |
| `GET /llms` | The names of the llms a chat can be with. |
| `POST /boxes/:id/chats` | Start a chat with the llm in `{"llm": name}`. |
| `GET /boxes/:id/chats` | The chats of the box. |
| `GET /chats` | The most recent chats, `?unnamed=true` includes those in unnamed boxes. |
| `GET /chats/:id` | The chat, its messages and whether it is replying. |
| `POST /chats/:id/messages` | Send `{"message": "hi"}` and wait for the `reply`. With `"wait": false` the message is added to a reply that is being made. |
| `POST /chats/:id/cancel` | Stop the chat replying. |
| `GET /chats/:id/arriving` | The thinking and text of the completion the llm is writing. |
| `GET /chats/:id/events` | Every entry of the chat's journal as JSON lines. |
| `GET /chats/:id/trace` | OpenTelemetry spans for the chat, each turn, completion and tool call, as OTLP JSON. |
| `POST /boxes/:id/calls` | Run tool calls from an agent outside the service, `{"tool_calls": calls}` in the shape OpenAI uses, and return a tool message for each with the terminal it ran in. |
| `GET /artifacts/:box/:root/*path` | A file of a box by the root of its files, served in a sandbox with its own origin. |

A box only moves to a root where every `.eyg` file type checks, a change that does not is rejected with status 422.
Status 409 is returned when a name is taken in the organisation, or a file changed by something else first.
A new box starts with no files.

A terminal keeps the variables of its submissions until it is cleared, and runs one submission at a time.
Its journal records each segment of code, enough to resume it, see `cloud/compute/terminal.gleam`.
After a restart the variables are found again by running the submissions with their recorded answers.

## Terminal interface

The `cloud_client` package is a terminal interface that runs in the browser, built with etui and lustre,
and served by the service at `/`. It only uses the API, the token is kept in the browser.

- Sign in, or make an account and its organisation.
- The boxes of the organisation: `n` makes a box, `c` clones one, `t` starts a terminal in a new unnamed box,
  `r` lists recent terminals and chats, `s` the organisation's secrets and `o` signs out.
- In a box: `t` starts a terminal, `a` a chat, `f` shows the files and `c` clones the box.
- Files: `↑↓` or `j k` move, `enter`, `→` or `l` opens, `←` or `h` goes up, `g` and `G` go to the top and bottom,
  a letter jumps to the next entry starting with it and `~` returns to the root. A web page is shown beside the files.
- A terminal: `enter` runs the draft, `shift+enter` starts a new line, `↑` with nothing written recalls earlier code,
  `tab` switches to the structural editor, `ctrl+l` clears the variables and `ctrl+x` halts what is running.
- A chat: `enter` sends, a message sent while the chat is replying is added to that reply, `ctrl+x` cancels.

## Configuration

```sh
SECRET_KEY_BASE=
POSTGRES_HOST=localhost
POSTGRES_PORT=5432
POSTGRES_PASSWORD=postgres
# the bucket blocks are kept in, such as Railway's blob storage or any S3 compatible store
S3_ENDPOINT=https://s3.eu-west-1.amazonaws.com
S3_REGION=eu-west-1
S3_BUCKET=
S3_ACCESS_KEY_ID=
S3_SECRET_ACCESS_KEY=
# optional, the llm chats are with is Ollama's cloud with a key, or an Ollama at an origin
OLLAMA_API_KEY=
OLLAMA_ORIGIN=
OLLAMA_MODEL=
# optional, default to 8080
PORT=8080
```

Migrations are applied when the service starts.

## Deploying

`Dockerfile` builds the service and the terminal interface, from the root of the repository as they depend on other packages by path.
`railway.json` at the root of the repository deploys it to Railway with that Dockerfile.
`GET /health` is for the host's health checks.

```sh
docker build -f packages/cloud/Dockerfile .
```

## Schedules

A named box runs code on a schedule from its configuration, the `/_box/config.eyg` module,
so schedules are made and changed by writing that file and the box only accepts them if they type check.
Each field of `schedules` is a schedule, with a `cron` expression in UTC and a `run` function called with an empty record.

```eyg
{schedules: {hacker_news: {cron: "7 8 * * *", run: import "../hn.eyg"}}}
```

A new box has no configuration, so no schedules, until the file is written.
Each schedule runs as a submission in its own terminal in the box, so its runs are in that terminal's history.
A schedule first runs the next time its cron expression matches, a run missed while the service was stopped runs once when it starts again.
Unnamed boxes have no schedules. See `cloud/compute/schedule.gleam`.

## Event bindings

Discord channels are durable chats in a box, the same chats as those started through the API.
Each channel is bound to one chat in the organisation's chat registry, so a conversation continues after a restart.
Slack sessions and triggers still keep their own MFS root and agent history in memory, scoped to a workspace/channel.

Code runs with the policy in `policy.eyg`, read from the working directory at startup, each submission records the policy it ran with.

## Secrets

Secrets are per organisation, code in any of its boxes reads them with the `Env` effect.

## Connections

Data sources that are cached/pulled

## Channels

This [article](https://weli.dev/blog/the-valley-of-webhooks/) discusses the reliability problems of webhooks.
Channels are connections that can start a chat or run code.
Most of their complexity is in solving the problem described in the article

### Slack

With `SLACK_BOT_TOKEN` exported, `gleam run` polls joined public and private channels.
The bot needs `channels:read` and `channels:history` for public channels, and
`groups:read` and `groups:history` for private channels.
New human messages are routed to code execution or the agent as described above.
Replies are posted in the message's thread; posting requires `chat:write`.
Initial history is cached without executing code or starting agent turns.

#### Tokens

Slack has multiple types of tokens.

App level tokens (`xapp-`) authorize the app accross all organisations and installs.
They are needed to use [socket mode](https://docs.slack.dev/apis/events-api/using-socket-mode)

Configuration token (`xoxe.`) Indicates an expiring access token, with access to read and write apps.

Bot tokens (`xoxb-`) are specific scopes given to an install of the app.
These allow an application to read messages, but only from the channels it is part of.
There is no way to read messages without being added to a channel/group/dm.

#### Setup

To use slack messages as a trigger/channel an [app](https://api.slack.com/apps/) must be created and installed.
A cloud channel is set up with the bot token.
To fetch a bot token the app must have bot token scopes.
If you do not see a "Bot User OAuth Token" check you have created bot token scopes not user token scopes.
Many of the scopes are the same for both bot and user.

A slack trigger is set per conversation and can run any code.
This is separate to the shell/chat access of directly messaging the bot.
shell permissions need to be per channel as well.

#### Storage

All conversations that the bot is part of are streamed into a single event log per workspace.
Ordering and cursor positions are per conversation, that is the only ordering guarantees.
The bot discovers which channels it is part of by polling.

New replies to old threads require separately querying `conversations.replies`. Advancing the channel’s oldest timestamp won’t discover them.
Polling only newer messages misses edits and deletions of older messages.

#### Notes

Cursor-paginated Slack operations return `pagination.Page(payload, next_cursor)`.
https://docs.slack.dev/apis/web-api/pagination/
Not all operations with pagination support this pagination, some use legacy instead.

A slash command triggers an HTTP endpoint.
Editing the slash command message does not rerun the command.

### Discord

*Guilds in Discord represent an isolated collection of users and channels, and are often referred to as “servers” in the UI.

#### Tokens

Discord uses a bot token from the application's **Bot** page in the
[Developer Portal](https://discord.com/developers/applications).
Use the bot token, not the application ID, public key, or OAuth2 client secret.
There is one bot token per application, shared across its server installs.
Resetting it invalidates the previous token.

#### Setup

On the bot page choose "Reset Token" and copy the token.
Enable "Message Content Intent".
enable "Developer Mode" to copy server and channel IDs from the ui.

Set `DISCORD_BOT_TOKEN` in the local, gitignored `packages/cloud/.env.local` file.
It is not loaded automatically. From `packages/cloud`, check authentication:

```sh
(set -a; source .env.local; set +a; gleam dev discord)
```

Set `DISCORD_GUILD_ID` to the server ID and list its text and announcement
channels with:

```sh
(set -a; source .env.local; set +a; gleam dev discord channels)
```

Discord also needs an llm, and `DISCORD_BOX` set to the id of the box its channels chat in.
Set `DISCORD_CHANNELS` to a comma separated list of channel names to only serve those channels.
A message to the bot goes to the channel's chat, fenced code runs in a terminal of the chat's own.
The scheduled check-in to a `#noise` channel is a demo, it only runs when `DISCORD_NOISE` is set.

#### Storage

Messages retain the complete Discord object, including attachment metadata and
URLs; attachments are not downloaded. Message IDs (snowflakes) remain strings
to avoid losing precision. Ordering and cursor positions are per channel.

#### Notes

Rate limits return HTTP 429 with a `retry_after` delay in seconds https://discord.com/developers/docs/topics/rate-limits
